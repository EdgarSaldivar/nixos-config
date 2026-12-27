# pelargir — says so when PinCollector's nightly training pull has not succeeded for 48 hours.
#
# The pull (CronJob `training-pull`, minas-tirith/manifests/pin-collector.yaml.in) is also what takes
# deleted accounts' scans and photos out of the training archive, so a pull that quietly stops breaks
# a promise to people. One failed night is no news: the next pull starts from the same checkpoint.
#
# The control plane already knows the answer: the CronJob's status.lastSuccessfulTime. This asks for
# it once a day and, when it is over 48 hours old, reports through the Healthchecks check that
# minas-ingress-external (./monitoring.nix) pings.
#
# ⛔ It shares that check on purpose, and must never hide a real outage behind it:
#   - it sends ONE /fail a day, naming the training pull in the body, and the ingress monitor's next
#     healthy ping (within 5 minutes) turns the check up again, so the check never stays red for this;
#   - while the ingress monitor is counting failures (its consecutive-failures is not 0) this waits,
#     and gives up for the day if that lasts: a /fail between the monitor's second and third failures
#     would leave the check already down when the outage is reported, and nobody would be told. An
#     outage that starts afterwards begins with two success pings, so it still arrives as up -> down.
#
# Not being able to tell is reported too: this host tells nobody about a failed unit.
#
# A pull that has never succeeded (a new cluster, or just unsuspended) counts from the first time this
# saw the schedule running, so turning the schedule on does not report at once. Suspended means the
# release does not run it: nothing is watched, and the clock starts again afterwards.
#
# Look: journalctl -u pincollector-training-watch; the pull's own log and what to do about each message:
# PinCollector docs/runbooks/training-feedback-loop.md.
{ config, pkgs, ... }:
let
  healthchecksSecret = config.sops.secrets."minas-ingress-healthchecks-url".path;
in
{
  systemd.services.pincollector-training-watch = {
    description = "Report when PinCollector's nightly training pull has not succeeded for 48 hours";
    after = [
      "network-online.target"
      "k3s.service"
    ];
    wants = [ "network-online.target" ];
    path = [
      config.services.k3s.package
      pkgs.coreutils
      pkgs.curl
      pkgs.util-linux
    ];
    environment = {
      MAX_AGE_HOURS = "48";
      PING_URL_FILE = healthchecksSecret;
      INGRESS_FAILURES_FILE = "/var/lib/minas-ingress-external/consecutive-failures";
      RETRY_SECONDS = "10";
      INGRESS_WAIT_SECONDS = "60";
    };
    serviceConfig = {
      Type = "oneshot";
      TimeoutStartSec = "30min";
      StateDirectory = "pincollector-training-watch";
      UMask = "0077";
    };
    script = ''
      set -u
      say() { logger --priority "daemon.$1" --tag pincollector-training-watch -- "$2"; }

      # Sends one message, unless the ingress monitor is in the middle of counting an outage.
      report() {
        say err "$1"
        url="$(head -n 1 "$PING_URL_FILE" 2>/dev/null || true)"
        if [ -z "$url" ]; then
          say err "the Healthchecks URL is missing or empty; nobody was told"
          exit 1
        fi
        for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
          failures="$(cat "$INGRESS_FAILURES_FILE" 2>/dev/null || echo 0)"
          if [ "$failures" = 0 ]; then
            curl -fsS -m 20 --data-raw "$1 This is not an outage." "$url/fail" >/dev/null \
              || say err "the message did not reach Healthchecks; nobody was told"
            exit 1
          fi
          sleep "$INGRESS_WAIT_SECONDS"
        done
        say err "minas's ingress is failing, which matters more; this is reported tomorrow"
        exit 1
      }

      # `<suspend> <lastSuccessfulTime>`; the second is empty until a pull has succeeded. The API may be
      # restarting (a switch does that), so ask for a minute before calling it unknown.
      answer=""
      for _ in 1 2 3 4 5 6; do
        answer="$(kubectl --request-timeout=10s -n pin-collector get cronjob training-pull \
          -o jsonpath='{.spec.suspend} {.status.lastSuccessfulTime}' || true)"
        [ -z "$answer" ] || break
        sleep "$RETRY_SECONDS"
      done
      suspended="''${answer%% *}"
      last="''${answer#* }"
      since_file="$STATE_DIRECTORY/watching-since"
      now="$(date +%s)"

      case "$suspended" in
        false) ;;
        true)
          rm -f "$since_file"
          say info "the pull is suspended; nothing to watch"
          exit 0
          ;;
        *) report "Cannot tell whether PinCollector's nightly training pull still runs: CronJob training-pull in namespace pin-collector answered '$answer'." ;;
      esac

      since=""
      [ -r "$since_file" ] && since="$(head -n 1 "$since_file")"
      case "$since" in
        "" | *[!0-9]*)
          since="$now"
          printf '%s\n' "$since" >"$since_file.tmp"
          mv "$since_file.tmp" "$since_file"
          ;;
      esac

      newest="$since"
      succeeded="never"
      if [ -n "$last" ]; then
        last_epoch="$(date -d "$last" +%s || true)"
        [ -n "$last_epoch" ] || report "Cannot tell when PinCollector's nightly training pull last succeeded: '$last'."
        succeeded="$last"
        [ "$last_epoch" -le "$newest" ] || newest="$last_epoch"
      fi

      hours="$(((now - newest) / 3600))"
      if [ "$((now - newest))" -le "$((MAX_AGE_HOURS * 3600))" ]; then
        say info "ok: last success $succeeded, ''${hours}h counted"
        exit 0
      fi
      report "PinCollector's nightly training pull has not succeeded for ''${hours}h (last success: $succeeded). Look at the Jobs of CronJob training-pull in namespace pin-collector."
    '';
  };

  systemd.timers.pincollector-training-watch = {
    description = "Check once a day that PinCollector's training pull still succeeds";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      # In the morning in California, hours after the pull (10:17 UTC).
      OnCalendar = "*-*-* 17:30:00 UTC";
      Persistent = true;
      RandomizedDelaySec = "2min";
    };
  };
}
