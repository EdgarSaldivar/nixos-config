{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:

# Scenes change several cards from one click (pkgs/amon-din-scene.nix), so what
# they must not do is checked as behaviour: touch a card that trains or works for
# someone else, do something the question did not say, or move OpenCode to a card
# whose model did not load.
let
  seats = (import ../lib/gpu-seats.nix).seats;
  scenes = import ../lib/gpu-scenes.nix;
  inherit ((import ../pkgs/amon-din.nix { inherit pkgs; }).amon-din-scene.passthru) data;
  hasGames =
    id:
    let
      s = lib.findFirst (s: s.id == id) null seats;
    in
    s != null
    && nixosConfigurations.${s.host}.config.fleet.gpuSeats.seats.${id}.gamingUnit or null != null;
  badCards = lib.concatLists (
    lib.mapAttrsToList (
      scene: s:
      lib.concatLists (
        lib.mapAttrsToList (
          id: want:
          lib.optional (
            !(
              if want == "play" then
                hasGames id
              else if want == "free" then
                lib.any (x: x.id == id) seats && data.models ? ${id}
              else
                lib.elem want (data.models.${id} or [ ])
            )
          ) "${scene}: ${id} cannot do ${want}"
        ) s.cards
      )
      ++ lib.optional (
        s ? opencode && !(lib.elem s.opencode data.opencode)
      ) "${scene}: OpenCode cannot use ${s.opencode}"
      # Moving OpenCode to a card the scene empties would leave it with nothing.
      ++ lib.optional (
        s ? opencode
        && lib.elem (s.cards.${s.opencode} or "") [
          "free"
          "play"
        ]
      ) "${scene}: OpenCode would move to a card without a model"
    ) scenes
  );

  # Each fake writes down how it was called. FAIL names a card that refuses.
  fake =
    name: body:
    pkgs.writeShellScriptBin name ''
      ${body}
    '';
  scene = import ../pkgs/amon-din-scene.nix {
    inherit pkgs lib data;
    cards = fake "amon-din-seats" ''cat "$T/cards"'';
    seat = fake "amon-din-seat" ''
      echo "seat $* quiet=''${QUIET:-}" >> "$T/calls"
      [ "''${FAIL:-}" != "$1" ] || { echo "$1 is busy"; exit 1; }
    '';
    play = fake "amon-din" ''echo "play $* yes=''${YES:-}" >> "$T/calls"'';
    # Answers questions with yes when YES is set. `meanwhile` stands for what
    # happened to the cards while a question was open.
    osascript = "${fake "osascript" ''
      echo "$*" >> "$T/asked"
      [ ! -e "$T/meanwhile" ] || mv "$T/meanwhile" "$T/cards"
      [ -n "''${YES:-}" ]
    ''}/bin/osascript";
    # Its own file: a card is what `calls` is about.
    route = fake "amon-din-route" ''
      echo "$*" >> "$T/routed"
      [ -z "''${NOROUTER:-}" ]
    '';
    sync = fake "amon-din-opencode-sync" ''
      if [ "$1" = --check ]; then [ -z "''${NOMARK:-}" ] || { echo "no marker for $OPENCODE_CARD"; exit 1; }; exit 0; fi
      echo "sync $*" >> "$T/calls"
    '';
  };
in
if badCards != [ ] then
  throw "gpu-scenes: ${lib.concatStringsSep "; " badCards}"
else
  pkgs.runCommand "amon-din-scene-contract-ok"
    {
      nativeBuildInputs = [
        scene
        pkgs.gnugrep
        pkgs.jq
      ];
    }
    ''
      export HOME=$PWD T=$PWD; CFG=.config/amon-din/config
      fail() { echo "FAIL: $*" >&2; cat out calls cards >&2; exit 1; }
      # nardol, erelas's 3090 and edoras's 3090, as `mode` or `mode:profile`.
      cards() {
        jq -n --arg n "$1" --arg e "$2" --arg d "$3" 'def s: split(":") | {mode: .[0], profile: .[1], name: .[2], managed: (.[0] == "training")};
          {history: [], seats: ({"nardol-4090": $n, "erelas-3090": $e, "edoras-3090": $d, "edoras-a4000": "serving:qwen3.5-9b-fp8-batch"} | map_values(select(. != "") | s))}' > cards
      }
      begin() { cards "$@"; : > calls; : > out; rm -rf .config; mkdir -p .config/amon-din; echo notify=0 > $CFG; }
      run() { amon-din-scene "$@" > out 2>&1; }
      did() { [ "$(sort calls)" = "$(printf '%s\n' "$@" | sort)" ] || fail "expected: $*"; }
      muse=muse-glimmer-1.5-30b-uncensored; video=qwen4-35b-a3b-vision; fast=qwen4-35b-a3b-fast

      # Looking changes nothing, and neither does a question nobody answers.
      begin serving:$muse serving:$video free
      run preview game-night || fail "preview"; [ ! -s calls ] || fail "a preview changed something"
      grep -q '^This stops Coding + video: Muse 30B on nardol 4090 and Video: Qwen4 35B on erelas 3090\.$' out || fail "does not say what stops"
      grep -q '^OpenCode moves to erelas 3090\.$' out || fail "does not say OpenCode moves"
      run ask game-night || true; [ ! -s calls ] || fail "acted without an answer"
      grep -q 'Game night.*This stops' asked || tr '\n' ' ' < asked | grep -q 'Game night.*This stops' || fail "the question does not say what stops"
      YES=1 run ask train-overnight && grep -q 'nardol-4090 free' calls || fail "a yes did nothing"
      # Something started training while the question was open: ask again.
      begin serving:$muse free free; cards training::recaps free free; mv cards meanwhile; cards serving:$muse free free; : > asked
      YES=1 run ask train-overnight || true; [ ! -s calls ] && [ "$(grep -c 'The cards changed meanwhile' asked)" = 1 ] || fail "acted on an old answer"
      begin serving:$muse serving:$video free
      ! run preview nope && ! run apply nope && [ ! -s calls ] || fail "accepted an unknown scene"

      run apply game-night || fail "could not apply"
      did "play nardol-4090 yes=" "seat erelas-3090 serve $muse quiet=1" "sync "
      grep -qx opencode_card=erelas-3090 $CFG || fail "OpenCode did not move"
      # What OpenCode asks through the shared address goes to the same card.
      [ "$(cat routed)" = "pin coding erelas-3090" ] || fail "the router was not told: $(cat routed)"
      # Already so: nothing is restarted.
      begin gaming serving:$muse free; echo opencode_card=erelas-3090 >> $CFG; run apply game-night || fail "again"; [ ! -s calls ] || fail "changed cards that were already right"

      # A model that does not load keeps OpenCode where it works.
      begin serving:$muse serving:$video free
      ! FAIL=erelas-3090 run apply game-night || fail "a failed card was called a success"
      grep -q 'erelas 3090: erelas-3090 is busy' out || fail "does not say which card failed"
      ! grep -q opencode_card $CFG && ! grep -q sync calls || fail "moved OpenCode to a card without a model"

      # Training, someone's job and a model being tried are left alone, and named.
      begin training::recaps job::pinseg trying::boards
      run apply train-overnight || fail "left alone is not a failure"; [ ! -s calls ] || fail "disturbed a busy card"
      grep -q '^Left alone: nardol 4090 is training recaps, erelas 3090 is busy with pinseg and edoras 3090 is trying boards\.$' out || fail "does not say what it left alone"
      run apply everything-serving || true; [ ! -s calls ] || fail "served over a busy card"
      ! grep -q opencode_card $CFG || fail "OpenCode moved to a card that was left alone"
      # Only Play goes over a training run, which saves, and the question says so.
      begin training::recaps free free; run preview game-night
      grep -q 'This stops recaps training on nardol 4090, which saves first' out || fail "does not warn about the training run"

      : > calls; run apply game-night || true; grep -qx "play nardol-4090 yes=1" calls || fail "asks twice about the training run"
      # A config that cannot follow: say so, and do not claim it moved.
      begin free serving:$muse free; ! NOMARK=1 run apply game-night || fail "OpenCode did not move, but that was a success"
      grep -q 'no marker for erelas-3090' out && ! grep -q opencode_card $CFG || fail "does not say why OpenCode stays"

      # A game ends only when a scene puts a model there, and it is named.
      begin gaming serving:$video serving:$fast; run preview everything-serving || true; grep -q 'This stops the game on nardol 4090\.' out || fail "does not say the game ends"
      run apply everything-serving || fail "ending a game"; did "seat nardol-4090 serve $muse quiet=1" "seat nardol-4090 end-game quiet=1"
      begin gaming free free; run apply train-overnight || true; [ ! -s calls ] || fail "emptying the cards touched a game"

      # Timed: only the cards it changed get an end, and only once they changed.
      begin serving:$muse serving:$video free; run apply train-overnight || fail "timed"
      did "seat nardol-4090 free quiet=1" "seat nardol-4090 keep 07:00 quiet=1" "seat erelas-3090 free quiet=1" "seat erelas-3090 keep 07:00 quiet=1"
      grep -q 'goes back to what it did before at 7 AM' out || fail "does not say when it ends"
      : > calls; ! FAIL=erelas-3090 run apply train-overnight || true; ! grep -q 'erelas-3090 keep' calls || fail "timed a change that did not happen"

      # Hosts that are off: nardol is woken for a model, the others are left.
      begin "" "" serving:$fast; run preview game-night || true; run apply game-night || true; grep -qx "play nardol-4090 yes=" calls || fail "answered for a training run nobody was told of"
      begin "" "" serving:$fast; run preview everything-serving || true; grep -q 'nardol 4090: Coding + video: Muse 30B (wakes it if it sleeps)' out && grep -q 'erelas 3090 does not answer' out || fail "hosts that are off"
      run apply train-overnight || true; did "seat edoras-3090 free quiet=1" "seat edoras-3090 keep 07:00 quiet=1"

      grep -q 'nardol 4090 does not answer' out || fail "called an unreachable card free"
      # Already free, but not until 7: only the end time moves.
      begin free unknown serving:$fast; jq '.seats."nardol-4090".until = 99' cards > c2; mv c2 cards; run apply train-overnight
      did "seat nardol-4090 keep 07:00 quiet=1" "seat edoras-3090 free quiet=1" "seat edoras-3090 keep 07:00 quiet=1"
      begin serving:$muse serving:$video serving:$fast; jq '.seats."nardol-4090".until = 99' cards > c2; mv c2 cards; run apply everything-serving
      did "seat nardol-4090 keep always quiet=1"
      # A training run waiting behind a game would get the card, not the model.
      begin gaming serving:$video serving:$fast; jq '.seats."nardol-4090".waiting = 1' cards > c2; mv c2 cards; run apply everything-serving || true; [ ! -s calls ] || fail "ended a game for a model that would not load"

      # A game on a card that has none, from a scene saved when it did.
      begin free free free; echo '{"old":{"name":"Old","cards":{"edoras-3090":"play"}}}' > .config/amon-din/scenes.json
      run apply old || true; [ ! -s calls ] && grep -q 'edoras 3090 has no games on it' out || fail "played on a card without games"; rm .config/amon-din/scenes.json

      # Save the cards as they are, use it, and forget it.
      begin serving:$fast training::recaps free; run save 'Mine | bash=x' || fail "could not save"
      id=$(jq -r 'keys[0]' .config/amon-din/scenes.json); [ "$(jq -r '.[].name' .config/amon-din/scenes.json)" = "Mine  bashx" ] || fail "the name could add menu parameters"
      jq -e --arg m $fast '.[].cards == {"nardol-4090": $m, "edoras-3090": "free", "edoras-a4000": "qwen3.5-9b-fp8-batch"}' .config/amon-din/scenes.json > /dev/null || fail "saved the wrong cards"
      cards serving:$muse free free; run apply "$id" || fail "could not use a saved scene"; did "seat nardol-4090 serve $fast quiet=1"
      # A model that has since left the menu is not asked for.
      sed -i "s/$fast/gone/" .config/amon-din/scenes.json; : > calls; run apply "$id" || true; [ ! -s calls ] && grep -q 'nardol 4090 no longer has gone' out || fail "asked for a model that is gone"
      run forget "$id" && [ "$(jq length .config/amon-din/scenes.json)" = 0 ] || fail "could not forget"
      echo broken > .config/amon-din/scenes.json; run list || fail "a broken file hides the scenes"
      # The Mac app asks itself, and passes on what was agreed to.
      begin serving:$muse serving:$video free; run preview game-night; seen=$(cat out); rc=0
      AGREED="something else" run apply game-night || rc=$?
      [ "$rc" = 3 ] && [ ! -s calls ] && [ "$(cat out)" = "$seen" ] || fail "did something nobody agreed to"
      AGREED=$seen run apply game-night || fail "refused what was agreed to"; [ -s calls ] || fail "did nothing"
      rm -f $CFG
      ! run opencode edoras-a4000 || fail "a card OpenCode cannot use counts as a success"
      ! grep -qs opencode_card $CFG || fail "OpenCode moved to a card it cannot use"
      touch $out
    ''
