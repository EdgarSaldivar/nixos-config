# edoras — RTX 3090 power cap, 250 W (stock 420 W, max 450 W), held while running.
#
# The cap protects the card's GDDR6X, which the core temperature hides.
# Measured 2026-11-15 with modules/nixos/fleet/vram-temp.nix, under gpu-burn -tc (tensor cores,
# unlocked by ./gpu-unlock.nix) with both cards loaded:
#
#   limit   GDDR6X junction                 core   3090 throughput
#   420 W   104 C within 3 minutes (abort)  80 C   83.4 TFLOP/s
#   300 W   86-88 C plateau over 10 min     71 C   67.2 TFLOP/s
#
# 300 W was the boot value from then until 2026-12-04. Runtime limits from
# 250 to 350 W were set by hand from 2026-11-19, and on 2026-12-04 the owner
# first picked 320 W as the default. Under inference that day, a stretch
# drawing 277-310 W took the junction to 96 C (modules/nixos/fleet/vram-temp.nix's "hot" line)
# while a hand-started core-only version of rtx3090-fan-curve.nix held the fans at
# 63 %, and it stayed at 92-94 C at 310 W even on the driver's own 89 %:
# warmer than the burn's 300 W plateau, only 8-12 C under the 104 C abort
# line. So the owner settled on 280 W that morning, under the burn-tested 300 W.
# At 280 W a 15-minute training run still took the junction to 90 C, where
# rtx3090-fan-curve.nix hands the fans back to the driver; the next run, at 250 W,
# averaged 82 C and peaked at 88 C over its first 45 minutes. So the owner made
# it 250 W the same day. A "hot" warning in vram-temp-monitor's journal under a
# real workload is the signal to come down further.
#
# ⛔ THIS IS A CEILING, NOT A BOOT DEFAULT. Several agents and workloads share the
# card, and job scripts set their own limits with `nvidia-smi -pl` (350 W in some
# of them), which then outlive the job. The service sets the cap at start, then
# checks every 30 s and brings a higher limit back down, logging what it found.
# A lower limit is left alone. To run above it, change `watts` here.
#
# Watch: journalctl -u rtx3090-power-cap
#
# The card is selected by UUID, never by index, because PCI order can change.
# nvidia-persistenced keeps the driver loaded, so the limit holds between jobs.
{ config, pkgs, ... }:
let
  watts = 250;
  rtx3090 = "GPU-fe6604a2-e3a8-7eb0-2716-8fb9d8327cba";
  nvidiaSmi = "${config.hardware.nvidia.package.bin}/bin/nvidia-smi";
  setCap = "${nvidiaSmi} -i ${rtx3090} -pl ${toString watts}";
  holdCap = pkgs.writeShellApplication {
    name = "rtx3090-hold-power-cap";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      while sleep 30; do
        # "350.00" -> 350. A driver that will not answer ends the script, and
        # systemd starts it again.
        now="$(${nvidiaSmi} -i ${rtx3090} --query-gpu=power.limit --format=csv,noheader,nounits)"
        if [ "''${now%%.*}" -gt ${toString watts} ]; then
          echo "found a $now W limit; back to ${toString watts} W"
          ${setCap}
        fi
      done
    '';
  };
in
{
  systemd.services.rtx3090-power-cap = {
    description = "Hold the RTX 3090 at ${toString watts} W or less";
    wantedBy = [ "multi-user.target" ];
    wants = [ "nvidia-persistenced.service" ];
    after = [ "nvidia-persistenced.service" ];
    serviceConfig = {
      ExecStartPre = setCap;
      ExecStart = "${holdCap}/bin/rtx3090-hold-power-cap";
      Restart = "always";
      RestartSec = 30;
    };
  };
}
