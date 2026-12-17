# edoras's CPU cooler record (hosts/nixos/edoras/cooler-watch.nix).
#
# The watcher exists to tell a failing cooler from a working one under load,
# and both of its mistakes are quiet. If it warns on a healthy load it is
# noise that gets ignored; if it stays silent on the 2026-12-15 signature,
# every core near 100 C under a light load, the next failure leaves no more
# evidence than the last two did. So the cases below are those two, the fan
# that stops, and the wiring that puts the sensor driver on the box at all.
#
# The script is the RENDERED one, from the evaluated configuration, run one
# sample at a time against a directory of ordinary files standing in for /sys.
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

  wiring =
    assert lib.assertMsg (lib.any (p: lib.hasPrefix "it87-" p.name) edoras.boot.extraModulePackages)
      "edoras cooler-watch: the out-of-tree it87 driver is no longer installed; the kernel's own does not know this board's chips";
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
    ite=$sys/sys/class/hwmon/hwmon6
    ite2=$sys/sys/class/hwmon/hwmon7
    rapl="$sys/sys/class/powercap/intel-rapl:0"
    mkdir -p "$core" "$ite" "$ite2" "$sys/sys/class/hwmon/hwmon2" "$rapl"
    echo coretemp > "$core/name"
    echo it8689 > "$ite/name"
    echo it87952 > "$ite2/name"
    echo jc42 > "$sys/sys/class/hwmon/hwmon2/name"
    echo 33000 > "$sys/sys/class/hwmon/hwmon2/temp1_input"
    echo 262143328850 > "$rapl/max_energy_range_uj"

    # cores <package> <ten core temperatures>
    cores() { local i=1 t; for t in "$@"; do echo "$((t * 1000))" > "$core/temp''${i}_input"; i=$((i + 1)); done; }
    fans() { echo "$1" > "$ite/fan1_input"; echo "$2" > "$ite/fan5_input"; echo 0 > "$ite/fan2_input"; echo 0 > "$ite2/fan1_input"; }
    now=1000
    energy=0
    # tick <watts>: one minute passes at this package power, then one sample.
    tick() {
      now=$((now + 60)); energy=$((energy + $1 * 60 * 1000000))
      echo "$energy" > "$rapl/energy_uj"
      COOLER_WATCH_SYSFS=$sys COOLER_WATCH_ONCE=1 COOLER_WATCH_NOW=$now RUNTIME_DIRECTORY=$PWD/run bash ${script}
    }
    fresh() { rm -rf run; mkdir run; now=1000; energy=0; echo 0 > "$rapl/energy_uj"; }
    fail() { echo "FAIL: $1"; echo "--- output was:"; cat out; exit 1; }

    # 1. A healthy four-thread load, as measured: busy cores at 88, idle ones
    #    at 57. Ten minutes of it is not an alarm, and the line carries the
    #    power and both speeds.
    fresh; cores 88 88 87 86 88 57 56 57 55 56 57; fans 3409 1415
    for _ in 1 2 3 4 5 6 7 8 9 10; do tick 100; done > out
    grep -q '^<[0-4]>' out && fail "a healthy load raised an alarm"
    grep -q '^<6>100 W, cores 55-88 C, dimm 33 C, it8689 fan1 3409 rpm, it8689 fan5 1415 rpm$' out || fail "the record line is not what the runbook says it is"
    grep -q 'fan2\|it87952' out && fail "a header with nothing on it is in the record"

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

    # 4. The pump stops. A tachometer that was turning and reads 0 is an error
    #    on the very next sample, by name; the radiator fan is not accused.
    fresh; cores 60 60 59 58 60 57 56 57 55 56 57; fans 3409 1415
    tick 40 > out
    fans 0 1415; tick 40 > out
    grep -q '^<3>it8689 fan1 reads 0 rpm and was turning earlier' out || fail "a stopped pump raised no error"
    grep -q '^<3>.*fan5' out && fail "the fan that is still turning was reported stopped"
    grep -q 'it8689 fan1 0 rpm' out || fail "the stopped tachometer dropped out of the record"

    # 5. Between a switch and the next boot the kernel's own driver is the one
    #    loaded: one chip, every tachometer 0. Say so once as a warning, and
    #    keep recording the temperatures, which do not need it.
    fresh; rm "$ite/name"; cores 60 60 59 58 60 57 56 57 55 56 57
    tick 40 > out
    grep -q '^<6>.*cores 55-60 C.*no fan or pump speed readable$' out || fail "no record without the sensor driver"
    grep -q '^<4>no tachometer is readable' out || fail "a missing sensor driver raised no warning"
    tick 40 > out
    grep -q '^<6>.*no fan or pump speed readable$' out || fail "the record stopped after the warning"
    grep -q '^<4>' out && fail "the missing-driver warning repeats every minute"
    echo it8689 > "$ite/name"

    # 6. The energy counter wraps between samples: the power stays a power.
    fresh; cores 60 60 59 58 60 57 56 57 55 56 57; fans 3409 1415
    echo 262143000000 > "$rapl/energy_uj"; energy=262143000000; tick 0 > out
    now=$((now + 60)); echo 5999671150 > "$rapl/energy_uj"
    COOLER_WATCH_SYSFS=$sys COOLER_WATCH_ONCE=1 COOLER_WATCH_NOW=$now RUNTIME_DIRECTORY=$PWD/run bash ${script} > out
    grep -q '^<6>100 W,' out || fail "a wrapped energy counter gave the wrong power"

    touch "$out"
  ''
