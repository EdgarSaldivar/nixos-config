# Who owns the GPU right now.
#
# ⚠️ THE EXCLUSIVITY IS WITH A SESSION, NOT WITH WOLF.
#
# The obvious model — "Wolf and vLLM conflict" — is wrong, and measuring says
# so: with docker-wolf active and no session, nvidia-smi reports 24 MiB used.
# Wolf idle costs no VRAM. Making them conflict would mean inference could only
# run with game streaming switched off entirely, so a Moonlight client could
# never connect without a manual step on the host. That defeats the point of
# waking on demand.
#
# What actually cannot coexist is a RUNNING GAME and a loaded model: 24 GB holds
# one or the other, and consumer cards have no MIG to partition with.
#
# So Wolf stays up always. Starting <host>-gaming.target explicitly stops
# inference and claims the GPU; ordinary inference starts cannot stop the target.
# `amon-din` starts that target before launching Moonlight.
# Nothing drops it when the session ends. Ending the game in the Amon Dîn menu,
# or `systemctl stop <host>-gaming.target`, ends gaming mode, and
# <host>-inference-restore below brings the model back.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet.games;
  inherit (cfg) card name;
  uuid =
    (lib.findFirst (s: s.id == card) { uuid = ""; } (import ../../../lib/gpu-seats.nix).seats).uuid;
  # The model server this card has, whoever declares it, or null.
  inferenceUnit = (config.fleet.gpuSeats.seats.${card} or { }).inferenceUnit or null;
  # The training queue (modules/nixos/fleet/gpu-serve.nix), where the card has one.
  trains = config.systemd.services ? "gpu-train-${card}";
  trainUnit = "gpu-train-${card}.service";
in
{
  systemd.targets."${name}-gaming" = {
    description = "${cfg.title} is in gaming mode; the GPU belongs to Wolf";
    # NixOS activation must neither start nor stop this explicit choice.
    # Target handling has two independent switch actions, so both hints are
    # required. They do not restrict manual systemctl start/stop.
    unitConfig."X-OnlyManualStart" = true;
    unitConfig."X-StopOnReconfiguration" = false;
  };

  # This required, latched service is the gaming claim throughout the target's
  # lifetime. Its activating state closes the gap before the target is active:
  # an inference start that raced ahead is stopped here, while later starts are
  # skipped by the inference unit's ExecCondition. No Conflicts= edge points
  # back at the target, so activation and automatic restarts cannot end play.
  #
  # A stopped unit is not proof that the GPU is free: the container can
  # be gone while the CUDA context is still tearing down and VRAM is still
  # allocated. Starting a game into that state is how you get an out-of-memory
  # failure that looks like a game bug.
  #
  # This waits for the driver to actually report the memory back, and fails
  # rather than proceeding on a timeout — a gaming session that refuses to start
  # is recoverable, a half-released GPU is a confusing mess.
  systemd.services."${name}-gpu-handover" = {
    description = "Prove the GPU is actually free before gaming starts";
    requiredBy = [ "${name}-gaming.target" ];
    partOf = [ "${name}-gaming.target" ];
    before = [ "${name}-gaming.target" ];
    # On target stop, reverse ordering releases this claim before restore's
    # ExecStop asks systemd to start inference again.
    after = [ "${name}-inference-restore.service" ];
    # ⛔ A switch must never restart this unit. The target requires it, and
    # systemd passes a stop on to whatever requires the stopped unit: a changed
    # script here would end gaming mode and load a model in the middle of a game.
    # The new version is used from the next Play.
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # A training run gets 15 minutes to save, the inference stop can take
      # 120 s, and the GPU release probe gets another 120 s after that instead
      # of sharing the same deadline.
      TimeoutStartSec = "1140s";
    };
    script = ''
      set -eu
      # This card only: another one here may be busy with something else.
      smi() { ${config.hardware.nvidia.package.bin}/bin/nvidia-smi -i ${uuid} "$@"; }

    ''
    + lib.optionalString trains ''
      # A run that is training saves first, and stays first in its queue. Nothing
      # is stopped when no run has the card. Before inference, because the end
      # of the queue asks for the model back; the claim above refuses that.
      ${pkgs.systemd}/bin/systemctl stop ${trainUnit}

    ''
    + lib.optionalString (inferenceUnit != null) ''
      # A synchronous stop also cancels a concurrent activation start. This
      # must finish before the GPU probe and before gaming.target is reached.
      ${pkgs.systemd}/bin/systemctl stop ${inferenceUnit}

    ''
    + ''
      # An activation may restart this helper while a game is already running.
      # The target has already completed its handover in that case; probing
      # for <1 GiB now would count the game's own VRAM and fail the activation.
      if [ "$(${pkgs.systemd}/bin/systemctl show --property=ActiveState --value ${name}-gaming.target)" = active ]; then
        echo "gaming target already active; GPU claim retained"
        exit 0
      fi

      # Wait for every compute process to disappear. Checking processes rather
      # than free bytes because a graphics context can hold memory without being
      # a compute app, and it is the compute apps that vLLM leaves behind.
      # ⛔ WOLF ITSELF DOES NOT COUNT. After its first stream it keeps a CUDA
      # context (412 MiB) until it restarts, so counting it refused every later
      # Play (2026-12-30 and 2027-01-01). The card is being handed to Wolf anyway.
      for i in $(seq 1 60); do
        apps=$(smi --query-compute-apps=process_name,used_memory --format=csv,noheader,nounits)
        read -r procs wolf <<< "$(${pkgs.gawk}/bin/awk -F', ' '$1 == "/wolf/wolf" { w += $2; next } NF { n++ } END { print n + 0, w + 0 }' <<< "$apps")"
        used=$(smi --query-gpu=memory.used --format=csv,noheader,nounits)
        used=$((used - wolf))
        if [ "$procs" = "0" ] && [ "$used" -lt 1024 ]; then
          echo "GPU released: $used MiB in use besides Wolf's $wolf, no other compute processes"
          ${config.fleet.gpuServe.command} ${card} noted play || true
          exit 0
        fi
        echo "waiting for GPU: $procs compute process(es), $used MiB still allocated"
        sleep 2
      done

      echo "GPU still held after 120s; refusing to hand it to gaming" >&2
      smi --query-compute-apps=pid,process_name,used_memory --format=csv >&2
      exit 1
    '';
  };

  # ⛔ STOPPING INFERENCE FOR GAMING DOES NOT BRING IT BACK ON ITS OWN.
  #
  # This file used to claim inference "comes back on its own" when the session
  # ends. It does not, and exercising the handover end to end on 2026-09-13
  # proved it: after `systemctl stop nardol-gaming.target`, docker-ikllama sat
  # inactive indefinitely and had to be started by hand. Every Home Assistant
  # request after a gaming session would simply fail, silently, until a human
  # noticed.
  #
  # systemd has no "on stop, start that other thing", so this is the idiomatic
  # shape: a unit that is PartOf the target, whose ExecStop runs when the target
  # goes away.
  systemd.services."${name}-inference-restore" = {
    description = "Bring inference back when gaming mode ends";
    partOf = [ "${name}-gaming.target" ];
    wantedBy = [ "${name}-gaming.target" ];
    # ⛔ Before=, NOT After=, AND THE DIFFERENCE IS THE WHOLE MECHANISM.
    # Stop order is the reverse of start order. With After=, this unit stopped
    # BEFORE the target, so at ExecStop time the target still read "active" and
    # the is-active guard below bailed out every single time — the restore
    # silently never fired. Measured: inference stayed inactive for 200s after
    # leaving gaming. Before= makes this stop AFTER the target is already down,
    # so "is the target still active?" finally distinguishes "gaming ended"
    # from "somebody restarted this helper".
    before = [ "${name}-gaming.target" ];
    # Left alone by a switch, like the handover above. The new ExecStop still
    # applies when this game ends: systemd rereads the unit without a restart.
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.coreutils}/bin/true";
      ExecStop = pkgs.writeShellScript "${name}-inference-restore" ''
        # ⛔ DO NOT RESURRECT INFERENCE DURING SHUTDOWN. Halting the machine also
        # stops the gaming target, which fires this ExecStop; without this guard
        # a reboot would start loading a 16 GB model on the way down.
        # ⛔ ALLOWLIST, NOT DENYLIST. This previously excluded stopping|offline
        # and started inference for everything else — including the empty string
        # a failed or unresponsive `is-system-running` returns, which is
        # fail-open at exactly the moment the manager is least healthy. It also
        # resurrected the model under `systemctl isolate rescue.target`, where
        # the manager stays "running" but the isolation meant to stop it.
        state=$(${pkgs.systemd}/bin/systemctl is-system-running 2>/dev/null || true)
        case "$state" in
          running | degraded) ;;
          *) exit 0 ;;
        esac

        # ⛔ ExecStop RUNS WHENEVER THIS UNIT STOPS, NOT ONLY WHEN GAMING ENDED.
        # `systemctl restart nardol-inference-restore`, or an activation
        # restarting it because the unit changed, both fire this hook. Avoid
        # even queuing an inference start while gaming owns the GPU.
        if ${pkgs.systemd}/bin/systemctl is-active --quiet ${name}-gaming.target; then
          exit 0
        fi
        ${config.fleet.gpuServe.command} ${card} noted play-end || true
        # --no-block: this runs inside the target's own transaction, and waiting
        # on a unit that orders itself after that transaction deadlocks.
        # A run that the game interrupted carries on, and then the model's own
        # start is skipped; it comes back after the queue. Two calls: a failure
        # to start one must not cost the other.
        ${lib.optionalString trains "${pkgs.systemd}/bin/systemctl start --no-block ${trainUnit} || true"}
        ${lib.optionalString (
          inferenceUnit != null
        ) "exec ${pkgs.systemd}/bin/systemctl start --no-block ${inferenceUnit}"}
      '';
    };
  };
}
