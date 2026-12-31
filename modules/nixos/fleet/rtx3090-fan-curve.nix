# fleet.rtx3090FanCurve — a quieter fan curve for an RTX 3090 while it works.
#
# Graduated from hosts/nixos/edoras/ when erelas became its second consumer
# (modules/README.md). Everything measured below was measured on edoras's card.
# erelas runs the same curve at 280 W, above the 250 W it was settled at, so
# expect the 90 C guard to hand the fans back during heavy stretches there.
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
# fans, which is quieter than anything here. erelas's card always holds a loaded
# model, so there `restBelow` also leaves a cool card to the driver. The driver takes the fans back at
# once, for 10 minutes, when the core reaches 78 C, the GDDR6X reaches 90 C, or
# the card reports any thermal slowdown; and for as long as the GDDR6X reading
# is missing or older than a minute (no reading, no curve).
#
# Measured by hand on 2026-12-04 with the same curve on the core alone, under an
# inference job drawing 190-240 W: fans 83 % -> 60-63 %, core 68-71 C, no
# thermal slowdown. The GDDR6X term came the same day, when a 277-310 W stretch
# of the same job took the junction from 82-84 C to 96 C (modules/nixos/fleet/vram-temp.nix's
# "hot" line) with the fans at 63 %; even on the driver's 89 % it then held
# 92-94 C at 310 W. That is why edoras's power-cap.nix is 250 W, not the 320 W first
# picked: the quiet curve mostly holds below about 250-280 W, and above that
# expect the 90 C guard to hand the fans back during heavy stretches.
#
# The script is ./scripts/rtx3090-fan-curve.py; ./tests/ checks its decisions
# (checks/rtx3090-fan-curve.nix). It runs as root because NVML only lets root set
# fan speeds. The card is this host's 3090 in lib/gpu-seats.nix, by UUID.
#
# ⛔ ONE CURVE AT A TIME. While any process whose command line contains
# `fancurve.py` (the hand-started copy this replaces) is running, the service
# leaves the fans alone and logs why; it takes over once that copy stops.
#
# Watch:   journalctl -u rtx3090-fan-curve
# Disable: systemctl stop rtx3090-fan-curve (the fans go back to the driver),
#          or unset fleet.rtx3090FanCurve.enable.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet.rtx3090FanCurve;
  cards = lib.filter (s: s.host == config.networking.hostName && s.card == "3090") (
    (import ../../../lib/gpu-seats.nix).seats
  );
  rtx3090 = (lib.head cards).uuid;
  python = pkgs.python3.withPackages (ps: [ ps.nvidia-ml-py ]);
  fanCurve = "${python}/bin/python3 ${./scripts/rtx3090-fan-curve.py} --uuid ${rtx3090}";
in
{
  options.fleet.rtx3090FanCurve = {
    enable = lib.mkEnableOption "the quiet load fan curve for this host's RTX 3090";
    restBelow = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      description = ''
        Leave the fans to the driver while the core is below this many degrees
        and the memory below the curve's first point. For a card that always has
        a process, such as a loaded model, on which the fans would otherwise
        never stop.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.length cards == 1;
        message = "fleet.rtx3090FanCurve needs exactly one 3090 for this host in lib/gpu-seats.nix";
      }
      {
        assertion = config.fleet.vramTemp.enable;
        message = "fleet.rtx3090FanCurve reads the memory temperature fleet.vramTemp provides";
      }
    ];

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
        ExecStart = "${fanCurve} --core-points 60:50,68:58,74:68 --mem-points 80:55,86:72 --core-auto 78 --mem-auto 90 --cool-s 600 --mem-file /run/vram-temp/rtx3090${
          lib.optionalString (cfg.restBelow != null) " --rest-below ${toString cfg.restBelow}"
        }";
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
  };
}
