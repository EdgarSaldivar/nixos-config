# edoras — full-rate tensor cores on the RTX 3090 (gpu-unlock).
#
# GeForce Ampere runs FP16/BF16/TF32 tensor math with FP32 accumulation at half
# the rate of the same silicon sold as RTX A-series. gpu-unlock is a kernel
# module that, before the NVIDIA driver binds the card, writes the speed
# selectors back to full rate and resets the GPU. Upstream lists Ampere GeForce
# as stable. It flashes nothing: the unlock lasts until the card loses power,
# and this module reapplies it on every boot.
#
# What it buys is prefill: prompt and image processing. Token generation is
# memory-bound and does not change. (The sheet reader's model moved to the
# A4000 on 2026-11-20; see ./inference.nix.)
#
# ONLY THE 3090, MATCHED BY DEVICE ID. `targets=all` does not mean every NVIDIA
# card: gpu_unlock enumerates only the PCI vendor+device ids in its recipe table
# (kernel/gpu_unlock/recipes.c at the pinned commit). The 3090 (10de:2204) is in
# it; the A4000 (10de:24b0) is not, being a workstation card that already runs at
# full rate, so the module never touches it. Checked 2026-12-04 against 7eb51bc.
# This replaces a pinned PCI address (0000:01:00.0), which breaks silently when
# the bus is renumbered (it did on nardol, 2026-12-04, after an NVMe was added).
# ⛔ On any gpu-unlock pin bump, check that recipes.c still does not list 0x24b0.
#
# The recipe is the one documented in the nixpkgs manual (CUDA section,
# "Unlocking GeForce tensor core throughput"): the module must load in the
# initrd before udev or the module loader can bind NVIDIA, which listing it in
# boot.initrd.kernelModules does not guarantee, hence the explicit unit. It
# needs systemd in the initrd, which this host has.
#
# Verify after boot. A successful unit exit alone does not mean a GPU unlocked:
#   journalctl -k -b --grep=gpu_unlock      # one "unlocked" line, for the 3090 only
# Disable: remove the gpu_unlock.targets parameter and reboot.
#
# Non-fatal: the unit is only wanted by sysinit.target, and the `-` on ExecStart
# keeps a failed load from failing the unit; the card then simply boots stock.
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
    description = "Unlock RTX 3090 tensor core throughput";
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
      ExecStart = "-/bin/modprobe gpu_unlock";
    };
  };
}
