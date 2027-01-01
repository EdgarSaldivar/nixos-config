# What Auto would do with the GPU cards, as read-only JSON for the Amon Dîn menu.
#
# Here because it must keep watching while the Mac and the GPU hosts sleep. The
# needs are data in lib/gpu-needs.nix, the decision is pkgs/gpu-planner/plan.go.
#
# ⛔ IT READS AND ANSWERS, AND CAN DO NOTHING ELSE: no SSH key, no command and no
# endpoint that changes anything. Its port has no login, so it opens on
# tailscale0 alone, like the hosts' own status (modules/nixos/fleet/gpu-seats.nix).
{
  lib,
  pkgs,
  ...
}:
let
  data = import ../../../lib/gpu-needs.nix;
  seats = import ../../../lib/gpu-seats.nix;
  planner = pkgs.callPackage ../../../pkgs/gpu-planner { };
  config = pkgs.writeText "gpu-needs.json" (
    builtins.toJSON {
      hosts = lib.genAttrs (lib.unique (map (s: s.host) seats.seats)) (
        h: "http://${h}:${toString seats.port}/seats"
      );
      needs = map (n: {
        inherit (n) id title cards;
        met_by = n.metBy;
      }) data.needs;
    }
  );
in
{
  systemd.services.gpu-planner = {
    description = "Say which GPU card could take over when another is busy";
    wantedBy = [ "multi-user.target" ];
    # It reads the hosts over the tailnet.
    after = [
      "network-online.target"
      "tailscaled.service"
    ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      ExecStart = lib.escapeShellArgs [
        "${planner}/bin/gpu-planner"
        "--listen"
        "0.0.0.0:${toString data.port}"
        "--config"
        "${config}"
        "--state"
        "/var/lib/gpu-planner/log.json"
      ];
      StateDirectory = "gpu-planner";
      Restart = "always";
      RestartSec = "30s";

      DynamicUser = true;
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
      # This is the only k3s control plane. A reader must never crowd it.
      MemoryMax = "64M";
      CPUWeight = 20;
    };
  };

  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ data.port ];
}
