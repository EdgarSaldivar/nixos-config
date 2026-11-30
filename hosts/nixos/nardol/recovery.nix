# nardol — a hang ends in a reboot, not in a box that waits for someone to
# press reset.
#
# nardol froze outright on 2026-11-29: the OS stopped with no kernel message
# and stayed dead until it was reset by hand. Earlier boots ended the same
# way, and the boot after one of them (2026-11-17) reported a fatal machine
# check in a CPU core (Bank 5, execution unit). The cause is still open. This
# file only shortens the outage and keeps the evidence; it mirrors
# ../edoras/recovery.nix.
{ ... }:
{
  # systemd pets the AMD chipset watchdog (sp5100_tco, "SP5100 TCO timer" on
  # this X570 board). If the whole OS stops for 30 s, kernel and systemd both,
  # the chipset resets the machine. Heavy load, a game, a stuck program or a
  # network drop do not stop PID 1 from petting it, so none of them fires it.
  #
  # The driver already autoloads by PCI ID here. It is listed anyway because
  # systemd treats a missing /dev/watchdog as "no watchdog" without a word
  # (see ../minas-tirith/hardware-health.nix). nardol is AMD only, so naming
  # the AMD driver cannot fail systemd-modules-load the way naming another
  # vendor's would.
  #
  # Not yet seen to fire on this board. Verify after the first switch:
  #   wdctl                                     # SP5100 TCO timer, 30 s
  #   systemctl show -p RuntimeWatchdogUSec     # 30s
  boot.kernelModules = [ "sp5100_tco" ];
  systemd.settings.Manager = {
    RuntimeWatchdogSec = "30s";
    RebootWatchdogSec = "10min";
  };

  # Reboot ten seconds after a kernel panic instead of halting at it, and make
  # a hard lockup (a CPU the NMI watchdog finds stuck with interrupts off) such
  # a panic. kernel.softlockup_panic stays off on purpose: a soft lockup can be
  # a busy box that is still working, and the owner wants no false reboots.
  boot.kernel.sysctl = {
    "kernel.panic" = 10;
    "kernel.hardlockup_panic" = 1;
  };

  # Decoded machine-check records, so a failing core leaves evidence. A fatal
  # check resets the box before rasdaemon can write it; the next kernel prints
  # it early in boot instead (`journalctl -b -k | grep 'Hardware Error'`).
  hardware.rasdaemon.enable = true;
}
