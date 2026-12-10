# erelas — a hang ends in a reboot, not in a box that waits for someone to
# press reset. It mirrors ../edoras/recovery.nix: erelas is at home, but it is
# meant to serve unattended, and a GPU host that sits hung overnight loses the
# night's jobs.
{ ... }:
{
  # systemd pets the hardware watchdog; a hung kernel reboots itself.
  #
  # The same pair as minas-tirith, also an AMD server board with a BMC (see its
  # hardware-health.nix): `sp5100_tco` is the AMD chipset watchdog, but on
  # server boards the BMC often owns that hardware and the driver then refuses
  # to bind, and without a bound driver systemd runs with NO watchdog at all,
  # silently. `ipmi_watchdog` is the BMC's own. Both are loaded; whichever binds
  # first is /dev/watchdog0, the one systemd pets. Verify on first boot:
  #   ls -l /dev/watchdog*
  #   wdctl                       # which driver claimed /dev/watchdog0
  #
  # `ipmi_devintf` gives ipmitool its in-band /dev/ipmi0 (BMC state, sensors,
  # the SEL) without going over the network.
  boot.kernelModules = [
    "sp5100_tco"
    "ipmi_watchdog"
    "ipmi_devintf"
  ];
  systemd.settings.Manager = {
    RuntimeWatchdogSec = "30s";
    RebootWatchdogSec = "10min";
  };

  # Reboot ten seconds after a kernel panic instead of halting at it.
  boot.kernel.sysctl."kernel.panic" = 10;

  # Decoded machine-check and PCIe AER records, ECC memory errors (amd64_edac,
  # autoloaded for this CPU), and SMART, so a failing part leaves evidence. The
  # BMC's own event log (`sudo ipmitool sel elist`) holds what happened while the
  # OS was down: power faults, PSU and fan events. Both cards were moved
  # between hosts; an AER storm or an Xid after the move is a seating or riser
  # problem to rule out first.
  hardware.rasdaemon.enable = true;
  services.smartd = {
    enable = true;
    autodetect = true;
  };

  # Weekly trim rather than the `discard` mount option; pairs with `nodiscard`
  # in ./disko.nix.
  services.fstrim = {
    enable = true;
    interval = "weekly";
  };
}
