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
        "/var/lib/gpu-router/by-hand.json"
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

  # ⛔ THE MODEL SERVERS HAVE NO LOGIN AND NEITHER HAS THIS. The tailnet is the
  # fence. The ports for apps on this machine are not opened at all. The firewall
  # trusts this host's pods, so the service itself refuses them (IPAddressDeny);
  # a pod elsewhere arrives with its own node's tailnet address.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ apps.port ];
  assertions = [
    {
      assertion =
        !lib.any (p: lib.elem p config.networking.firewall.allowedTCPPorts) ([ apps.port ] ++ local);
      message = "pelargir: the GPU router has no login; its ports must not be opened outside the tailnet.";
    }
  ];
}
