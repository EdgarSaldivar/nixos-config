# erelas — keep every CUDA job off the RTX 3090's one bad core.
#
# GPC 5, TPC 2, SM 1 (1 of 82) is faulty: every crash logged in 2026-12 named it
# (Xid 13 and 31), and heavy kernels that landed there hung the job, or took the
# whole host down. The card can only be told to avoid a pair of cores, so the
# good neighbour, SM 0, goes unused as well: 80 of 82 cores remain.
#
# The driver numbers that pair 11, hence bit 11. ⛔ The number belongs to this
# card, in this slot, on this driver version. After changing any of them, ask the
# driver again and correct the mask (docs/runbooks/erelas/install.md, "The bad
# core"). The assertion below stops a driver update from skipping that step.
{ config, ... }:
let
  checkedDriver = "595.99.02";
in
{
  fleet.nvidiaHeadless.skipTpcMask = "0x800";

  assertions = [
    {
      assertion = config.hardware.nvidia.package.version == checkedDriver;
      message = ''
        erelas: the bad core's number was checked on NVIDIA driver ${checkedDriver}, not
        ${config.hardware.nvidia.package.version}. Check it again before updating
        hosts/nixos/erelas/skip-bad-core.nix.
      '';
    }
  ];
}
