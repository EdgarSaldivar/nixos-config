# One address for every app that uses a model on a GPU card.
#
# The apps and their rules are data in lib/gpu-apps.nix, and how a request finds
# its card is pkgs/gpu-router. Home Assistant uses it on this machine, at
# 127.0.0.1:8001; every other app over the tailnet, at port 8005.
#
# ⛔ WHY HERE. Nardol can be asleep or powered off, and a connection does not wake
# it: without this the first voice command after that fails. Nardol cannot host
# what wakes nardol. Pelargir is always on, runs Home Assistant with hostNetwork,
# and is the proven sender of the magic packet on nardol's L2 segment.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  apps = import ../../../lib/gpu-apps.nix;
  router = pkgs.callPackage ../../../pkgs/gpu-router { };
  settings = pkgs.writeText "gpu-router.json" (
    builtins.toJSON (import ../../../lib/gpu-router.nix { inherit lib; })
  );
  # ⛔ Not 443: Traefik has that on this host through a hostPort, which takes what
  # comes to the tailnet address too, and `ss` does not show it.
  httpsPort = 8443;
  local = map (a: a.loopback) (lib.filter (a: a ? loopback) apps.apps);
in
{
  systemd.services.gpu-router = {
    description = "One address for the models on every GPU card";
    wantedBy = [ "multi-user.target" ];
    after = [
      "network-online.target"
      "tailscaled.service"
    ];
    wants = [ "network-online.target" ];
    # It allows what is being answered about the same.
    environment.GOMEMLIMIT = "700MiB";
    serviceConfig = {
      ExecStart = lib.escapeShellArgs [
        "${router}/bin/gpu-router"
        "--config"
        "${settings}"
        "--state"
        "/var/lib/gpu-router"
      ];
      StateDirectory = "gpu-router";
      Restart = "always";
      RestartSec = "5s";

      DynamicUser = true;
      # Only needs to send a UDP broadcast and make outbound HTTP.
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
      ];
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      SystemCallArchitectures = "native";
      CapabilityBoundingSet = "";
      IPAddressDeny = [ "10.42.0.0/16" ];
      # This is the only k3s control plane, and a request can carry a video.
      MemoryMax = "1G";
    };
  };

  # The same address over HTTPS, for apps that take nothing else, such as Dungeon
  # Scriber's extractor: https://pelargir.<tailnet>.ts.net:8443. The shape of edoras's
  # vllm-tailnet-serve. tailscaled keeps what it serves, so stopping this turns it
  # off. It listens on the tailnet addresses only. A pod here reaches those too,
  # and then the router sees tailscaled and not the pod, so the router refuses
  # who is not on the tailnet by the address tailscaled passes on.
  systemd.services.gpu-router-https = {
    description = "Serve the GPU router over tailnet HTTPS";
    wantedBy = [ "multi-user.target" ];
    requires = [ "tailscaled.service" ];
    after = [ "tailscaled.service" ];
    partOf = [ "tailscaled.service" ];
    path = [ pkgs.tailscale ];
    script = ''
      set -eu
      tailscale serve --bg --https=${toString httpsPort} http://127.0.0.1:${toString apps.port}
    '';
    preStop = ''
      tailscale serve --https=${toString httpsPort} off || true
    '';
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Restart = "on-failure";
      RestartSec = "10s";
    };
  };

  # ⛔ THE MODEL SERVERS HAVE NO LOGIN AND NEITHER HAS THIS. The tailnet is the
  # fence. The ports for apps on this machine are not opened at all. The firewall
  # trusts this host's pods, so the service itself refuses them (IPAddressDeny);
  # a pod elsewhere arrives with its own node's tailnet address.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ apps.port ];
  assertions = [
    {
      assertion =
        !lib.any (p: lib.elem p config.networking.firewall.allowedTCPPorts) (
          [
            apps.port
            httpsPort
          ]
          ++ local
        );
      message = "pelargir: the GPU router has no login; its ports must not be opened outside the tailnet.";
    }
  ];
}
