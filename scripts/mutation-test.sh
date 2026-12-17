#!/usr/bin/env bash
# Negative mutation tests for the extracted checks.
#
# A pure move can silently turn a contract into a tautology: the check keeps its
# name, `nix flake check` stays green, and it no longer guards anything. Name
# equality and a green suite cannot detect that. This can.
#
# For each case: deliberately violate the invariant, then assert the check THROWS.
# A case that still evaluates successfully means the contract is dead.
#
# Usage: mutation-test.sh <worktree>
set -uo pipefail
# ⛔ `pwd -P`, not `pwd`. Nix refuses a flake path that traverses a symlink
# ("error: path '/tmp' is a symlink"), and on macOS /tmp IS a symlink to /private/tmp
# -- so the obvious invocation, a scratch worktree under /tmp, failed every mutation
# with an eval error. Combined with the swallowed stderr below, that presented as
# "contracts dead: 9": a broken harness reporting that nine real checks were vacuous.
TREE="$(cd "$1" && pwd -P)"
pass=0; fail=0; harness_err=0

# $1 human name, $2 check file basename, $3 nix expr producing doctored `configs`
mutate() {
  local name="$1" check="$2" doctor="$3"
  local out
  out=$(nix eval --impure --expr "
    let
      f    = builtins.getFlake \"path:$TREE\";
      lib  = f.inputs.nixpkgs.lib;
      pkgs = f.inputs.nixpkgs.legacyPackages.\${builtins.currentSystem};
      configs = $doctor;
      chk = import $TREE/checks/$check.nix {
        inherit lib pkgs;
        nixosConfigurations = configs;
        darwinConfigurations = f.darwinConfigurations;
      };
    in (builtins.tryEval (builtins.seq chk.drvPath chk)).success
  " 2>/tmp/mutation-eval-err)
  # ⛔ Do NOT swallow stderr. A typo in the doctoring expression yields an EMPTY
  # $out, which the branch below reports as "check ACCEPTED it (result=)" -- a
  # broken harness presented as a dead contract, the most misleading possible
  # outcome for a tool whose whole job is telling you whether a check is real.
  if [ -z "$out" ]; then
    printf '  ⚠️  %-38s HARNESS ERROR (not a verdict):\n' "$name"
    sed 's/^/       /' /tmp/mutation-eval-err | head -4
    # ⛔ COUNT IT. Returning non-zero is not enough: `mutate` is called without
    # checking its return, the script is `set -uo pipefail` and not `-e`, and the
    # exit gate below is `[ "$fail" -eq 0 ]`. So a run in which EVERY mutation
    # errored printed nine warnings and exited 0 -- the vacuous pass this tool
    # exists to detect, in the tool itself. Caught by cross-review 2026-08-22, in
    # the same commit that fixed the previous version of this bug.
    harness_err=$((harness_err + 1))
    return 1
  fi
  if [ "$out" = "false" ]; then
    printf '  ✅ %-38s check REJECTED the mutation\n' "$name"; pass=$((pass+1))
  else
    printf '  ❌ %-38s check ACCEPTED it (result=%s) — CONTRACT IS DEAD\n' "$name" "${out:-eval-error}"; fail=$((fail+1))
  fi
}

echo "Negative mutation tests against $TREE"
echo

mutate "minas disko gains a second disk" minas-tirith-disko-targets \
 'f.nixosConfigurations // { minas-tirith = f.nixosConfigurations.minas-tirith.extendModules {
    modules = [ ({ lib, ... }: { disko.devices.disk.root.device = lib.mkForce "/dev/sdz"; }) ];
  }; }'

mutate "osgiliath disko target changes" osgiliath-disko-targets \
 'f.nixosConfigurations // { osgiliath = f.nixosConfigurations.osgiliath.extendModules {
    modules = [ ({ lib, ... }: { disko.devices.disk = lib.mkForce {}; }) ];
  }; }'

mutate "pelargir disko target changes" pelargir-disko-targets \
 'f.nixosConfigurations // { pelargir = f.nixosConfigurations.pelargir.extendModules {
    modules = [ ({ lib, ... }: { disko.devices.disk = lib.mkForce {}; }) ];
  }; }'

mutate "edoras disko target changes" edoras-disko-targets \
 'f.nixosConfigurations // { edoras = f.nixosConfigurations.edoras.extendModules {
    modules = [ ({ lib, ... }: { disko.devices.disk = lib.mkForce {}; }) ];
  }; }'

mutate "erelas disko target changes" erelas-disko-targets \
 'f.nixosConfigurations // { erelas = f.nixosConfigurations.erelas.extendModules {
    modules = [ ({ lib, ... }: { disko.devices.disk = lib.mkForce {}; }) ];
  }; }'

mutate "a hostname stops matching its output" hostnames \
 'f.nixosConfigurations // { pelargir = f.nixosConfigurations.pelargir.extendModules {
    modules = [ ({ lib, ... }: { networking.hostName = lib.mkForce "not-pelargir"; }) ];
  }; }'

mutate "a disk collector loses its endpoint" fleet-disk-health \
 'f.nixosConfigurations // { nardol = f.nixosConfigurations.nardol.extendModules {
    modules = [ ({ lib, ... }: { services.scrutiny.collector.settings.api.endpoint = lib.mkForce "http://evil:9080"; }) ];
  }; }'

mutate "nardol loses its Tang unlock" nardol-unlock-contract \
 'f.nixosConfigurations // { nardol = f.nixosConfigurations.nardol.extendModules {
    modules = [ ({ lib, ... }: { boot.initrd.clevisLuksAskpass.useTang = lib.mkForce false; }) ];
  }; }'

mutate "pelargir Tang opens to the world" pelargir-tang-contract \
 'f.nixosConfigurations // { pelargir = f.nixosConfigurations.pelargir.extendModules {
    modules = [ ({ lib, ... }: { services.tang.listenStream = lib.mkForce [ "0.0.0.0:1234" ]; }) ];
  }; }'

# ⛔ Mutate a secret the applier ACTUALLY READS, or this proves nothing.
#
# This used to strip restartUnits from `k3s_agent_token`, which the applier script
# never references -- the contract derives its scope from the paths the script
# interpolates, so a secret outside that scope is correctly ignored and the check
# passed. That read as "CONTRACT IS DEAD" when the contract was fine and the TEST was
# aimed at the wrong secret. Found 2026-08-21, once the harness stopped swallowing
# its own errors and could run at all.
mutate "a rotated secret stops restarting the applier" secret-applier-contract \
 'f.nixosConfigurations // { pelargir = f.nixosConfigurations.pelargir.extendModules {
    modules = [ ({ lib, ... }: { sops.secrets.pin_collector_database_url.restartUnits = lib.mkForce []; }) ];
  }; }'

# The VBAN firewall rule matches `-i eth0`, and that name is only stable because the
# WakeOnLan .link declares it. Prove the contract notices if the declaration goes.
mutate "nardol's interface name stops being declared" nardol-gaming-contract \
 'f.nixosConfigurations // { nardol = f.nixosConfigurations.nardol.extendModules {
    modules = [ ({ lib, ... }: { systemd.network.links."10-nardol-rtl8125-wake".linkConfig.Name = lib.mkForce "enp9s0"; }) ];
  }; }'

mutate "nardol Wolf becomes privileged" nardol-gaming-contract \
 'f.nixosConfigurations // { nardol = f.nixosConfigurations.nardol.extendModules {
    modules = [ ({ lib, ... }: { virtualisation.oci-containers.containers.wolf.privileged = lib.mkForce true; }) ];
  }; }'

# nardol must never suspend itself. One case per way back: the removed idle loop
# restored from history, and logind's own idle action.
mutate "nardol's idle-suspend timer comes back" nardol-gaming-contract \
 'f.nixosConfigurations // { nardol = f.nixosConfigurations.nardol.extendModules {
    modules = [ ({ lib, ... }: { systemd.timers.nardol-idle-suspend = { wantedBy = [ "timers.target" ]; timerConfig.OnUnitActiveSec = "60s"; }; }) ];
  }; }'

mutate "logind suspends nardol when idle" nardol-gaming-contract \
 'f.nixosConfigurations // { nardol = f.nixosConfigurations.nardol.extendModules {
    modules = [ ({ lib, ... }: { services.logind.settings.Login.IdleAction = "suspend"; }) ];
  }; }'

# The failure this guards is silent in a way the others are not: a password hash
# that sops decrypts too late leaves /etc/shadow as `!` while the deploy exits 0
# and sops reports the secret installed. Mutate the PATH, because the path is
# what the users activation script actually opens.
mutate "a password hash decrypts too late" user-password-file-ordering \
 'f.nixosConfigurations // { pelargir = f.nixosConfigurations.pelargir.extendModules {
    modules = [ ({ lib, ... }: { users.users.edgar.hashedPasswordFile = lib.mkForce "/run/secrets/edgar_password_hash"; }) ];
  }; }'

# The worker must never share a stop-propagating link with the gaming target:
# Conflicts= is symmetric, so a timer or crash-restart of the worker would end a
# live game. The mutation adds the tempting one-liner.
mutate "the worker Conflicts= the gaming target" nardol-dungeon-scriber-worker-contract \
 'f.nixosConfigurations // { nardol = f.nixosConfigurations.nardol.extendModules {
    modules = [ ({ lib, ... }: { systemd.services.docker-dungeon-scriber-worker.conflicts = [ "nardol-gaming.target" ]; }) ];
  }; }'

mutate "the worker is on by default" nardol-dungeon-scriber-worker-contract \
 'f.nixosConfigurations // { nardol = f.nixosConfigurations.nardol.extendModules {
    modules = [ ({ lib, ... }: { nardol.dungeonScriberWorker.enable = lib.mkForce true; }) ];
  }; }'

mutate "the worker stops yielding to inference" nardol-dungeon-scriber-worker-contract \
 'f.nixosConfigurations // { nardol = f.nixosConfigurations.nardol.extendModules {
    modules = [ ({ lib, ... }: { nardol.dungeonScriberWorker.yieldUnits = lib.mkForce [ ]; }) ];
  }; }'

mutate "a later journald line outlives the cap" log-retention \
 'f.nixosConfigurations // { minas-tirith = f.nixosConfigurations.minas-tirith.extendModules {
    modules = [ ({ lib, ... }: { services.journald.extraConfig = lib.mkAfter "MaxRetentionSec=1year"; }) ];
  }; }'

mutate "idle journals are never archived" log-retention \
 'f.nixosConfigurations // { minas-tirith = f.nixosConfigurations.minas-tirith.extendModules {
    modules = [ ({ lib, ... }: { systemd.timers.journal-rotate.wantedBy = lib.mkForce [ ]; }) ];
  }; }'

mutate "the journal rotation is disabled" log-retention \
 'f.nixosConfigurations // { pelargir = f.nixosConfigurations.pelargir.extendModules {
    modules = [ ({ lib, ... }: { systemd.services.journal-rotate.enable = lib.mkForce false; }) ];
  }; }'

mutate "the pod log timer is disabled" log-retention \
 'f.nixosConfigurations // { minas-tirith = f.nixosConfigurations.minas-tirith.extendModules {
    modules = [ ({ lib, ... }: { systemd.timers.pod-log-retention.enable = lib.mkForce false; }) ];
  }; }'

mutate "pod logs are pruned at the promise, not under it" log-retention \
 'f.nixosConfigurations // { pelargir = f.nixosConfigurations.pelargir.extendModules {
    modules = [ ({ lib, ... }: { systemd.services.pod-log-retention.environment.POD_LOG_MAX_AGE_SECONDS = lib.mkForce "2592000"; }) ];
  }; }'

mutate "edoras CPU limit is not started at boot" edoras-cpu-power-cap \
 'f.nixosConfigurations // { edoras = f.nixosConfigurations.edoras.extendModules {
    modules = [ ({ lib, ... }: { systemd.services.cpu-power-cap.wantedBy = lib.mkForce [ ]; }) ];
  }; }'

mutate "edoras reads its fans with the kernel's own it87" edoras-cooler-watch \
 'f.nixosConfigurations // { edoras = f.nixosConfigurations.edoras.extendModules {
    modules = [ ({ lib, ... }: { boot.extraModulePackages = lib.mkForce [ ]; }) ];
  }; }'

echo
echo "mutations rejected: $pass    contracts dead: $fail    harness errors: $harness_err"
if [ "$harness_err" -ne 0 ]; then
  printf '\n⛔ %s mutation(s) could not be evaluated. This run proves NOTHING about\n' "$harness_err"
  printf '   those contracts — it is a broken harness, not a clean bill of health.\n'
fi
[ "$fail" -eq 0 ] && [ "$harness_err" -eq 0 ]
