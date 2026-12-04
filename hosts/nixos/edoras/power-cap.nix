# edoras — RTX 3090 power cap, 280 W (stock 420 W, max 450 W).
#
# The cap protects the card's GDDR6X, which the core temperature hides.
# Measured 2026-11-15 with ./vram-temp.nix, under gpu-burn -tc (tensor cores,
# unlocked by ./gpu-unlock.nix) with both cards loaded:
#
#   limit   GDDR6X junction                 core   3090 throughput
#   420 W   104 C within 3 minutes (abort)  80 C   83.4 TFLOP/s
#   300 W   86-88 C plateau over 10 min     71 C   67.2 TFLOP/s
#
# 300 W was the boot value from then until 2026-12-04. Runtime limits from
# 250 to 350 W were set by hand from 2026-11-19, and on 2026-12-04 the owner
# first picked 320 W as the default. Under inference that day, a stretch
# drawing 277-310 W took the junction to 96 C (./vram-temp.nix's "hot" line)
# while a hand-started core-only version of ./fan-curve.nix held the fans at
# 63 %, and it stayed at 92-94 C at 310 W even on the driver's own 89 %:
# warmer than the burn's 300 W plateau, only 8-12 C under the 104 C abort
# line. So the owner settled on 280 W the same day, under the burn-tested
# 300 W. A "hot" warning in vram-temp-monitor's journal under a real workload
# is the signal to come down further. ./fan-curve.nix hands the fans back to
# the driver at 90 C.
#
# The card is selected by UUID, never by index, because PCI order can change.
# The limit holds while the driver stays loaded, which nvidia-persistenced
# ensures; this unit reapplies it on every boot.
{ config, ... }:
let
  watts = 280;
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
