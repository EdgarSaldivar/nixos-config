# edoras's CPU cooler record (hosts/nixos/edoras/cooler-watch.nix).
#
# The watcher exists to tell a failing cooler from a working one under load,
# and its mistakes are quiet. If it warns on a healthy load it is noise that
# gets ignored. If it stays silent on the 2026-12-15 signature, every core
# near 100 C under a light load, or exits on a sensor that will not read, the
# next failure leaves no more evidence than the last two did. So the cases
# below are those, the pump that stops, and the wiring that puts the right
# sensor driver on the box.
#
# The script is the RENDERED one, from the evaluated configuration, run one
# sample at a time against a directory of ordinary files standing in for /sys.
# A directory where a file should be stands in for a sensor whose read errors.
{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:
let
  edoras = nixosConfigurations.edoras.config;
  unit = edoras.systemd.services.cpu-cooler-watch;
  script = pkgs.writeText "cpu-cooler-watch.rendered.sh" unit.script;
  it87 = lib.findFirst (p: lib.hasPrefix "it87-" p.name) null edoras.boot.extraModulePackages;

  wiring =
    assert lib.assertMsg (it87 != null)
      "edoras cooler-watch: the out-of-tree it87 driver is no longer installed; the kernel's own does not bind the chip the tachometers are on";
    assert lib.assertMsg
      (
        lib.any (lib.hasSuffix "/updates") it87.makeFlags
        && !(lib.any (lib.hasInfix "/kernel/drivers/hwmon") it87.makeFlags)
      )
      "edoras cooler-watch: the out-of-tree it87 is not installed into updates/; beside the kernel's own, nothing says which of the two loads";
    assert lib.assertMsg (lib.elem "it87" edoras.boot.kernelModules)
      "edoras cooler-watch: it87 is no longer loaded at boot";
    assert lib.assertMsg
      (lib.hasInfix "options it87 ignore_resource_conflict=1" edoras.boot.extraModprobeConfig)
      "edoras cooler-watch: without ignore_resource_conflict=1 the driver finds the chip and refuses to bind";
    assert lib.assertMsg (lib.elem "multi-user.target" unit.wantedBy)
      "edoras cooler-watch: nothing starts the watcher at boot";
    "ok";
in
pkgs.runCommand "edoras-cooler-watch"
  {
    nativeBuildInputs = [
      pkgs.bash
      pkgs.shellcheck
      pkgs.gnugrep
    ];
    inherit wiring;
  }
  ''
    shellcheck --shell=bash ${script}

    sys=$PWD/sysfs
    core=$sys/sys/class/hwmon/hwmon1
    dimm=$sys/sys/class/hwmon/hwmon2
    ite=$sys/sys/class/hwmon/hwmon6
    ite2=$sys/sys/class/hwmon/hwmon7
    rapl="$sys/sys/class/powercap/intel-rapl:0"

    # A stand-in for /sys as it is after a boot: both ITE chips bound, and
    # beside the inputs the other files real sysfs has, none of them a reading.
    build() {
      rm -rf "$sys"
      mkdir -p "$core" "$dimm" "$ite" "$ite2" "$rapl"
      echo coretemp > "$core/name"
      echo 100000 > "$core/temp1_crit"
      echo 80000 > "$core/temp2_max"
      echo "Core 0" > "$core/temp2_label"
      echo jc42 > "$dimm/name"
      echo 33000 > "$dimm/temp1_input"
      echo it8689 > "$ite/name"
      echo it87952 > "$ite2/name"
      for i in 2 3 4; do echo 0 > "$ite/fan''${i}_input"; done
      for i in 1 2 3; do echo 0 > "$ite2/fan''${i}_input"; done
      echo 262143328850 > "$rapl/max_energy_range_uj"
    }
    # cores <package> <ten core temperatures>
    cores() { local i=1 t; for t in "$@"; do echo "$((t * 1000))" > "$core/temp''${i}_input"; i=$((i + 1)); done; }
    # fans <fan1> <fan5>
    fans() { echo "$1" > "$ite/fan1_input"; echo "$2" > "$ite/fan5_input"; }
    now=1000
    energy=0
    # One minute passes, then one sample.
    sample() {
      now=$((now + 60))
      COOLER_WATCH_SYSFS=$sys COOLER_WATCH_ONCE=1 COOLER_WATCH_NOW=$now RUNTIME_DIRECTORY=$PWD/run bash ${script}
    }
    # tick <watts>: that minute is spent at this package power.
    tick() {
      energy=$((energy + $1 * 60 * 1000000))
      echo "$energy" > "$rapl/energy_uj"
      sample
    }
    # The service restarts: systemd empties the runtime directory.
    restart() { rm -rf run; mkdir run; }
    fresh() { build; restart; now=1000; energy=0; echo 0 > "$rapl/energy_uj"; }
    fail() {
      {
        echo "FAIL: $1"
        echo "--- output was:"
        cat out
      } >&2
      exit 1
    }

    # 1. A healthy four-thread load, as measured: busy cores at 88, idle ones
    #    at 57. Ten minutes of it is not an alarm, and the line carries the
    #    power and both speeds.
    fresh; cores 88 88 87 86 88 57 56 57 55 56 57; fans 3409 1415
    for _ in 1 2 3 4 5 6 7 8 9 10; do tick 100 || fail "the script exited on a healthy machine"; done > out
    grep -q '^<[0-4]>' out && fail "a healthy load raised an alarm"
    head -n 1 out | grep -q '^<6>? W, ' || fail "the first sample has a power, with nothing to measure it from"
    grep -q '^<6>100 W, cores 55-88 C, dimm 33 C, fan1 3409 rpm, fan5 1415 rpm$' out || fail "the record line is not what the runbook says it is"
    # The power is the last minute's, not an average since the start.
    tick 20 > out
    grep -q '^<6>20 W, ' out || fail "the power is not the last minute's"

    # 2. One core pinned at the ceiling while the rest are cool is a load, not
    #    a cooler: the hottest core must never be what raises the alarm.
    fresh; cores 100 100 62 61 60 61 62 60 61 62 60; fans 3409 1415
    for _ in 1 2 3 4 5 6 7 8; do tick 60; done > out
    grep -q '^<[0-4]>' out && fail "one hot core was taken for a failed cooler"

    # 3. The 2026-12-15 signature: every core near 100 C under a light load
    #    (50 W here; the day itself has no power record). Silent for four
    #    minutes, an alarm from the fifth, naming the power.
    fresh; cores 100 99 100 100 98 98 99 97 97 99 97; fans 3409 1415
    for _ in 1 2 3 4; do tick 50; done > out
    grep -q '^<4>' out && fail "alarmed before five minutes"
    tick 50 > out
    grep -q '^<4>every core at 90 C or more for 5 min (coolest 97 C) at 50 W: the cooler is not shedding heat$' out || fail "the failure signature raised no alarm"
    # It cools, then heats again: the five minutes start over.
    cores 60 60 59 58 60 57 56 57 55 56 57; tick 20 > out
    cores 100 99 100 100 98 98 99 97 97 99 97
    for _ in 1 2 3 4; do tick 50; done > out
    grep -q '^<4>' out && fail "the hot count did not reset after a cool sample"

    # 4. The pump stops: an error on the very next sample, by name, and the
    #    radiator fan is not accused.
    fresh; cores 60 60 59 58 60 57 56 57 55 56 57; fans 3409 1415
    tick 40 > out
    grep -q '^<3>' out && fail "a turning pump was reported stopped"
    fans 0 1415; tick 40 > out
    grep -q '^<3>fan1 is not turning' out || fail "a stopped pump raised no error"
    grep -q '^<3>fan5' out && fail "the fan that is still turning was reported stopped"
    grep -q ', fan1 0 rpm, fan5 1415 rpm$' out || fail "the stopped tachometer dropped out of the record"
    # The service restarts with the pump still stopped (a deploy, or a reboot
    # to see whether it recovers). Nothing remembers that it ever turned, and
    # it is still an error: a stopped pump must not read as an empty header.
    restart; tick 40 > out
    grep -q '^<3>fan1 is not turning' out || fail "a pump already stopped when the service starts raised no error"
    # Both stopped is two errors, and not a missing driver.
    fans 0 0; tick 40 > out
    [ "$(grep -c '^<3>fan[15] is not turning' out)" = 2 ] || fail "two stopped tachometers are not two errors"
    grep -q '^<4>' out && fail "stopped tachometers were blamed on the driver"
    # -1 is the driver's word for a count it cannot use.
    fans -1 1415; tick 40 > out
    grep -q '^<3>fan1 is not turning' out || fail "-1 rpm was taken for a turning pump"

    # 5. Between a switch and the next boot the kernel's own driver is the one
    #    loaded: the IT87952E alone, every tachometer 0. Say so once as a
    #    warning, accuse no fan, and keep recording the temperatures.
    fresh; rm -r "$ite"; cores 60 60 59 58 60 57 56 57 55 56 57
    tick 40 > out
    grep -q '^<6>? W, cores 55-60 C, dimm 33 C, no fan or pump speed$' out || fail "no record without the sensor driver"
    grep -q '^<4>no it8689 sensor' out || fail "a missing sensor driver raised no warning"
    grep -q '^<3>' out && fail "an empty header on the other chip was reported stopped"
    tick 40 > out
    grep -q '^<6>40 W, .* no fan or pump speed$' out || fail "the record stopped after the warning"
    grep -q '^<4>' out && fail "the missing-driver warning repeats every minute"

    # 6. The energy counter wraps between samples: the power stays a power.
    fresh; cores 60 60 59 58 60 57 56 57 55 56 57; fans 3409 1415
    echo 262143000000 > "$rapl/energy_uj"; sample > out
    echo 5999671150 > "$rapl/energy_uj"; sample > out
    grep -q '^<6>100 W, ' out || fail "a wrapped energy counter gave the wrong power"

    # 7. A reading that fails costs that value and nothing else. The DIMM
    #    sensor is on a bus and its read can error; with it erroring on every
    #    sample, the 2026-12-15 signature must still be recorded and still
    #    raise its alarm.
    fresh; cores 100 99 100 100 98 98 99 97 97 99 97; fans 3409 1415
    rm "$dimm/temp1_input"; mkdir "$dimm/temp1_input"
    for _ in 1 2 3 4 5; do tick 50 || fail "a sensor whose read errors ended the script"; done > out
    grep -q '^<6>50 W, cores 97-100 C, dimm ? C, fan1 3409 rpm, fan5 1415 rpm$' out || fail "an unreadable DIMM is not recorded as unknown"
    grep -q '^<4>every core at 90 C or more for 5 min' out || fail "a sensor whose read errors silenced the cooling alarm"
    # The same for an empty reading, one that is not a number, one core that
    # errors (the one at 56 here) and the energy counter.
    fresh; cores 60 60 59 58 60 57 56 57 55 56 57; fans 3409 1415
    : > "$ite/fan1_input"
    echo N/A > "$dimm/temp1_input"
    rm "$core/temp7_input"; mkdir "$core/temp7_input"
    rm "$rapl/energy_uj"; mkdir "$rapl/energy_uj"
    sample > out || fail "an unusable reading ended the script"
    sample >> out || fail "an unusable reading ended the script"
    [ "$(grep -c '^<6>? W, cores 55-60 C, dimm ? C, fan1 unreadable, fan5 1415 rpm$' out)" = 2 ] || fail "unusable readings are not recorded as unknown"
    grep -q '^<[0-4]>' out && fail "an unusable reading raised an alarm"

    # 8. No core temperature at all, only the package: say so, and never treat
    #    the absence as a temperature.
    fresh; fans 3409 1415; echo 45000 > "$core/temp1_input"
    for _ in 1 2 3 4 5 6; do tick 20 || fail "the script exited with no core temperature"; done > out
    [ "$(grep -c '^<3>no core temperature is readable' out)" = 6 ] || fail "a missing core temperature is not reported"
    grep -q '^<[46]>' out && fail "a record or a cooling alarm was made up with no core temperature"

    touch "$out"
  ''
