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
# So Wolf stays up always. Starting nardol-gaming.target explicitly stops
# inference and claims the GPU; ordinary inference starts cannot stop the target.
# `amon-din` starts that target before launching Moonlight.
# Nothing drops it when the session ends: the idle loop that did went with
# automatic sleep (see ./default.nix). `nardol-model serve` (amon-din's "Serve
# inference") or `systemctl stop nardol-gaming.target` ends gaming mode, and
# nardol-inference-restore below brings the model back.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.nardol.inference;
  # One unit for every profile and engine; see `containerName` in ./inference.nix.
  inferenceUnit = "docker-${cfg.containerName}.service";
  # The training queue (modules/nixos/fleet/gpu-serve.nix).
  trainUnit = "gpu-train-nardol-4090.service";
in
lib.mkIf cfg.enable {
  systemd.targets.nardol-gaming = {
    description = "Nardol is in gaming mode; the GPU belongs to Wolf";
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
  systemd.services.nardol-gpu-handover = {
    description = "Prove the GPU is actually free before gaming starts";
    requiredBy = [ "nardol-gaming.target" ];
    partOf = [ "nardol-gaming.target" ];
    before = [ "nardol-gaming.target" ];
    # On target stop, reverse ordering releases this claim before restore's
    # ExecStop asks systemd to start inference again.
    after = [ "nardol-inference-restore.service" ];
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
      smi=${config.hardware.nvidia.package.bin}/bin/nvidia-smi

      # A run that is training saves first, and stays first in its queue. Nothing
      # is stopped when no run has the card. Before inference, because the end
      # of the queue asks for the model back; the claim above refuses that.
      ${pkgs.systemd}/bin/systemctl stop ${trainUnit}

      # A synchronous stop also cancels a concurrent activation start. This
      # must finish before the GPU probe and before gaming.target is reached.
      ${pkgs.systemd}/bin/systemctl stop ${inferenceUnit}

      # An activation may restart this helper while a game is already running.
      # The target has already completed its handover in that case; probing
      # for <1 GiB now would count the game's own VRAM and fail the activation.
      if [ "$(${pkgs.systemd}/bin/systemctl show --property=ActiveState --value nardol-gaming.target)" = active ]; then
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
        apps=$($smi --query-compute-apps=process_name,used_memory --format=csv,noheader,nounits)
        read -r procs wolf <<< "$(${pkgs.gawk}/bin/awk -F', ' '$1 == "/wolf/wolf" { w += $2; next } NF { n++ } END { print n + 0, w + 0 }' <<< "$apps")"
        used=$($smi --query-gpu=memory.used --format=csv,noheader,nounits)
        used=$((used - wolf))
        if [ "$procs" = "0" ] && [ "$used" -lt 1024 ]; then
          echo "GPU released: $used MiB in use besides Wolf's $wolf, no other compute processes"
          ${config.fleet.gpuServe.command} nardol-4090 noted play || true
          exit 0
        fi
        echo "waiting for GPU: $procs compute process(es), $used MiB still allocated"
        sleep 2
      done

      echo "GPU still held after 120s; refusing to hand it to gaming" >&2
      $smi --query-compute-apps=pid,process_name,used_memory --format=csv >&2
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
  systemd.services.nardol-inference-restore = {
    description = "Bring inference back when gaming mode ends";
    partOf = [ "nardol-gaming.target" ];
    wantedBy = [ "nardol-gaming.target" ];
    # ⛔ Before=, NOT After=, AND THE DIFFERENCE IS THE WHOLE MECHANISM.
    # Stop order is the reverse of start order. With After=, this unit stopped
    # BEFORE the target, so at ExecStop time the target still read "active" and
    # the is-active guard below bailed out every single time — the restore
    # silently never fired. Measured: inference stayed inactive for 200s after
    # leaving gaming. Before= makes this stop AFTER the target is already down,
    # so "is the target still active?" finally distinguishes "gaming ended"
    # from "somebody restarted this helper".
    before = [ "nardol-gaming.target" ];
    # Left alone by a switch, like the handover above. The new ExecStop still
    # applies when this game ends: systemd rereads the unit without a restart.
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.coreutils}/bin/true";
      ExecStop = pkgs.writeShellScript "nardol-inference-restore" ''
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
        if ${pkgs.systemd}/bin/systemctl is-active --quiet nardol-gaming.target; then
          exit 0
        fi
        ${config.fleet.gpuServe.command} nardol-4090 noted play-end || true
        # --no-block: this runs inside the target's own transaction, and waiting
        # on a unit that orders itself after that transaction deadlocks.
        # A run that the game interrupted carries on, and then the model's own
        # start is skipped; it comes back after the queue. Two calls: a failure
        # to start one must not cost the other.
        ${pkgs.systemd}/bin/systemctl start --no-block ${trainUnit} || true
        exec ${pkgs.systemd}/bin/systemctl start --no-block ${inferenceUnit}
      '';
    };
  };

  # ⛔ A SERVING MODEL MUST BLOCK SUSPEND, or a suspend lands mid-request.
  #
  # nardol no longer suspends itself (see ./default.nix); this was written for
  # the idle loop that did. It stays because a manual suspend is still possible,
  # from `systemctl suspend` or amon-din's sleep command, and logind refuses one
  # while this block inhibitor is held (./inference-lease.nix explains why that
  # binds root too).
  #
  # ⛔ BUT HOLD IT ONLY WHILE A REQUEST IS IN FLIGHT. The container has
  # autoStart, so an inhibitor held for the whole uptime would refuse every
  # deliberate sleep. The server publishes /slots, where a slot with state != 0
  # is processing — no request-lifecycle hook required, which is what made this
  # impractical under vLLM.
  #
  # An idle-but-loaded model therefore does NOT block a sleep, and that is safe
  # here specifically because suspend is S3 with the NVIDIA VRAM preservation
  # this host already verifies: the weights survive the sleep and are still
  # resident on resume. On a host without that, this would trade a wasted idle
  # for a 40-second reload on every wake.
  # ⛔ THE INHIBITOR MUST FOLLOW THE ENGINE, and for a while it did not.
  #
  # This was written bound to docker-vllm.service, before llama-cpp and
  # ik-llama existed as options. Switching engine left it inactive — verified
  # 2026-09-13, `systemctl is-active nardol-inference-inhibit` returning
  # inactive while ik-llama served happily — which means the idle loop saw no
  # inhibitor and was free to suspend the host in the middle of a request.
  # There is one inference unit for every engine now, so the binding cannot
  # drift; the busy probe below is what has to follow the engine instead.
  systemd.services.nardol-inference-inhibit = {
    description = "Hold a sleep inhibitor while inference has a request in flight";
    bindsTo = [ inferenceUnit ];
    after = [ inferenceUnit ];
    wantedBy = [ inferenceUnit ];
    serviceConfig = {
      Type = "simple";
      Restart = "always";
      RestartSec = "5s";
      ExecStart = pkgs.writeShellScript "nardol-inference-inhibit" ''
        set -u
        # ⛔ THE BUSY PROBE IS ENGINE-SPECIFIC AND GETTING IT WRONG NEVER ERRORS.
        # /slots is a llama.cpp-family endpoint. Under vLLM it 404s, curl -f
        # fails, and the fail-closed rule below then treats every poll as BUSY —
        # so the inhibitor is held forever and the host never sleeps again,
        # while every unit looks healthy. That is precisely the failure the
        # idle-suspend container-name bug caused.
        #
        # The engine is a per-profile RUNTIME choice, so this cannot be decided
        # at build time: each poll asks /slots first and, only if that fails,
        # vLLM's /metrics — accepted only when it really is vLLM's Prometheus
        # text. Neither answering is still "unknown", which still means busy.
        base="http://127.0.0.1:${toString cfg.port}"

        # Keep the inhibitor for this long after the last observed activity.
        # Polling alone is racy: a request can arrive in the gap between two
        # polls. The idle loop needs 15 consecutive idle minutes before it
        # suspends anything, so a couple of minutes of hysteresis here costs no
        # real sleep and closes the window.
        grace=120

        # ⛔ THE HELD INHIBITOR IS TRACKED IN A VARIABLE, NEVER A PIDFILE.
        # A pidfile in /run outlives the process: systemd tears down the cgroup
        # on stop, so the child dies and the file remains, and with
        # Restart=always the next start would kill whatever pid had been
        # recycled onto that number — as root. The script is long-lived, so a
        # variable is both simpler and correct, and systemd reaps the child with
        # the rest of the cgroup.
        inhibitor=""

        release() {
          if [ -n "$inhibitor" ]; then
            kill "$inhibitor" 2>/dev/null || true
            inhibitor=""
          fi
        }
        trap 'release; exit 0' TERM INT

        last_busy=$(${pkgs.coreutils}/bin/date +%s)
        while :; do
          now=$(${pkgs.coreutils}/bin/date +%s)

          # ⛔ FAIL CLOSED, AND "jq SAID FALSE" IS NOT PROOF OF IDLE.
          # The first version of this only branched on curl's exit status, so a
          # 200 carrying truncated JSON, an HTML error page, null, or a future
          # /slots schema made jq fail — which read exactly like "all slots
          # idle" and dropped the inhibitor 120s later. The server is least
          # able to answer precisely when it is most loaded, so that inverted
          # the safety property the comment claimed.
          #
          # Three outcomes, and ONLY a positively-proven idle may age the lock.
          verdict=unknown
          if body=$(${pkgs.curl}/bin/curl -sf -m 3 "$base/slots" 2>/dev/null); then
            verdict=$(printf '%s' "$body" | ${pkgs.jq}/bin/jq -r '
              if type == "array" and all(.[]; has("state") and (.state | type == "number"))
              then (if any(.[]; .state != 0) then "busy" else "idle" end)
              else "unknown" end' 2>/dev/null) || verdict=unknown
          elif body=$(${pkgs.curl}/bin/curl -sf -m 3 "$base/metrics" 2>/dev/null); then
            # vLLM publishes Prometheus text; a running request shows as a
            # non-zero vllm:num_requests_running gauge. Labels sit between the
            # name and the value, so the value is the LAST field.
            running=$(printf '%s' "$body" \
              | ${pkgs.gnugrep}/bin/grep -E '^vllm:num_requests_running' \
              | ${pkgs.gawk}/bin/awk '{print $NF}' | ${pkgs.coreutils}/bin/head -1)
            case "$running" in
              "") verdict=unknown ;;
              0|0.0|0.00) verdict=idle ;;
              *) verdict=busy ;;
            esac
          fi
          case "$verdict" in
            idle) : ;;
            *) last_busy=$now ;;
          esac

          if [ $((now - last_busy)) -lt $grace ]; then
            # Re-take it if the child died for any reason, rather than assuming
            # a pid we once recorded is still holding anything.
            if [ -z "$inhibitor" ] || ! kill -0 "$inhibitor" 2>/dev/null; then
              ${pkgs.systemd}/bin/systemd-inhibit --what=sleep --who=inference --why=serving --mode=block ${pkgs.coreutils}/bin/sleep infinity &
              inhibitor=$!
            fi
          else
            release
          fi
          ${pkgs.coreutils}/bin/sleep 2
        done
      '';
    };
  };
}
