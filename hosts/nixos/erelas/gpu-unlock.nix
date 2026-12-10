# erelas — full-rate tensor cores on BOTH cards, the RTX 3090 and the RTX 3060
# (gpu-unlock).
#
# GeForce Ampere runs FP16/BF16/TF32 tensor math with FP32 accumulation at half
# the rate of the same silicon sold as RTX A-series. gpu-unlock is a kernel
# module that, before the NVIDIA driver binds a card, writes the speed
# selectors back to full rate and resets the GPU. It flashes nothing: the
# unlock lasts until the card loses power, and this module reapplies it on
# every boot. The gain is prefill (prompt, image and audio-encoder work);
# token generation is memory-bound and does not change.
#
# Upstream's table at the pinned revision (pkgs/gpu-unlock) lists every RTX 30
# card, the 3060 included, as stable; its README measures the 3060 12 GB at
# 27 -> 51 TFLOPS dense FP16. edoras's 3090 has unlocked at every boot since
# 2026-11-26.
#
# MATCH BY DEVICE ID (`targets=all`), as nardol does, not by PCI address as
# edoras does. edoras pins an address only to keep its A4000, a workstation
# card that is already full-rate, out of a needless reset. Both cards here are
# GeForce and both want the unlock, and the recipe table matches only supported
# GeForce dies by vendor+device id, so `all` is exact and survives the PCI
# renumbering a slot change causes.
#
# The recipe is the one in the nixpkgs manual (CUDA section, "Unlocking GeForce
# tensor core throughput"): the module must load in the initrd before udev or
# the module loader can bind NVIDIA, hence the explicit unit. It needs systemd
# in the initrd, which is this release's default.
#
# NON-FATAL, as on nardol: the `-` prefix means a module that fails to load
# leaves the cards stock rather than holding up the boot. A failure is not the
# only risk: a reset that never returns would hold sysinit, and with it udev
# and the NVMe, in every generation, since they all carry the same parameter.
# So the start is also bounded (TimeoutStartSec): past it systemd kills the
# load, marks the unit failed and the boot goes on with whatever cards came
# back. This is the 3060's first boot-time unlock, and the first of two cards
# together, so that bound is not hypothetical caution.
#
# Verify after boot. A clean unit exit alone does not mean a GPU unlocked:
#   journalctl -k -b --grep=gpu_unlock      # an "unlocked" line for EACH card
# Disable: remove the gpu_unlock.targets parameter and power-cycle.
{ config, ... }:
let
  gpuUnlock = config.boot.kernelPackages.callPackage ../../../pkgs/gpu-unlock { };
in
{
  # The unit below exists only in a systemd initrd. That is this release's
  # default (evaluated true 2026-12-09); said here so a change of default
  # cannot silently drop the unlock.
  boot.initrd.systemd.enable = true;

  boot.extraModulePackages = [ gpuUnlock ];
  hardware.firmware = [ gpuUnlock.firmware ];
  boot.initrd.availableKernelModules = [ "gpu_unlock" ];
  boot.kernelParams = [ "gpu_unlock.targets=all" ];

  boot.initrd.systemd.services.gpu-unlock = {
    description = "Unlock RTX 3090 and RTX 3060 tensor core throughput";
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
      # `-` prefix: a failed load must not block the boot; the cards stay stock.
      ExecStart = "-/bin/modprobe gpu_unlock";
      # A hung load must not either. Each unlock is a GPU reset of a few
      # seconds; 90 s covers two with a wide margin.
      TimeoutStartSec = "90s";
    };
  };
}
