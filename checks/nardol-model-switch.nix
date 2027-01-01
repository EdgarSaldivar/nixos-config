{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:

# `nardol-model switch` decides "already serving" before it touches the unit. On 2026-11-12 it
# trusted the saved choice: a stale drop-in had made the launcher refuse the 9B and serve the
# default (fallback=1), yet every switch back to the 9B answered "already serving" because the saved
# choice still named it. This runs nardol's own script, as built, against a fake systemctl and curl
# and a temporary serving file, and asserts it restarts unless the serving file says the wanted
# profile started without a fallback, keeping the tried-profile staleness rule.
#
# It also runs the unit's own start and post-stop steps against a fake docker, to assert that a tried
# model hands over to the default after two failed starts, that a profile of ours never hands over,
# that a clean stop clears the count, and that a start skipped because a game owns the GPU is not
# counted as a failure.
let
  nardol = nixosConfigurations.nardol.config;
  nardolModel = lib.findFirst (
    p: lib.getName p == "nardol-model"
  ) null nardol.environment.systemPackages;
  # Its text without the store references: the run below uses this system's tools and the fakes,
  # never nardol's binaries, so no x86_64-linux build is needed to check it on the Mac.
  script = builtins.unsafeDiscardStringContext nardolModel.text;
  stateDir = builtins.dirOf nardol.nardol.inference.profileStateFile;
  profileData = import ../lib/inference-profiles.nix;
  unit = nardol.systemd.services.docker-ikllama;
  launcher = builtins.unsafeDiscardStringContext unit.script;
  postStop = builtins.unsafeDiscardStringContext unit.postStop;
  fallbackProfile = profileData.default;
  want = lib.head (lib.filter (n: n != fallbackProfile) (lib.attrNames profileData.profiles));
in
assert lib.assertMsg (nardolModel != null) "nardol-model is not in nardol's system packages";
pkgs.runCommand "nardol-model-switch"
  {
    nativeBuildInputs = with pkgs; [
      coreutils
      gnused
      gawk
      gnugrep
      jq
    ];
    inherit
      script
      stateDir
      want
      fallbackProfile
      launcher
      postStop
      ;
    wantImage = profileData.profiles.${want}.image;
    defaultImage = profileData.profiles.${fallbackProfile}.image;
    wantEngine = profileData.profiles.${want}.engine;
    fallbackEngine = profileData.profiles.${fallbackProfile}.engine;
    passAsFile = [
      "script"
      "launcher"
      "postStop"
    ];
  }
  ''
    set -euo pipefail
    fail() { echo "nardol-model-switch: $*" >&2; exit 1; }
    tmp=$(mktemp -d)
    mkdir -p "$tmp/bin"

    # The script with its PATH line dropped and its two host paths pointed at the scratch dir.
    sed -e '1d' -e '/^export PATH=/d' \
      -e "s|/run/nardol-inference/serving|$tmp/run/serving|g" \
      -e "s|[^ (]*/bin/seatctl|$tmp/bin/seatctl|g" \
      -e "s|$stateDir|$tmp/state|g" "$scriptPath" > "$tmp/nardol-model"
    grep -q 'already serving' "$tmp/nardol-model" || fail "the script has no already-serving guard"
    ! grep -q -e /run/nardol-inference -e "$stateDir" "$tmp/nardol-model" || fail "a host path survived the rewrite"
    ! grep -q '^export PATH=' "$tmp/nardol-model" || fail "the script's PATH survived the rewrite"

    cat > "$tmp/bin/systemctl" <<EOF
    #!${pkgs.runtimeShell}
    echo "\$*" >> "$tmp/calls"
    unit="\''${!#}"
    case "\$1" in
      is-active)
        case "\$unit" in
          docker-ikllama) [ "\''${UNIT_ACTIVE:-1}" = 1 ] ;;
          nardol-gaming.target) [ "\''${GAMING:-0}" = 1 ] ;;
          *) exit 3 ;;
        esac ;;
      is-failed) [ "\''${FAILED:-0}" = 1 ] ;;
      restart|reset-failed|start|stop) exit 0 ;;
      *) exit 2 ;;
    esac
    EOF
    printf '#!%s\nexit 0\n' "${pkgs.runtimeShell}" > "$tmp/bin/curl"
    # What has the card for training: nothing, or the run in TRAINS. CHOICE is
    # what the card was set to, and the rest is what nardol-model tells it.
    cat > "$tmp/bin/seatctl" <<EOF
    #!${pkgs.runtimeShell}
    case "\$2" in
      who-trains) [ -z "\''${TRAINS:-}" ] || echo "\$TRAINS" ;;
      who-else) [ -z "\''${ELSE:-}" ] || echo "\$ELSE" ;;
      choice) echo "\''${CHOICE:-model}" ;;
      *) echo "\''${*:2}" >> "$tmp/seat-calls" ;;
    esac
    EOF
    chmod +x "$tmp/bin/systemctl" "$tmp/bin/curl" "$tmp/bin/seatctl"
    export PATH="$tmp/bin:$PATH"

    now=$(date +%s)
    setup() {
      rm -rf "$tmp/state" "$tmp/run"; mkdir -p "$tmp/state/profiles.d" "$tmp/run"
      : > "$tmp/calls"; : > "$tmp/seat-calls"; echo "$1" > "$tmp/state/profile"
    }
    serving() { printf 'profile=%s\nengine=%s\nstarted=%s\nfallback=%s\n' "$1" "$2" "$3" "$4" > "$tmp/run/serving"; }
    switch() { UNIT_ACTIVE="''${UNIT_ACTIVE:-1}" bash "$tmp/nardol-model" switch "$1" > "$tmp/out" 2>&1 || true; }
    already() {
      grep -qx "already serving $1" "$tmp/out" || fail "$2: expected already serving, got: $(cat "$tmp/out")"
      ! grep -q '^restart ' "$tmp/calls" || fail "$2: restarted though already serving"
    }
    restarted() {
      ! grep -q 'already serving' "$tmp/out" || fail "$2: said already serving: $(cat "$tmp/out")"
      grep -qx 'restart docker-ikllama' "$tmp/calls" || fail "$2: no restart: $(cat "$tmp/out")"
      [ "$(cat "$tmp/state/profile")" = "$1" ] || fail "$2: the saved choice is not $1"
    }

    # 2026-11-12: saved choice the 9B, the default serving after a fallback.
    setup "$want"; serving "$fallbackProfile" "$fallbackEngine" "$now" 1; switch "$want"
    restarted "$want" "after a fallback"
    # The wanted profile started cleanly: nothing to do.
    setup "$want"; serving "$want" "$wantEngine" "$now" 0; switch "$want"
    already "$want" "serving cleanly"
    # The serving file names the profile but says it fell back, or there is no serving file.
    setup "$want"; serving "$want" "$wantEngine" "$now" 1; switch "$want"
    restarted "$want" "profile with fallback=1"
    setup "$want"; switch "$want"
    restarted "$want" "no serving file"
    # Inference stopped: recorded, not restarted, as before.
    setup "$want"; serving "$want" "$wantEngine" "$now" 0; UNIT_ACTIVE=0 switch "$want"
    grep -q '^recorded ' "$tmp/out" || fail "stopped unit: $(cat "$tmp/out")"
    ! grep -q '^restart ' "$tmp/calls" || fail "stopped unit: restarted"

    # The card's history and its timed changes hear of each choice, and how it went.
    told() { [ "$(cat "$tmp/seat-calls")" = "$1" ] || fail "$2: told seatctl: $(cat "$tmp/seat-calls")"; }
    setup "$fallbackProfile"; serving "$want" "$wantEngine" "$now" 1
    echo "$fallbackProfile" > "$tmp/state/profile"; switch "$want"
    told "$(printf 'chose %s\nnoted serve %s ok' "$want" "$want")" "a new choice"
    setup "$want"; serving "$want" "$wantEngine" "$now" 0; switch "$want"
    told "chose $want" "a choice that changed nothing"
    setup "$want"; switch no-such-profile; told "" "an unknown profile"
    # Set to free: nothing runs, and choosing a model is what starts it again.
    setup "$want"; CHOICE=free UNIT_ACTIVE=0 switch "$want"
    restarted "$want" "a card that was free"
    setup "$want"; CHOICE=free UNIT_ACTIVE=0 TRAINS=recaps switch "$want"
    ! grep -q '^restart ' "$tmp/calls" || fail "a free card in training: restarted"
    setup "$want"; CHOICE=free UNIT_ACTIVE=0 GAMING=1 switch "$want"
    ! grep -q '^restart ' "$tmp/calls" || fail "a free card in a game: restarted"

    # A job may have a card that is free, and keeps it.
    setup "$fallbackProfile"; CHOICE=free UNIT_ACTIVE=0 ELSE="a job holds gpu.lock" switch "$want"
    ! grep -q '^restart ' "$tmp/calls" && [ ! -s "$tmp/seat-calls" ] && [ "$(cat "$tmp/state/profile")" = "$fallbackProfile" ] || fail "loaded a model over a job"
    grep -q 'busy: a job holds gpu.lock' "$tmp/out" || fail "did not say who has the card: $(cat "$tmp/out")"
    setup "$want"; ! CHOICE=free UNIT_ACTIVE=0 ELSE="a job" bash "$tmp/nardol-model" serve > "$tmp/out" 2>&1 || fail "served over a job"
    ! grep -qE '^(re)?start ' "$tmp/calls" || fail "serve started over a job"
    # Serving the same model again is no new choice: it must not cancel its end time.
    setup "$want"; serving "$want" "$wantEngine" "$now" 0; bash "$tmp/nardol-model" serve > "$tmp/out" 2>&1 || fail "serve"
    told "noted serve $want ok" "serve with the same model"
    # Forgetting a tried model does not fill a card that is free.
    setup gone-soon; echo '{}' > "$tmp/state/profiles.d/gone-soon.json"
    sed 's|^\( *\)rm -rf "/[^"]*"|\1:|' "$tmp/nardol-model" > "$tmp/nardol-model-forget"
    CHOICE=free UNIT_ACTIVE=0 bash "$tmp/nardol-model-forget" forget gone-soon > "$tmp/out" 2>&1 || fail "forget: $(cat "$tmp/out")"
    ! grep -qE '^(re)?start ' "$tmp/calls" && [ "$(cat "$tmp/state/profile")" = "$fallbackProfile" ] || fail "forget loaded a model on a free card"

    # Five failed starts: nothing serves, and the switch must lift systemd's limit and start.
    setup "$want"; UNIT_ACTIVE=0 FAILED=1 switch "$want"
    restarted "$want" "failed unit"
    grep -B1 -x 'restart docker-ikllama' "$tmp/calls" | grep -q '^reset-failed docker-ikllama' \
      || fail "failed unit: restarted without lifting the start limit"
    setup "$want"; UNIT_ACTIVE=0 FAILED=1 GAMING=1 switch "$want"
    ! grep -q '^restart ' "$tmp/calls" || fail "failed unit: restarted during a game"
    setup "$want"; UNIT_ACTIVE=0 FAILED=1 TRAINS=recaps switch "$want"
    ! grep -q '^restart ' "$tmp/calls" || fail "failed unit: restarted during training"
    grep -q '^recorded .*recaps' "$tmp/out" || fail "failed unit: did not name the training: $(cat "$tmp/out")"

    # Tried profiles keep the staleness rule: tweaked after it started means restart.
    tried=switch-test
    setup "$tried"; echo '{}' > "$tmp/state/profiles.d/$tried.json"
    serving "$tried" vllm "$((now + 100))" 0; switch "$tried"
    already "$tried" "tried, untouched since it started"
    setup "$tried"; echo '{}' > "$tmp/state/profiles.d/$tried.json"
    serving "$tried" vllm "$((now - 100))" 0; switch "$tried"
    restarted "$tried" "tried, tweaked since it started"

    # The endpoint answers, but the launcher served the default: not a successful switch.
    setup "$want"; serving "$fallbackProfile" "$fallbackEngine" "$now" 1
    ! bash "$tmp/nardol-model" switch "$want" > "$tmp/out" 2>&1 || fail "a fallback was reported as a switch"
    grep -q "$want did not start; $fallbackProfile is serving" "$tmp/out" || fail "a fallback was not named: $(cat "$tmp/out")"

    # The unit's own start and post-stop steps, on the scratch dirs, against a fake docker.
    for step in launcher postStop; do
      path="''${step}Path"
      sed -e "s|$stateDir|$tmp/state|g" "''${!path}" > "$tmp/$step"
      ! grep -q "$stateDir" "$tmp/$step" || fail "a host path survived in $step"
    done
    printf '#!%s\necho "$*" >> "%s"\n' "${pkgs.runtimeShell}" "$tmp/docker-calls" > "$tmp/bin/docker"
    chmod +x "$tmp/bin/docker"
    export RUNTIME_DIRECTORY="$tmp/run"
    # start: what one start runs. ended RESULT: the post-stop step, then systemd's own cleanup.
    start() { : > "$tmp/docker-calls"; bash -e "$tmp/launcher" 2> "$tmp/log" || fail "the launcher failed: $(cat "$tmp/log")"; }
    ended() { SERVICE_RESULT="$1" bash -e "$tmp/postStop" || fail "the post-stop step failed on $1"; rm -f "$tmp/run/serving"; }
    ran() {
      grep -qF -- "$2" "$tmp/docker-calls" || fail "$4: did not run $2: $(cat "$tmp/docker-calls")"
      grep -qx "profile=$1" "$tmp/run/serving" || fail "$4: not reported as $1"
      grep -qx "fallback=$3" "$tmp/run/serving" || fail "$4: fallback is not $3"
    }

    # A profile of ours that keeps failing is started again, never replaced.
    setup "$want"
    for _ in 1 2 3; do start; ran "$want" "$wantImage" 0 "one of ours that failed"; ended exit-code; done
    ended success

    # A tried model hands over to the default after two failed starts in a row.
    setup "$tried"
    echo '{"engine":"vllm","model":"org/tried","ctx":32768,"kv":"fp8","gpu":0.9,"seqs":4}' \
      > "$tmp/state/profiles.d/$tried.json"
    start; ran "$tried" org/tried 0 "tried, first start"
    ended exit-code
    start; ran "$tried" org/tried 0 "tried, after one failure"
    ended exit-code
    start; ran "$fallbackProfile" "$defaultImage" 1 "tried, after two failures"
    ended success
    # A clean stop clears the count, and starts skipped for a game are not failures.
    start; ended exit-code; start; ended success
    start; ended exit-code
    start; ran "$tried" org/tried 0 "tried, one failure after a clean stop"
    ended success
    for _ in 1 2 3; do ended exec-condition; done
    start; ran "$tried" org/tried 0 "tried, after skipped starts"
    ended success

    # An unknown saved choice serves the default.
    setup no-such-profile
    start; ran "$fallbackProfile" "$defaultImage" 1 "unknown saved choice"

    touch "$out"
  ''
