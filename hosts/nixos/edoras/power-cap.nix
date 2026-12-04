# edoras — RTX 3090 power cap, 320 W (stock 420 W, max 450 W).
#
# The cap protects the card's GDDR6X, which the core temperature hides.
# Measured 2026-11-15 with ./vram-temp.nix, under gpu-burn -tc (tensor cores,
# unlocked by ./gpu-unlock.nix) with both cards loaded:
#
#   limit   GDDR6X junction                 core   3090 throughput
#   420 W   104 C within 3 minutes (abort)  80 C   83.4 TFLOP/s
#   300 W   86-88 C plateau over 10 min     71 C   67.2 TFLOP/s
#
# 300 W was the boot value from then until 2026-12-04, when the owner made
# 320 W the default (runtime limits between 250 and 350 W had been set by hand
# since 2026-11-19). 320 W has not been burn-tested. Under inference on
# 2026-12-04, a stretch drawing 277-310 W took the junction to 96 C
# (./vram-temp.nix's "hot" line) while a hand-started core-only version of
# ./fan-curve.nix held the fans at 63 %, and it stayed at 92-94 C at 310 W on
# the driver's own 89 %: warmer than the burn's 300 W plateau, 8-12 C under
# the 104 C abort line. ./fan-curve.nix now hands the fans back to the driver
# at 90 C. A "hot" warning in vram-temp-monitor's journal under a real
# workload is the signal to come back down.
#
# The card is selected by UUID, never by index, because PCI order can change.
# The limit holds while the driver stays loaded, which nvidia-persistenced
# ensures; this unit reapplies it on every boot.
{ config, ... }:
let
  watts = 320;
  rtx3090 = "GPU-fe6604a2-e3a8-7eb0-2716-8fb9d8327cba";
  nvidiaSmi = "${config.hardware.nvidia.package.bin}/bin/nvidia-smi";
in
{
  systemd.services.rtx3090-power-cap = {
    description = "Cap the RTX 3090 at ${toString watts} W";
    wantedBy = [ "multi-user.target" ];
    wants = [ "nvidia-persistenced.service" ];
    after = [ "nvidia-persistenced.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${nvidiaSmi} -i ${rtx3090} -pl ${toString watts}";
    };
  };
}
