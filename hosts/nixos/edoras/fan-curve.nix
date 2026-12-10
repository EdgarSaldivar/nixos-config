# edoras — a quieter fan curve for the RTX 3090 while it is working.
#
# Asked for by the owner on 2026-12-04 ("change the fan curve"): under a long job
# the driver's own curve holds the card's fans at 83-89 %, and lowering the
# power cap barely moves them (350 W -> 200 W: 83 % -> 77 %). The driver's curve
# follows the core, which stays cool; the curve here aims at the core and at the
# GDDR6X junction that modules/nixos/fleet/vram-temp.nix reads, the card's real limit.
#
#   core   60 C 50 %   68 C 58 %   74 C 68 %
#   GDDR6X 80 C 55 %   86 C 72 %
#
# The fans get the higher of the two, linear between points and flat outside
# them, and only while the card has a process: the driver's idle curve stops the
# fans, which is quieter than anything here. The driver takes the fans back at
# once, for 10 minutes, when the core reaches 78 C, the GDDR6X reaches 90 C, or
# the card reports any thermal slowdown; and for as long as the GDDR6X reading
# is missing or older than a minute (no reading, no curve).
#
# Measured by hand on 2026-12-04 with the same curve on the core alone, under an
# inference job drawing 190-240 W: fans 83 % -> 60-63 %, core 68-71 C, no
# thermal slowdown. The GDDR6X term came the same day, when a 277-310 W stretch
# of the same job took the junction from 82-84 C to 96 C (modules/nixos/fleet/vram-temp.nix's
# "hot" line) with the fans at 63 %; even on the driver's 89 % it then held
# 92-94 C at 310 W. That is why ./power-cap.nix is 250 W, not the 320 W first
# picked: the quiet curve mostly holds below about 250-280 W, and above that
# expect the 90 C guard to hand the fans back during heavy stretches.
#
# The script is ./scripts/rtx3090-fan-curve.py; ./tests/ checks its decisions
# (checks/edoras-fan-curve.nix). It runs as root because NVML only lets root set
# fan speeds. The card is selected by UUID, as in ./power-cap.nix.
#
# ⛔ ONE CURVE AT A TIME. While any process whose command line contains
# `fancurve.py` (the hand-started copy this replaces) is running, the service
# leaves the fans alone and logs why; it takes over once that copy stops.
#
# Watch:   journalctl -u rtx3090-fan-curve
# Disable: systemctl stop rtx3090-fan-curve (the fans go back to the driver),
#          or remove this file from ./default.nix.
{ config, pkgs, ... }:
let
  rtx3090 = "GPU-fe6604a2-e3a8-7eb0-2716-8fb9d8327cba";
  python = pkgs.python3.withPackages (ps: [ ps.nvidia-ml-py ]);
  fanCurve = "${python}/bin/python3 ${./scripts/rtx3090-fan-curve.py} --uuid ${rtx3090}";
in
{
  systemd.services.rtx3090-fan-curve = {
    description = "Quiet load fan curve for the RTX 3090";
    wantedBy = [ "multi-user.target" ];
    wants = [
      "nvidia-persistenced.service"
      "vram-temp-monitor.service"
    ];
    after = [
      "nvidia-persistenced.service"
      "rtx3090-power-cap.service"
      "vram-temp-monitor.service"
    ];
    # The driver's NVML library, the one nvidia-smi in ./power-cap.nix uses.
    environment.LD_LIBRARY_PATH = "${config.hardware.nvidia.package}/lib";
    # Five failures in ten minutes (a driver that will not answer) and the unit
    # stays failed, with the fans on the driver's curve.
    startLimitIntervalSec = 600;
    startLimitBurst = 5;
    serviceConfig = {
      ExecStart = "${fanCurve} --core-points 60:50,68:58,74:68 --mem-points 80:55,86:72 --core-auto 78 --mem-auto 90 --cool-s 600 --mem-file /run/vram-temp/rtx3090";
      # After every stop, crash or kill, whatever the script managed itself.
      ExecStopPost = "${fanCurve} --release";
      Restart = "on-failure";
      RestartSec = 30;
      SyslogLevelPrefix = true;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateNetwork = true;
    };
  };
}
