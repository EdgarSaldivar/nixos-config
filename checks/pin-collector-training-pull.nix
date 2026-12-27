# PinCollector's nightly training pull: the schedule as the cluster gets it, and pelargir's watch on it.
#
# The watch's mistakes would be quiet: silence when the pull has stopped, or a daily false alarm that gets
# ignored. So the RENDERED script runs here against a stand-in kubectl, curl and logger.
{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:
let
  pelargir = nixosConfigurations.pelargir.config;
  unit = pelargir.systemd.services.pincollector-training-watch;
  script = pkgs.writeText "pincollector-training-watch.rendered.sh" unit.script;
  pinned = import ../hosts/nixos/minas-tirith/pin-collector-release.nix;
  render =
    release:
    (import ../hosts/nixos/pelargir/manifest-renderers.nix {
      inherit lib pkgs;
      pinCollectorReleaseSource = release;
    }).pinCollectorManifest;
  on = render (pinned // { enabled = true; });
  off = render (pinned // { enabled = false; });
  wiring =
    assert lib.assertMsg
      (lib.elem "timers.target" pelargir.systemd.timers.pincollector-training-watch.wantedBy)
      "training watch: nothing starts it";
    assert lib.assertMsg (unit.environment.MAX_AGE_HOURS == "48") "training watch: not 48 hours";
    "ok";
in
pkgs.runCommand "pin-collector-training-pull"
  {
    nativeBuildInputs = [
      pkgs.shellcheck
      pkgs.yq-go
    ];
    inherit on off wiring;
  }
  ''
    set -euo pipefail
    fail() { echo "pin-collector-training-pull: $*" >&2; exit 1; }

    # The schedule (PinCollector docs/runbooks/training-feedback-loop.md, "The schedule").
    q() { yq -N -o=json -I=0 "select(.kind == \"CronJob\" and .metadata.name == \"training-pull\") | $1" "$2"; }
    [ "$(q .spec.suspend "$on")" = false ] || fail "suspended in an enabled release"
    [ "$(q .spec.suspend "$off")" = true ] || fail "runs while the release is not enabled"
    [ "$(q '.spec | del(.jobTemplate)' "$on")" = '{"suspend":false,"schedule":"17 10 * * *","timeZone":"Etc/UTC","concurrencyPolicy":"Forbid","startingDeadlineSeconds":3600,"successfulJobsHistoryLimit":3,"failedJobsHistoryLimit":7}' ] \
      || fail "not every night at 10:17 UTC, one at a time: $(q '.spec | del(.jobTemplate)' "$on")"
    [ "$(q .spec.jobTemplate.spec.backoffLimit "$on")" = 0 ] || fail "a night retries"
    [ "$(q .spec.jobTemplate.spec.activeDeadlineSeconds "$on")" = 7200 ] || fail "no two-hour limit"
    [ "$(q '.spec.jobTemplate.spec.template.spec.containers[0].args' "$on")" = '["python","-m","app.maintenance.training_pull"]' ] \
      || fail "the args are not the pull's, which takes none"

    # The watch.
    shellcheck --shell=bash ${script}
    mkdir bin state
    printf '#!${pkgs.runtimeShell}\n[ -e kubectl-fails ] && exit 1\ncat answer\n' > bin/kubectl
    printf '#!${pkgs.runtimeShell}\necho "$@" >> pings\n' > bin/curl
    printf '#!${pkgs.runtimeShell}\necho "$@" >> log\n' > bin/logger
    chmod +x bin/*
    export STATE_DIRECTORY=$PWD/state PING_URL_FILE=$PWD/url MAX_AGE_HOURS=${unit.environment.MAX_AGE_HOURS}
    echo https://ping.invalid/check > url
    ago() { date -u -d "@$(( $(date +%s) - $1 * 3600 ))" +%Y-%m-%dT%H:%M:%SZ; }
    # run <want exit> <want pings> <name>
    run() {
      : > pings; : > log; local rc=0
      PATH=$PWD/bin:$PATH ${pkgs.runtimeShell} -e ${script} || rc=$?
      [ "$rc" = "$1" ] || fail "$3: exit $rc, wanted $1: $(cat log)"
      [ "$(wc -l < pings)" = "$2" ] || fail "$3: $(wc -l < pings) pings, wanted $2: $(cat pings)"
    }
    watching() { echo "$(( $(date +%s) - $1 * 3600 ))" > state/watching-since; }

    printf 'false ' > answer;                run 0 0 "just turned on, no pull yet"
    [ -s state/watching-since ] || fail "the clock did not start"
    watching 47;                             run 0 0 "no pull yet, 47 hours"
    watching 50;                             run 1 1 "never succeeded, 50 hours"
    grep -q 'https://ping.invalid/check/fail' pings || fail "not reported as a failure"
    grep -q 'training pull has not succeeded for 50h (last success: never)' pings || fail "the message does not say what is wrong: $(cat pings)"
    watching 900
    printf 'false %s' "$(ago 1)" > answer;   run 0 0 "last night's pull"
    printf 'false %s' "$(ago 47)" > answer;  run 0 0 "one missed night"
    printf 'false %s' "$(ago 49)" > answer;  run 1 1 "two missed nights"
    printf 'false %s' "$(ago 49)" > answer;  run 1 1 "still, the day after"
    : > url;                                 run 1 0 "no address to report to"
    grep -q 'nobody was told' log || fail "silent about having no address"
    echo https://ping.invalid/check > url
    printf 'true %s' "$(ago 900)" > answer;  run 0 0 "suspended"
    [ ! -e state/watching-since ] || fail "the clock runs while suspended"
    printf 'false %s' "$(ago 900)" > answer; run 0 0 "resumed after weeks"
    printf 'false nonsense' > answer;        run 1 0 "an unreadable time"
    printf 'maybe ' > answer;                run 1 0 "an unexpected answer"
    : > answer;                              run 1 0 "an empty answer"
    touch kubectl-fails;                     run 1 0 "the API does not answer"; rm kubectl-fails
    : > state/watching-since
    printf 'false ' > answer;                run 0 0 "an empty clock file starts again"
    touch $out
  ''
