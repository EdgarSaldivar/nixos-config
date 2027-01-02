{ lib, pkgs, ... }:

# opencode's context limit for nardol follows whatever nardol serves
# (amonDinOpencodeSync in pkgs/amon-din.nix). Each assertion guards a way to
# break that while everything still looks fine: a limit that silently stops
# moving, a poll that reaches the inference port every minute, or a rewrite
# that damages a hand-edited config.
let
  amonDinText = builtins.readFile ../pkgs/amon-din.nix;

  # Records every URL it is asked for; answers /v1/models with FAKE_CTX and
  # FAKE_ID, allowing the contract to distinguish model-only from context edits.
  fakeCurl = pkgs.writeShellScriptBin "curl" ''
    url="''${!#}"
    printf '%s\n' "$url" >> "$FAKE_LOG"
    case "$url" in
      */v1/models) printf '{"data":[{"id":%s,"%s":%s,"modalities":{"vision":%s}}]}\n' "''${FAKE_ID:-\"default\"}" "''${FAKE_CTX_FIELD:-max_model_len}" "''${FAKE_CTX:-null}" "''${FAKE_VISION:-true}" ;;
      *) echo "unexpected request $url" >&2; exit 7 ;;
    esac
  '';
  fakeTools = pkgs.runCommand "amon-din-opencode-sync-fake-tools" { } ''
    mkdir -p $out/bin
    cat > $out/bin/opencode <<'EOF'
    #!/bin/sh
    echo "$*" >> "$FAKE_RELOADS"
    EOF
    cat > $out/bin/pgrep <<'EOF'
    #!/bin/sh
    exit "''${FAKE_NO_SERVICE:-0}"
    EOF
    chmod +x $out/bin/*
  '';
  sharedProfiles = import ../lib/inference-profiles.nix;
  changedProfiles = sharedProfiles // {
    profiles = sharedProfiles.profiles // {
      "qwen4-35b-a3b-fast" = sharedProfiles.profiles."qwen4-35b-a3b-fast" // {
        maxModelLen = sharedProfiles.profiles."qwen4-35b-a3b-fast".maxModelLen + 1;
      };
    };
  };
  syncUnderTest =
    (import ../pkgs/amon-din.nix {
      inherit pkgs;
      profiles = sharedProfiles;
      curl = fakeCurl;
    }).amon-din-opencode-sync;
  syncWithChangedProfiles =
    (import ../pkgs/amon-din.nix {
      inherit pkgs;
      profiles = changedProfiles;
      curl = fakeCurl;
    }).amon-din-opencode-sync;
in
# The menu must pass the serving profile. Called bare, the sync cannot tell an
# unchanged profile from a new one and reaches nardol's inference port on every
# one-minute poll.
if !lib.hasInfix ''amon-din-opencode-sync "$serving"'' amonDinText then
  throw "amon-din: the menu must call amon-din-opencode-sync with the serving profile"
else
  pkgs.runCommand "amon-din-opencode-sync-contract-ok"
    {
      nativeBuildInputs = [
        syncUnderTest
        fakeTools
        pkgs.gnugrep
        pkgs.diffutils
      ];
    }
    ''
      export HOME=$PWD FAKE_LOG=$PWD/requests FAKE_RELOADS=$PWD/reloads
      mkdir -p .config/amon-din .config/opencode
      STAMP=.config/amon-din/opencode-synced
      CHANGED_SYNC=${syncWithChangedProfiles}/bin/amon-din-opencode-sync
      # No notifications from a build.
      printf 'notify=0\n' > .config/amon-din/config
      OC=.config/opencode/opencode.jsonc
      cat > $OC <<'EOF'
      {
        // a comment that must survive
        "thinking": { "modelID": "old-thinking", "limit": { "context": 37888, "output": 16000 } }, // amon-din:nardol-context amon-din:nardol-output amon-din:nardol-model
        "fast": { "modelID": "old-fast", "limit": { "context": 37888, "output": 16000 } }, // amon-din:nardol-context amon-din:nardol-output amon-din:nardol-model
        "capabilities": { "input": ["text", "image"] }, // amon-din:nardol-input
        "mac": { "modelID": "local", "limit": { "context": 112000, "output": 16000 } }
      }
      EOF
      count() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }
      fail() { echo "FAIL: $*" >&2; cat $OC >&2; exit 1; }
      expect() { [ "$(count "$FAKE_LOG")" = "$1" ] && [ "$(count "$FAKE_RELOADS")" = "$2" ] \
        || fail "$3: expected $1 requests and $2 reloads, got $(count "$FAKE_LOG") and $(count "$FAKE_RELOADS")"; }

      # A new profile: one request, both thinking and fast entries are rewritten,
      # and the unmarked Mac entry is preserved.
      FAKE_CTX=147456 FAKE_ID='"default"' amon-din-opencode-sync tried-model
      [ "$(grep -c '"context": 147456' $OC)" = 2 ] || fail "marked lines not rewritten"
      [ "$(grep -c '"output": 16384' $OC)" = 2 ] || fail "ordinary context did not restore the legacy output reserve"
      [ "$(grep -c '"modelID": "default"' $OC)" = 2 ] || fail "marked model IDs not rewritten"
      grep -q '"context": 112000' $OC || fail "an unmarked line changed"
      grep -q '"context": 112000, "output": 16000' $OC || fail "an unmarked output changed"
      grep -q 'a comment that must survive' $OC || fail "a comment was lost"
      expect 1 1 "first sync"

      # The same profile again: nardol is not asked and nothing reloads.
      FAKE_CTX=147456 FAKE_ID='"default"' amon-din-opencode-sync tried-model
      expect 1 1 "unchanged profile"

      # A new model ID with the same context still changes the config and reloads.
      FAKE_CTX=147456 FAKE_ID='"muse-glimmer-1.5"' amon-din-opencode-sync muse-glimmer-1.5-30b-uncensored
      [ "$(grep -c '"modelID": "muse-glimmer-1.5"' $OC)" = 2 ] || fail "same-context model switch was not followed"
      [ "$(grep -c '"output": 16384' $OC)" = 2 ] || fail "muse reserve changed below its 262144 context"
      expect 2 2 "same-context model switch"

      # A switch is followed when both settings change.
      # Simulate a client with the old text-only Qwen capability.
      sed -i 's/"input": \["text", "image"\]/"input": ["text"]/' $OC
      export FAKE_VISION=true
      FAKE_CTX=262144 FAKE_ID='"qwen4-35b-a3b"' amon-din-opencode-sync qwen4-35b-a3b-fast
      [ "$(grep -c '"context": 262144' $OC)" = 2 ] || fail "a switch was not followed"
      [ "$(grep -c '"modelID": "qwen4-35b-a3b"' $OC)" = 2 ] || fail "model switch was not followed"
      [ "$(grep -c '"output": 32768' $OC)" = 2 ] || fail "qwen long-context reserve was not raised"
      grep -Fq '"input": ["text", "image"]' $OC || fail "Qwen4 vision was not enabled"
      expect 3 3 "switch"

      # A name-only stamp from an older package must be queried once, even
      # when the served limit has not changed, then replaced with the new stamp.
      printf 'qwen4-35b-a3b-fast\n' > "$STAMP"
      FAKE_CTX=262144 FAKE_ID='"qwen4-35b-a3b"' amon-din-opencode-sync qwen4-35b-a3b-fast
      expect 4 3 "legacy stamp"
      case "$(cat "$STAMP")" in qwen4-35b-a3b-fast:*) ;; *) fail "legacy stamp was not replaced" ;; esac
      FAKE_CTX=262144 FAKE_ID='"qwen4-35b-a3b"' amon-din-opencode-sync qwen4-35b-a3b-fast
      expect 4 3 "unchanged current stamp"

      # The same serving name with changed shared profile data is queried once.
      cp "$STAMP" old-stamp
      FAKE_CTX=140000 FAKE_ID='"qwen4-35b-a3b"' "$CHANGED_SYNC" qwen4-35b-a3b-fast
      [ "$(grep -c '"context": 140000' $OC)" = 2 ] || fail "changed profile data was not followed"
      [ "$(grep -c '"output": 16384' $OC)" = 2 ] || fail "ordinary qwen context did not restore the legacy output reserve"
      cmp -s "$STAMP" old-stamp && fail "profile data did not change the stamp"
      expect 5 4 "changed profile data"
      FAKE_CTX=140000 FAKE_ID='"qwen4-35b-a3b"' "$CHANGED_SYNC" qwen4-35b-a3b-fast
      expect 5 4 "unchanged changed-profile stamp"

      # Nothing usable from nardol: an error, the file untouched, and the stamp
      # not advanced, so the next poll retries the same profile.
      cp $OC before
      if FAKE_CTX=null FAKE_ID='"qwen4-35b-a3b"' amon-din-opencode-sync qwen4-35b-a3b-vision; then fail "no context must be an error"; fi
      cmp -s $OC before || fail "the file changed without a context"
      # Basalt names the field differently.
      FAKE_CTX_FIELD=context_length FAKE_CTX=155648 FAKE_ID='"qwen4-35b-a3b"' amon-din-opencode-sync qwen4-35b-a3b-vision
      [ "$(grep -c '"context": 155648' $OC)" = 2 ] || fail "did not retry after a failure"
      expect 7 5 "retry"

      # A model marker rejects missing or unsafe model IDs without changing the
      # file or advancing its stamp.
      cp $OC before-model-id
      if FAKE_CTX=65536 FAKE_ID=null amon-din-opencode-sync bad-model-id; then fail "missing model ID must be an error"; fi
      cmp -s $OC before-model-id || fail "the file changed without a model ID"
      if FAKE_CTX=65536 FAKE_ID='"bad/model"' amon-din-opencode-sync bad-model-id; then fail "unsafe model ID must be an error"; fi
      cmp -s $OC before-model-id || fail "the file changed with an unsafe model ID"
      expect 9 5 "bad model IDs"

      # No opencode service running: rewrite, but never start one to reload it.
      export FAKE_VISION=true
      FAKE_NO_SERVICE=1 FAKE_CTX=147456 FAKE_ID='"default"' amon-din-opencode-sync tried-model
      [ "$(grep -c '"context": 147456' $OC)" = 2 ] || fail "not rewritten without a service"
      grep -Fq '"input": ["text", "image"]' $OC || fail "image capability was not restored"
      expect 10 5 "no service"

      # Context-only configs from before model sync remain supported and do not
      # reject a missing ID.
      cat > legacy.jsonc <<'EOF'
      { "legacy": { "limit": { "context": 37888 } } // amon-din:nardol-context
      }
      EOF
      OPENCODE_CONFIG_FILE=$PWD/legacy.jsonc FAKE_CTX=32768 FAKE_ID=null amon-din-opencode-sync legacy
      grep -q '"context": 32768' legacy.jsonc || fail "legacy context-only config was not rewritten"
      expect 11 6 "legacy context-only config"

      # A config without the marker is neither read from nardol nor modified.
      printf '{ "limit": { "context": 1000 } }\n' > other.jsonc
      OPENCODE_CONFIG_FILE=$PWD/other.jsonc FAKE_CTX=147456 amon-din-opencode-sync other
      grep -q '"context": 1000' other.jsonc || fail "an unmarked config was modified"
      expect 11 6 "unmarked config"

      # The input marker alone also opts in to synchronization.
      printf '%s\n' '{ "input": ["text", "image"] } // amon-din:nardol-input' > input.jsonc
      OPENCODE_CONFIG_FILE=$PWD/input.jsonc FAKE_VISION=false amon-din-opencode-sync input-only
      grep -Fq '"input": ["text"]' input.jsonc || fail "input-only config was skipped"
      expect 12 7 "input-only config"

      printf '%s\n' '"modelID": "default" // amon-din:nardol-model' >> input.jsonc
      OPENCODE_CONFIG_FILE=$PWD/input.jsonc FAKE_VISION=false FAKE_ID='"text-only"' amon-din-opencode-sync input-only
      grep -Fq '"modelID": "text-only"' input.jsonc || fail "new marker ignored for unchanged profile"
      expect 13 8 "new marker"
      cp "$STAMP" valid-stamp
      printf '%s\n' '{ "limit": { // amon-din:nardol-context' '"context": 8192 } }' > misplaced.jsonc
      if OPENCODE_CONFIG_FILE=$PWD/misplaced.jsonc FAKE_CTX=32768 amon-din-opencode-sync misplaced; then
        fail "accepted context marker on the wrong line"
      fi
      cmp -s "$STAMP" valid-stamp || fail "advanced stamp for misplaced marker"

      # Output is opt-in, shares a line with its context marker, and is bounded
      # to half the served window when switching back to a 16384-token context.
      cat > short-context.jsonc <<'EOF'
      { "short": { "limit": { "context": 262144, "output": 32768 } } // amon-din:nardol-context amon-din:nardol-output
      }
      EOF
      unset FAKE_NO_SERVICE
      OPENCODE_CONFIG_FILE=$PWD/short-context.jsonc FAKE_CTX=16384 FAKE_ID='"muse-glimmer-1.5"' amon-din-opencode-sync short-context
      grep -q '"context": 16384, "output": 8192' short-context.jsonc || fail "short context did not bound output to half the window"
      expect 15 9 "short-context output bound"
      OPENCODE_CONFIG_FILE=$PWD/short-context.jsonc FAKE_CTX=262144 FAKE_ID='"muse-glimmer-1.5"' amon-din-opencode-sync muse-glimmer-1.5-30b-uncensored
      grep -q '"context": 262144, "output": 32768' short-context.jsonc || fail "Muse did not receive 32k output"
      expect 16 10 "Muse output"
      cp "$STAMP" valid-stamp
      printf '%s\n' '{ "limit": { "context": 8192, "output": 4096 } } // amon-din:nardol-output' > misplaced-output.jsonc
      if OPENCODE_CONFIG_FILE=$PWD/misplaced-output.jsonc FAKE_CTX=16384 amon-din-opencode-sync misplaced-output; then
        fail "accepted output marker without a same-line context marker"
      fi
      cmp -s "$STAMP" valid-stamp || fail "advanced stamp for misplaced output marker"

      # Another card: its address and its model arrive together, or not at all.
      echo opencode_card=erelas-3090 >> .config/amon-din/config; : > "$FAKE_LOG"
      cp short-context.jsonc no-url.jsonc
      if OPENCODE_CONFIG_FILE=$PWD/no-url.jsonc FAKE_CTX=131072 amon-din-opencode-sync m; then fail "another card's settings without its address"; fi
      cmp -s no-url.jsonc short-context.jsonc && [ ! -s "$FAKE_LOG" ] || fail "touched a config that cannot follow"
      printf '%s\n' '{ "baseURL": "http://nardol:8000/v1", // amon-din:nardol-url' '"a": { "limit": { "context": 1000 } }, // amon-din:nardol-context' '"baseURL": "http://127.0.0.1:8080/v1" }' > url.jsonc
      export OPENCODE_CONFIG_FILE=$PWD/url.jsonc
      cp url.jsonc url-before; if FAKE_CTX=null amon-din-opencode-sync m; then fail "no context from the other card"; fi
      cmp -s url.jsonc url-before || fail "moved to a card that did not answer properly"
      FAKE_CTX=262144 amon-din-opencode-sync m
      grep -q '"baseURL": "http://erelas:8080/v1", //' url.jsonc && grep -q '"context": 262144' url.jsonc || fail "did not move to the other card"
      grep -q '"baseURL": "http://127.0.0.1:8080/v1" }' url.jsonc || fail "changed an address that is not marked"
      grep -qx 'http://erelas:8080/v1/models' "$FAKE_LOG" && ! grep -q 8000 "$FAKE_LOG" || fail "asked the wrong card"
      # The shared address: one request per change, and the long reply it allows.
      sed -i 's/^opencode_card=.*/opencode_card=shared/' .config/amon-din/config; : > "$FAKE_LOG"
      for i in 1 2; do FAKE_CTX=262144 FAKE_ID='"coding"' amon-din-opencode-sync shared; done
      grep -q '"baseURL": "http://pelargir:8005/coding/v1", //' url.jsonc || fail "did not move to the shared address"
      [ "$(cat "$FAKE_LOG")" = http://pelargir:8005/coding/v1/models ] || fail "asked something else, or asked twice: $(cat "$FAKE_LOG")"
      # What OpenCode asks the router for by name has a window of its own, which no
      # card has to be asked about.
      cp url.jsonc apps.jsonc; sed -i '$d' apps.jsonc
      printf '%s\n' '"m": { "limit": { "context": 5, "output": 1 } }, // amon-din:app coding' '"n": { "limit": { "context": 6 } }, // amon-din:app coding:qwen4-35b-a3b-fast' '"o": { "limit": { "context": 7 } } } // amon-din:app other' >> apps.jsonc
      ! OPENCODE_CONFIG_FILE=$PWD/apps.jsonc FAKE_CTX=null amon-din-opencode-sync m2 || fail "this test proves nothing"
      [ "$(grep -c '"context": ${
        toString sharedProfiles.profiles."qwen4-35b-a3b-fast".maxModelLen
      }.* // amon-din:app coding' apps.jsonc)" = 2 ] && grep -q '"context": 7 .*app other' apps.jsonc && grep -q '"output": 1 ' apps.jsonc || { cat apps.jsonc; fail "the windows of the router's models"; }
      sed -i 's/^opencode_card=.*/opencode_card=nardol-4090/' .config/amon-din/config
      FAKE_CTX=262144 amon-din-opencode-sync m; grep -q '"baseURL": "http://nardol:8000/v1", //' url.jsonc || fail "did not come back, though the profile has the same name"
      touch $out
    ''
