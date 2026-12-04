# nardol — full-rate tensor cores on the RTX 4090 (gpu-unlock).
#
# GeForce Ada (like Ampere) runs FP16/BF16/TF32 tensor math with FP32
# accumulation at half the rate of the same silicon sold as an RTX A-series or
# datacenter card. gpu-unlock is a kernel module that, before the NVIDIA driver
# binds the card, writes the speed selectors back to full rate and resets the
# GPU. It flashes nothing: the unlock lasts until the card loses power, and this
# module reapplies it on every boot (and after resume). A power-off returns the
# card to stock, so the fallback is always the untouched factory state.
#
# Measured on nardol 2026-12-04 at the 320 W quiet cap, bit-identical outputs:
# TF32 GEMM 76.4 -> 98.3 TFLOPS (+29%), BF16 138.3 -> 147.4 (+7%). At the stock
# 450 W limit the 10-29 runtime trial saw TF32 +60% and BF16 +13%. The gain is
# in prefill (prompt and image processing) and training; token generation is
# memory-bound and does not change. Upstream lists Ada as experimental; nardol's
# 4090 (VBIOS 95.02.47.00.01) unlocked cleanly by hand on 2026-10-29 and again
# on 2026-12-04.
#
# MATCH BY DEVICE ID, NOT PCI ADDRESS. nardol has exactly one supported GeForce
# card. gpu_unlock's recipe table (kernel/gpu_unlock/recipes.c) matches only
# supported GeForce dies by PCI vendor+device id, so `targets=all` unlocks the
# 4090 and nothing else, and it keeps working if the card's PCI address changes.
# It did change: the 2026-12-04 NVMe install moved the 4090 from 0000:0e:00.0 to
# 0000:0f:00.0, which broke an address-pinned runtime script. `all` is correct
# here precisely because there is nothing else to exclude. (edoras pins an
# address instead — see hosts/nixos/edoras/gpu-unlock.nix — only because it has a
# second card, the A4000, that is already full-rate and must not be reset.)
#
# The recipe is the one in the nixpkgs manual (CUDA section, "Unlocking GeForce
# tensor core throughput"): the module must load in the initrd before udev or
# the module loader can bind NVIDIA, which listing it in
# boot.initrd.availableKernelModules does not by itself guarantee, hence the
# explicit unit. It needs systemd in the initrd, which this host has (boot.nix).
#
# NON-FATAL BY DESIGN. The unit is Wants-, not Requires-, ordered before
# sysinit.target, and its ExecStart carries a `-` prefix, so a missing or failing
# module never holds up the boot: the card simply stays stock. The module itself
# returns success when no target matches and drops any card it cannot unlock.
#
# Verify after boot. A clean unit exit alone does not mean the GPU unlocked:
#   journalctl -k -b --grep=gpu_unlock      # an "unlocked" line for the 4090
# and compare TF32 against ~86 TFLOPS stock / ~137 unlocked at 450 W (lower at
# the 320 W quiet cap: ~76 stock, ~98 unlocked).
# Disable: remove the gpu_unlock.targets parameter and reboot (or power-cycle).
{ config, ... }:
let
  gpuUnlock = config.boot.kernelPackages.callPackage ../../../pkgs/gpu-unlock { };
in
{
  boot.extraModulePackages = [ gpuUnlock ];
  hardware.firmware = [ gpuUnlock.firmware ];
  boot.initrd.availableKernelModules = [ "gpu_unlock" ];
  boot.kernelParams = [ "gpu_unlock.targets=all" ];

  boot.initrd.systemd.services.gpu-unlock = {
    description = "Unlock RTX 4090 tensor core throughput";
    wantedBy = [ "sysinit.target" ];
    before = [
      "sysinit.target"
      "systemd-modules-load.service"
      "systemd-udevd.service"
      "systemd-udev-trigger.service"
    ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # `-` prefix: a failed load must not block the boot; the card stays stock.
      ExecStart = "-/bin/modprobe gpu_unlock";
    };
  };
}
