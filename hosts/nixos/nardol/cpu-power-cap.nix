# nardol: a package power and die temperature limit for the Ryzen 9 5950X (2026-12-24).
# On AMD the powercap energy counter is read-only, so a small loop reads watts and die temperature and moves
# scaling_max_freq in 100 MHz steps. Light loads keep the ceiling. Runtime sysfs only; stopping it lifts the limit.
#
# WHY A TEMPERATURE TOO: four or five hot threads on one die reach Tctl 82 C at only 88 W, and at 80 C the
# nct6798 jumps to full fan speed (pwm2_auto_point5, its critical point) whatever the curve says.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.nardol.cpuPowerCap;
in
{
  options.nardol.cpuPowerCap = {
    enable = lib.mkEnableOption "a CPU package power limit held through scaling_max_freq";

    watts = lib.mkOption {
      type = lib.types.ints.between 65 200;
      default = 110;
      description = ''
        Package watts to hold. Measured with 22 busy threads: no limit 129 W, 4.4 GHz,
        Tctl 79-80 C, fan at full speed; 110 W gave 3.9 GHz, 71 C and about 1400 rpm.
      '';
    };

    hotC = lib.mkOption {
      type = lib.types.ints.between 65 78;
      default = 75;
      description = "The hotter die is kept under this. Must stay below the fan chip's 80 C critical point.";
    };

    ceilingKHz = lib.mkOption {
      type = lib.types.int;
      default = 4400000;
      description = "Highest cap, used whenever there is headroom. Stock is 5086181.";
    };

    floorKHz = lib.mkOption {
      type = lib.types.int;
      default = 3000000;
      description = "The cap never goes below this.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.nardol-cpu-power-cap = {
      description = "Hold the CPU package at or under ${toString cfg.watts} W";
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.coreutils ];
      serviceConfig = {
        Type = "simple";
        Restart = "on-failure";
        RestartSec = 10;
      };
      script = ''
        TARGET=${toString cfg.watts}; CEIL=${toString cfg.ceilingKHz}; FLOOR=${toString cfg.floorKHz}
        HOT=${toString (cfg.hotC * 1000)}; WARM=$((HOT - 4000)); COOL=$((HOT - 12000))
        STEP=100000; BAND=8
        EN=/sys/class/powercap/intel-rapl:0/energy_uj
        read -r RANGE < /sys/class/powercap/intel-rapl:0/max_energy_range_uj
        POL=(/sys/devices/system/cpu/cpufreq/policy*/scaling_max_freq)
        # by name, never by index; temp1 is Tctl, temp3 and up are the dies
        CCD=()
        for h in /sys/class/hwmon/hwmon*; do
          if [ "$(cat "$h/name")" = k10temp ]; then CCD=("$h"/temp[1-9]_input); fi
        done
        if [ "''${#CCD[@]}" -gt 1 ]; then CCD=("''${CCD[@]:1}"); fi
        if [ "''${#CCD[@]}" -eq 0 ]; then echo "no k10temp sensor" >&2; exit 1; fi
        setcap() { local f; for f in "''${POL[@]}"; do echo "$1" > "$f"; done; }
        trap 'setcap $CEIL' EXIT
        trap 'exit 0' TERM INT
        cap=$CEIL; low=0; sec=0; skip=0
        read -r e0 < $EN
        t0=''${EPOCHREALTIME/./}
        setcap $cap
        echo "holding $TARGET W and $((HOT / 1000)) C, $FLOOR-$CEIL kHz"
        while :; do
          sleep 1 & wait $!
          sec=$((sec + 1)); new=$cap; d=0
          for f in "''${CCD[@]}"; do
            read -r x < "$f"
            if [ "$x" -gt "$d" ]; then d=$x; fi
          done
          if [ $skip -gt 0 ]; then skip=$((skip - 1)); fi
          if [ "$d" -ge $HOT ] && [ $skip -eq 0 ]; then
            n=$(( (d - HOT) / 4000 + 1 )); if [ $n -gt 3 ]; then n=3; fi
            new=$((cap - n * STEP)); low=0; skip=2
          fi
          if [ $((sec % 3)) -eq 0 ]; then
            read -r e1 < $EN
            t1=''${EPOCHREALTIME/./}
            de=$((e1 - e0)); if [ $de -lt 0 ]; then de=$((de + RANGE)); fi
            dt=$((t1 - t0)); if [ $dt -le 0 ]; then dt=1; fi
            w=$((de / dt)); e0=$e1; t0=$t1
            if [ $w -gt $TARGET ]; then
              n=$(( (w - TARGET + 9) / 10 )); if [ $n -gt 4 ]; then n=4; fi
              if [ $new -eq $cap ]; then new=$((cap - n * STEP)); fi
              low=0
            elif [ $w -lt $((TARGET - BAND)) ] && [ "$d" -lt $WARM ]; then
              low=$((low + 1))
              if [ $low -ge 2 ]; then
                if [ $w -lt $((TARGET - 30)) ] && [ "$d" -lt $COOL ]; then new=$((cap + 3 * STEP)); else new=$((cap + STEP)); fi
              fi
            else
              low=0
            fi
          fi
          if [ $new -lt $FLOOR ]; then new=$FLOOR; fi
          if [ $new -gt $CEIL ]; then new=$CEIL; fi
          read -r now < "''${POL[0]}"
          if [ $new -ne "$now" ]; then setcap $new; fi
          cap=$new
        done
      '';
    };
  };
}
