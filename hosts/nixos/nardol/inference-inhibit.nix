# Hold off a sleep while nardol's model is answering someone.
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
in
lib.mkIf cfg.enable {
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
