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
# ⛔ It shares that check on purpose, and it stays honest: this sends ONE /fail a day, naming the
# training pull in the body, and the ingress monitor's next healthy ping (within 5 minutes) turns the
# check up again. So a stale pull means one message a day until somebody looks, and never a check that
# stays red and hides a real outage: an outage also starts with two "transient" success pings before
# its /fail, so it still arrives as an up -> down change.
#
# A pull that has never succeeded (a new cluster, or just unsuspended) counts from the first time this
# saw the schedule running, so turning the schedule on does not report at once. Suspended means the
# release is off: nothing is watched, and the clock starts again afterwards.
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
    };
    serviceConfig = {
      Type = "oneshot";
      TimeoutStartSec = "2min";
      StateDirectory = "pincollector-training-watch";
      UMask = "0077";
    };
    script = ''
      set -u
      say() { logger --priority "daemon.$1" --tag pincollector-training-watch -- "$2"; }

      # `<suspend> <lastSuccessfulTime>`; the second is empty until a pull has succeeded.
      if ! answer="$(kubectl --request-timeout=20s -n pin-collector get cronjob training-pull \
           -o jsonpath='{.spec.suspend} {.status.lastSuccessfulTime}')"; then
        say err "could not read the training-pull CronJob; nothing is known about the pull"
        exit 1
      fi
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
        *)
          say err "unexpected answer about the training-pull CronJob: $answer"
          exit 1
          ;;
      esac

      since=""
      [ -r "$since_file" ] && since="$(head -n 1 "$since_file")"
      case "$since" in
        ""|*[!0-9]*)
          since="$now"
          printf '%s\n' "$since" >"$since_file.tmp"
          mv "$since_file.tmp" "$since_file"
          ;;
      esac

      newest="$since"
      succeeded="never"
      if [ -n "$last" ]; then
        if ! last_epoch="$(date -d "$last" +%s)"; then
          say err "unreadable lastSuccessfulTime: $last"
          exit 1
        fi
        succeeded="$last"
        [ "$last_epoch" -gt "$newest" ] && newest="$last_epoch"
      fi

      hours="$(( (now - newest) / 3600 ))"
      if [ "$(( now - newest ))" -le "$(( MAX_AGE_HOURS * 3600 ))" ]; then
        say info "ok: last success $succeeded, ''${hours}h counted"
        exit 0
      fi

      message="PinCollector's nightly training pull has not succeeded for ''${hours}h (last success: $succeeded). This is not an outage. Look at the Jobs of CronJob training-pull in namespace pin-collector."
      say err "$message"
      url="$(head -n 1 "$PING_URL_FILE" 2>/dev/null || true)"
      if [ -z "$url" ]; then
        say err "the Healthchecks URL is missing or empty; nobody was told"
        exit 1
      fi
      curl -fsS -m 20 --data-raw "$message" "$url/fail" >/dev/null \
        || say err "the message did not reach Healthchecks; nobody was told"
      exit 1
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
