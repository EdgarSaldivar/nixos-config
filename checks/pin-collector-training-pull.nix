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
  pkgsPelargir = nixosConfigurations.pelargir.pkgs;
  unit = pelargir.systemd.services.pincollector-training-watch;
  script = pkgs.writeText "pincollector-training-watch.rendered.sh" unit.script;
  pinned = import ../hosts/nixos/minas-tirith/pin-collector-release.nix;
  render =
    release:
    (import ../hosts/nixos/pelargir/manifest-renderers.nix {
      inherit lib pkgs;
      pinCollectorReleaseSource = release;
      # Python's jobs; checks/pin-collector-server.nix holds what `jobs` makes of them.
      pinCollectorServerReleaseSource =
        import ../hosts/nixos/minas-tirith/pin-collector-server-release.nix
        // {
          visitors = "python";
          jobs = "python";
        };
    }).pinCollectorManifest;
  on = render (
    pinned
    // {
      enabled = true;
      trainingPull = true;
    }
  );
  disabled = render (
    pinned
    // {
      enabled = false;
      trainingPull = true;
    }
  );
  # An image from before the sharing questions: its export would take scans nobody agreed to.
  notSaid = render (removeAttrs pinned [ "trainingPull" ] // { enabled = true; });
  wiring =
    assert lib.assertMsg
      (lib.elem "timers.target" pelargir.systemd.timers.pincollector-training-watch.wantedBy)
      "training watch: nothing starts it";
    assert lib.assertMsg (unit.environment.MAX_AGE_HOURS == "48") "training watch: not 48 hours";
    assert lib.assertMsg (
      pelargir.systemd.timers.pincollector-training-watch.timerConfig.OnCalendar == "*-*-* 17:30:00 UTC"
    ) "training watch: not once a day, hours after the pull";
    assert lib.assertMsg (
      unit.environment.INGRESS_FAILURES_FILE
      == "/var/lib/${pelargir.systemd.services.minas-ingress-external.serviceConfig.StateDirectory}/consecutive-failures"
    ) "training watch: does not read the ingress monitor's own count";
    assert lib.assertMsg (lib.all (p: lib.elem p unit.path) [
      pelargir.services.k3s.package
      pkgsPelargir.curl
      pkgsPelargir.coreutils
      pkgsPelargir.util-linux
    ]) "training watch: a program it runs is not on its path";
    "ok";
in
pkgs.runCommand "pin-collector-training-pull"
  {
    nativeBuildInputs = [
      pkgs.shellcheck
      pkgs.yq-go
    ];
    inherit
      on
      disabled
      notSaid
      wiring
      ;
  }
  ''
    set -euo pipefail
    fail() { echo "pin-collector-training-pull: $*" >&2; exit 1; }

    # The schedule (PinCollector docs/runbooks/training-feedback-loop.md, "The schedule").
    q() { yq -N -o=json -I=0 "select(.kind == \"CronJob\" and .metadata.name == \"training-pull\") | $1" "$2"; }
    [ "$(q .spec.suspend "$on")" = false ] || fail "suspended in an enabled release"
    [ "$(q .spec.suspend "$disabled")" = true ] || fail "runs while the release is not enabled"
    [ "$(q .spec.suspend "$notSaid")" = true ] || fail "runs with an image that does not say it leaves out scans nobody agreed to"
    label=$(q .spec.jobTemplate.spec.template.metadata.labels.app "$on" | tr -d '"')
    [ "$(yq -N "select(.kind == \"NetworkPolicy\" and .metadata.name == \"postgres-ingress\") | .spec.ingress[0].from[0].podSelector.matchExpressions[0].values | contains([\"$label\"])" "$on")" = true ] \
      || fail "postgres-ingress does not admit the pull"
    [ "$(q '.spec | del(.jobTemplate)' "$on")" = '{"suspend":false,"schedule":"17 10 * * *","timeZone":"Etc/UTC","concurrencyPolicy":"Forbid","startingDeadlineSeconds":3600,"successfulJobsHistoryLimit":3,"failedJobsHistoryLimit":7}' ] \
      || fail "not every night at 10:17 UTC, one at a time: $(q '.spec | del(.jobTemplate)' "$on")"
    [ "$(q .spec.jobTemplate.spec.backoffLimit "$on")" = 0 ] || fail "a night retries"
    [ "$(q .spec.jobTemplate.spec.activeDeadlineSeconds "$on")" = 7200 ] || fail "no two-hour limit"
    [ "$(q '.spec.jobTemplate.spec.template.spec.containers[0].args' "$on")" = '["python","-m","app.maintenance.training_pull"]' ] \
      || fail "the args are not the pull's, which takes none"

    # The watch.
    shellcheck --shell=bash ${script}
    mkdir bin state
    printf '#!${pkgs.runtimeShell}\necho x >> asked\n[ -e kubectl-fails ] && exit 1\ncat answer\n' > bin/kubectl
    printf '#!${pkgs.runtimeShell}\necho "$@" >> pings\n' > bin/curl
    printf '#!${pkgs.runtimeShell}\necho "$@" >> log\n' > bin/logger
    # Every wait: the ingress monitor recovers, or the API comes back, when the case says so.
    printf '#!${pkgs.runtimeShell}\necho "$1" >> waits\n[ -e recovers ] && echo 0 > ingress\n[ -e api-returns ] && rm -f kubectl-fails\nexit 0\n' > bin/sleep
    chmod +x bin/*
    export STATE_DIRECTORY=$PWD/state PING_URL_FILE=$PWD/url MAX_AGE_HOURS=${unit.environment.MAX_AGE_HOURS}
    export INGRESS_FAILURES_FILE=$PWD/ingress RETRY_SECONDS=1 INGRESS_WAIT_SECONDS=2
    echo https://ping.invalid/check > url
    echo 0 > ingress
    ago() { date -u -d "@$(( $(date +%s) - $1 * 3600 ))" +%Y-%m-%dT%H:%M:%SZ; }
    # run <want exit> <want pings> <name>
    run() {
      : > pings; : > log; : > waits; : > asked; local rc=0
      PATH=$PWD/bin:$PATH ${pkgs.runtimeShell} -e ${script} || rc=$?
      [ "$rc" = "$1" ] || fail "$3: exit $rc, wanted $1: $(cat log)"
      [ "$(wc -l < pings)" = "$2" ] || fail "$3: $(wc -l < pings) pings, wanted $2: $(cat pings)"
      [ "$2" = 0 ] || grep -q 'https://ping.invalid/check/fail' pings || fail "$3: not reported as a failure"
    }
    watching() { echo "$(( $(date +%s) - $1 * 3600 ))" > state/watching-since; }

    printf 'false ' > answer;                run 0 0 "just turned on, no pull yet"
    [ -s state/watching-since ] || fail "the clock did not start"
    watching 47;                             run 0 0 "no pull yet, 47 hours"
    watching 50;                             run 1 1 "never succeeded, 50 hours"
    grep -q 'training pull has not succeeded for 50h (last success: never)' pings || fail "the message does not say what is wrong: $(cat pings)"
    watching 900
    printf 'false %s' "$(ago 1)" > answer;   run 0 0 "last night's pull"
    printf 'false %s' "$(ago 47)" > answer;  run 0 0 "one missed night"
    printf 'false %s' "$(ago 49)" > answer;  run 1 1 "two missed nights"
    printf 'false %s' "$(ago 49)" > answer;  run 1 1 "still, the day after"

    # Never between the ingress monitor's failures.
    echo 2 > ingress;                        run 1 0 "during an outage"
    [ "$(wc -l < waits)" = 15 ] || fail "did not wait for the outage to end"
    grep -q 'reported tomorrow' log || fail "silent about holding the message back"
    touch recovers;                          run 1 1 "the outage ends while it waits"; rm recovers
    echo 0 > ingress; rm ingress;            run 1 1 "the ingress monitor has no count yet"; echo 0 > ingress

    : > url;                                 run 1 0 "no address to report to"
    grep -q 'nobody was told' log || fail "silent about having no address"
    echo https://ping.invalid/check > url
    printf 'true %s' "$(ago 900)" > answer;  run 0 0 "suspended"
    [ ! -e state/watching-since ] || fail "the clock runs while suspended"
    printf 'false %s' "$(ago 900)" > answer; run 0 0 "resumed after weeks"

    # Not knowing is news too, once the API has had a minute.
    printf 'false nonsense' > answer;        run 1 1 "an unreadable time"
    printf 'maybe ' > answer;                run 1 1 "an unexpected answer"
    : > answer;                              run 1 1 "an empty answer"
    printf 'false %s' "$(ago 1)" > answer
    touch kubectl-fails;                     run 1 1 "the CronJob is gone, or the API stays away"
    [ "$(wc -l < asked)" = 6 ] || fail "asked $(wc -l < asked) times, not 6"
    touch api-returns;                       run 0 0 "the API was only restarting"; rm api-returns
    : > state/watching-since
    printf 'false ' > answer;                run 0 0 "an empty clock file starts again"
    touch $out
  ''
