# edoras's CPU power limit (hosts/nixos/edoras/cpu-power-cap.nix).
#
# The unit is one sysfs write, and the ways it can go wrong are all quiet: it
# limits the wrong domain, the firmware refuses the write, or the unit is not
# wired to run at boot. Each leaves a box that looks configured and runs at
# 100 C under load, which is how it ran until 2026-12-17.
#
# The script is the RENDERED one, from the evaluated configuration, run against
# a directory of ordinary files standing in for /sys/class/powercap.
{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:
let
  edoras = nixosConfigurations.edoras.config;
  unit = edoras.systemd.services.cpu-power-cap;
  script = pkgs.writeText "cpu-power-cap.rendered.sh" unit.script;

  # 125 W: the package's own long-term maximum, and what the measurements in
  # the module's header were taken at. Raising it means measuring again.
  expected = "125000000";

  wiring =
    assert lib.assertMsg (unit.serviceConfig.Type == "oneshot" && unit.serviceConfig.RemainAfterExit)
      "edoras cpu-power-cap: must be a oneshot that stays active, so a failed write shows as a failed unit";
    assert lib.assertMsg (lib.elem "multi-user.target" unit.wantedBy)
      "edoras cpu-power-cap: nothing starts it at boot";
    assert lib.assertMsg (lib.elem "intel_rapl_msr" edoras.boot.kernelModules)
      "edoras cpu-power-cap: the RAPL module is no longer loaded before the unit runs";
    "ok";
in
pkgs.runCommand "edoras-cpu-power-cap"
  {
    nativeBuildInputs = [
      pkgs.bash
      pkgs.shellcheck
    ];
    inherit wiring;
  }
  ''
    shellcheck --shell=bash ${script}

    domain() {
      mkdir -p "$1"
      echo "$2" > "$1/name"
      echo long_term > "$1/constraint_0_name"
      echo short_term > "$1/constraint_1_name"
      echo 4095000000 > "$1/constraint_0_power_limit_uw"
      echo 4095000000 > "$1/constraint_1_power_limit_uw"
    }
    limits() { cat "$1/constraint_0_power_limit_uw" "$1/constraint_1_power_limit_uw" | tr '\n' ' '; }

    # 1. The package domain: both limits are written.
    domain ok package-0
    RAPL_DOMAIN=$PWD/ok bash ${script}
    [ "$(limits ok)" = "${expected} ${expected} " ] || { echo "limits not written: $(limits ok)"; exit 1; }

    # 2. Some other domain at that path: refuse, and leave it alone.
    domain other psys
    if RAPL_DOMAIN=$PWD/other bash ${script}; then echo "limited a domain that is not the package"; exit 1; fi
    [ "$(limits other)" = "4095000000 4095000000 " ] || { echo "wrote to the wrong domain"; exit 1; }

    # 3. A limit the firmware will not let go of: fail, never report success.
    domain locked package-0
    chmod 444 locked/constraint_0_power_limit_uw
    if [ -w locked/constraint_0_power_limit_uw ]; then
      echo "cannot simulate a locked register here (running as root?)"; exit 1
    fi
    if RAPL_DOMAIN=$PWD/locked bash ${script}; then echo "a refused write passed for a limit"; exit 1; fi

    touch "$out"
  ''
