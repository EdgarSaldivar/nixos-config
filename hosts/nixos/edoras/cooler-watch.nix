# edoras — the CPU cooler's fan and pump speeds, and a record of whether it is
# shedding heat.
#
# The cooler is the liquid one the machine was built with. Twice it has stopped
# moving heat for hours and then recovered: from the evening of 2026-12-11 into
# the 12th, and again on the 15th. The Beszel hub's two-hour records for those
# periods show all ten cores averaging 97-100 C at a load of one to three
# threads, where the same jobs on the 13th ran at 50-58 C and the DIMMs beside
# the socket were only about 5 C cooler. A core that is doing nothing sits
# near the cooler's own temperature, so every core at the ceiling under a
# light load means the heat is not leaving. Nothing recorded the fan or pump
# speeds, so the cause is not known. ./cpu-power-cap.nix bounds the heat the
# CPU makes; it does nothing for this.
#
# Two things here, so the next time leaves evidence:
#
# 1. The speeds. The board's sensor chips are an ITE IT8689E and IT87952E. The
#    kernel's own it87 driver binds only the IT87952E, whose three tachometers
#    read 0; the two that turn are on the IT8689E, which only the out-of-tree
#    driver knows (both tried by hand on 2026-12-17). With the out-of-tree one,
#    idle and then four threads (97 W, package 75-82 C):
#
#      it8689 fan1   1962 -> 3460 rpm
#      it8689 fan5    872 -> 1440 rpm
#      every other tachometer on both chips reads 0
#
#    Both follow the CPU temperature, so the firmware runs both on a fan
#    curve. Which is the pump has not been confirmed by looking at the cables:
#    3460 rpm is a pump's speed more than a radiator fan's, so fan1 is taken to
#    be the pump, and if so it idles at about 57 % of its loaded speed.
#
#    ⛔ The driver arrives at the next BOOT, not at the switch. modprobe reads
#    /run/booted-system, so until a reboot `it87` is still the kernel's own
#    and the record says so once, as a warning.
#
#    ⛔ The two drivers have the same name. nixpkgs installs the out-of-tree
#    one beside the kernel's own, in kernel/drivers/hwmon, where nothing says
#    which of the two depmod indexes. Here it is installed into updates/
#    instead, which depmod gives priority by default (depmod.d(5)).
#
#    ⛔ `ignore_resource_conflict=1` is required and is a real trade. The
#    firmware's ACPI code declares the chip's I/O ports as its own, so without
#    the option the driver finds the chip and refuses to bind (measured: "Device
#    or resource busy"). With it, the driver and the firmware's ACPI methods
#    can both talk to the chip, with nothing arbitrating. On this host nothing
#    calls those methods: gigabyte_wmi, the one kernel driver that would, loads
#    and binds nothing ("No temperature sensors usable"). And this driver only
#    reads here: nothing in this file writes a pwm channel, and nothing should
#    without the cooler's wiring confirmed.
#
# 2. The record. cpu-cooler-watch logs one line a minute: package power, the
#    coolest and hottest core, a DIMM's temperature (the case air beside the
#    socket), and the two tachometers above. They are named here, not
#    discovered: a pump that is already stopped when the service starts reads
#    the same as a header with nothing on it. It warns on the two things that
#    mean a failure rather than a load:
#
#    - the COOLEST core at 90 C or more for five minutes. The hottest core
#      says how hard one core is working; the coolest says how hot the cooler
#      is. A healthy four-thread load on 2026-12-17 held 88-89 C on its busy
#      cores for half an hour with the idle ones at 57 C.
#    - either tachometer not turning.
#
# Monitoring only. It changes no fan, limit or workload, and it tells nobody:
# the lines are in this host's journal until something delivers them.
#
# Watch: journalctl -u cpu-cooler-watch            (-p warning for the alarms)
#
# COOLER_WATCH_SYSFS, COOLER_WATCH_NOW and COOLER_WATCH_ONCE exist for
# checks/edoras-cooler-watch.nix, which runs this script one sample at a time
# against a directory of ordinary files. All state between samples is in the
# runtime directory for the same reason.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  hotC = 90;
  hotSamples = 5;
  intervalSeconds = 60;
  # On the IT8689E. See the measurement above.
  tachometers = [
    "fan1"
    "fan5"
  ];

  inherit (config.boot) kernelPackages;
  it87 = kernelPackages.it87.overrideAttrs (old: {
    makeFlags = builtins.filter (flag: !(lib.hasPrefix "MODDESTDIR=" flag)) old.makeFlags ++ [
      "MODDESTDIR=$(out)/lib/modules/${kernelPackages.kernel.modDirVersion}/updates"
    ];
  });
in
{
  boot.extraModulePackages = [ it87 ];
  boot.kernelModules = [ "it87" ];
  boot.extraModprobeConfig = ''
    options it87 ignore_resource_conflict=1
  '';

  systemd.services.cpu-cooler-watch = {
    description = "Log CPU cooling: package power, core temperatures, fan and pump speeds";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-modules-load.service" ];
    # For `sleep` between samples; everything else is a shell builtin.
    path = [ pkgs.coreutils ];
    serviceConfig = {
      Restart = "always";
      RestartSec = 30;
      SyslogLevelPrefix = true;
      RuntimeDirectory = "cpu-cooler-watch";
      # Root, because the package energy counter is readable by root only, and
      # nothing else: it reads sysfs and writes its own runtime directory.
      CapabilityBoundingSet = "";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateNetwork = true;
      PrivateDevices = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
    };
    script = ''
      set -eu
      root="''${COOLER_WATCH_SYSFS:-}"
      state="''${RUNTIME_DIRECTORY:?}"
      hot_c=${toString hotC}
      hot_samples=${toString hotSamples}
      interval=${toString intervalSeconds}
      val=""

      # num FILE: the integer in a sysfs file, left in $val. Fails when the
      # file is missing, the read errors (a sensor on a bus does that) or it
      # holds anything else. Every reading goes through here, because under
      # `set -e` a bare failed read would end the sample with nothing
      # recorded: one bad reading must cost one value.
      num() {
        local raw digits
        val=""
        [ -r "$1" ] || return 1
        read -r raw 2> /dev/null < "$1" || return 1
        digits="''${raw#-}"
        case "$digits" in
          "" | *[!0-9]*) return 1 ;;
        esac
        val="$raw"
      }

      # The first hwmon directory with this driver name. hwmon numbers move
      # between boots; names do not.
      hwmon_named() {
        local h name
        for h in "$root"/sys/class/hwmon/hwmon*; do
          read -r name 2> /dev/null < "$h/name" || continue
          if [ "$name" = "$1" ]; then
            echo "$h"
            return 0
          fi
        done
        return 1
      }

      sample() {
        local core dimm ite f id c lo hi dimm_c now rapl e pt dt de w fans hot no_driver
        local -a stopped=()

        if ! core="$(hwmon_named coretemp)"; then
          echo "<3>no coretemp sensor; nothing to record"
          return 0
        fi
        # temp1 is the package, which restates the hottest core; the cores
        # are the rest.
        lo=""
        hi=""
        for f in "$core"/temp*_input; do
          if [ "$f" = "$core/temp1_input" ]; then continue; fi
          num "$f" || continue
          c=$((val / 1000))
          if [ -z "$lo" ] || [ "$c" -lt "$lo" ]; then lo=$c; fi
          if [ -z "$hi" ] || [ "$c" -gt "$hi" ]; then hi=$c; fi
        done
        if [ -z "$lo" ]; then
          echo "<3>no core temperature is readable; nothing to record"
          return 0
        fi

        dimm_c="?"
        if dimm="$(hwmon_named jc42)" && num "$dimm/temp1_input"; then
          dimm_c=$((val / 1000))
        fi

        # Package power, from the energy counter since the previous sample.
        w="?"
        rapl="$root/sys/class/powercap/intel-rapl:0"
        if [ -n "''${COOLER_WATCH_NOW:-}" ]; then
          now="$COOLER_WATCH_NOW"
        else
          printf -v now '%(%s)T' -1
        fi
        if num "$rapl/energy_uj"; then
          e="$val"
          if num "$state/energy-at" && pt="$val" && num "$state/energy-uj"; then
            dt=$((now - pt))
            de=$((e - val))
            # The counter wrapped.
            if [ "$de" -lt 0 ] && num "$rapl/max_energy_range_uj"; then
              de=$((de + val))
            fi
            if [ "$dt" -gt 0 ] && [ "$de" -ge 0 ]; then w=$((de / dt / 1000000)); fi
          fi
          echo "$now" > "$state/energy-at"
          echo "$e" > "$state/energy-uj"
        fi

        fans=""
        no_driver=0
        if ite="$(hwmon_named it8689)"; then
          for id in ${lib.concatStringsSep " " tachometers}; do
            if num "$ite/''${id}_input"; then
              fans="$fans, $id $val rpm"
              # The driver gives 0 for a stopped fan and -1 for a count it
              # cannot use.
              if [ "$val" -le 0 ]; then stopped+=("$id"); fi
            else
              fans="$fans, $id unreadable"
            fi
          done
        else
          fans=", no fan or pump speed"
          no_driver=1
        fi

        echo "<6>$w W, cores $lo-$hi C, dimm $dimm_c C$fans"

        for id in ''${stopped[@]+"''${stopped[@]}"}; do
          echo "<3>$id is not turning: a fan or the pump has stopped"
        done

        # Said once a start: it is the state between a switch and the next
        # boot, and otherwise a driver that did not bind.
        if [ "$no_driver" -eq 1 ] && [ ! -e "$state/said-no-driver" ]; then
          : > "$state/said-no-driver"
          echo "<4>no it8689 sensor: the it87 driver that knows the IT8689E is not the one loaded"
        fi

        hot=0
        if num "$state/hot"; then hot="$val"; fi
        if [ "$lo" -ge "$hot_c" ]; then hot=$((hot + 1)); else hot=0; fi
        echo "$hot" > "$state/hot"
        if [ "$hot" -ge "$hot_samples" ]; then
          echo "<4>every core at $hot_c C or more for $((hot * interval / 60)) min (coolest $lo C) at $w W: the cooler is not shedding heat"
        fi
      }

      if [ -n "''${COOLER_WATCH_ONCE:-}" ]; then
        sample
        exit 0
      fi
      while :; do
        sample
        sleep "$interval"
      done
    '';
  };
}
