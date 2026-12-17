# edoras — CPU package power limit, 125 W sustained and burst.
#
# The board ships with both of the i9-10850K's package power limits switched
# off: BIOS F2 leaves the long-term (PL1) and short-term (PL2) limits at
# 4095 W, the largest value the register holds. Intel's figures for the chip
# are 125 W sustained, which the package itself reports as its long-term
# maximum, and 250 W for 56 s. With neither in force the only brake left is the
# 100 C junction ceiling, so every multi-core job ran the CPU up to it.
#
# Measured 2026-12-17, case air 24-29 C, with `sha256sum /dev/zero` threads
# pinned one per core and package power read from RAPL's energy counter:
#
#   limit   threads   package   package temperature          clock
#   none    1         47 W      64 C after 15 s              5.1 GHz
#   none    4         97 W      74 C in 15 s, 82 C at 5 min  5.0 GHz
#   none    10        222 W     92 C within 2 s (stopped)    5.0 GHz
#   125 W   10        113 W     69-74 C over 45 s            4.36 GHz
#   125 W   20        118 W     73-77 C over 45 s            4.27 GHz
#
# So the limit costs about 13 % of clock speed when every core is busy, and
# nothing at four threads or fewer, which never reach it. The burst limit is
# set to the same 125 W: at 222 W the package was at 92 C inside two seconds,
# so a burst allowance buys a temperature spike and no finished work.
#
# The firmware does not lock the register, so this is a plain sysfs write and
# needs no reboot. Nothing on this host changes the limit afterwards, so it is
# written once at boot rather than held as ./power-cap.nix holds the 3090's. A
# write that fails or does not read back fails the unit: a locked register
# must not pass for a limit.
#
# Reading the value back is not proof that the CPU obeys it. The proof is the
# package power under load; docs/runbooks/edoras/install.md has the command.
#
# Watch: journalctl -u cpu-power-cap
#
# RAPL_DOMAIN exists for checks/edoras-cpu-power-cap.nix, which runs this
# script against a directory of ordinary files. The script uses shell builtins
# only, so the check needs nothing built for this host's platform.
_:
let
  watts = 125;
in
{
  # Loaded by CPU match during device discovery anyway; named here so the
  # domain exists before the unit runs rather than usually before it.
  boot.kernelModules = [ "intel_rapl_msr" ];

  systemd.services.cpu-power-cap = {
    description = "Limit the CPU package to ${toString watts} W";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-modules-load.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      SyslogLevelPrefix = true;
    };
    script = ''
      set -eu
      domain="''${RAPL_DOMAIN:-/sys/class/powercap/intel-rapl:0}"
      want=${toString (watts * 1000000)}

      # intel-rapl:0 is the package on a one-socket board. Anything else there
      # (a renumbered or platform-wide domain) is not what was measured.
      read -r name < "$domain/name"
      if [ "$name" != package-0 ]; then
        echo "<3>$domain is '$name', not the CPU package; limiting nothing"
        exit 1
      fi

      # Constraint 0 is the long-term limit and 1 the short-term one; both get
      # the same value, so their order does not matter here.
      for c in 0 1; do
        read -r kind < "$domain/constraint_''${c}_name"
        read -r was < "$domain/constraint_''${c}_power_limit_uw"
        if ! echo "$want" > "$domain/constraint_''${c}_power_limit_uw"; then
          echo "<3>cannot write the $kind limit; the firmware may have locked it"
          exit 1
        fi
        read -r now < "$domain/constraint_''${c}_power_limit_uw"
        if [ "$now" != "$want" ]; then
          echo "<3>the $kind limit reads $now uW after writing $want"
          exit 1
        fi
        echo "<6>$kind limit: $was -> $now uW"
      done
    '';
  };
}
