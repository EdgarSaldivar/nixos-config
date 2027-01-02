# amon-din-scene: change several GPU cards in one go, after saying what stops.
#
#   amon-din-scene ask <scene>       preview in a dialog, then apply   (the menu)
#   amon-din-scene preview <scene>   the same text, and change nothing
#   amon-din-scene apply <scene>     without asking
#   amon-din-scene suggestion <reading>   the planner's, if it has one; its scene is "suggested"
#   amon-din-scene save | forget <scene> | list
#   amon-din-scene opencode <card>   the one card OpenCode uses, or `shared`
#
# It decides from the hosts' status over HTTP and changes cards only through
# amon-din-seat and amon-din, so a scene can do nothing that a click cannot, and
# each host still refuses what it would refuse a click.
{
  pkgs,
  lib,
  # { seats, labels, models, scenes, opencode, games, wakes }: see pkgs/amon-din.nix.
  data,
  cards,
  seat,
  play,
  sync,
  # Tells the router, which OpenCode can ask as well.
  route,
  # A check must never open a dialog on the Mac that runs it.
  osascript ? "/usr/bin/osascript",
}:
let
  dataFile = pkgs.writeText "amon-din-scenes.json" (builtins.toJSON data);
  plan = pkgs.writeText "amon-din-scene.jq" ''
    def wakes($id): any($d.seats[]; .id == $id and (.host as $h | $d.wakes | index($h)));
    def card($id): $d.seats[] | select(.id == $id) | "\(.host) \(.card)";
    def titled: if . == null or . == "" then "a model" else ($d.labels[.] // .) end;
    def joined: if length < 2 then join("") else (.[:-1] | join(", ")) + " and " + .[-1] end;
    # What one card would do: same, skip (with why), or a change (with what stops).
    def step($id; $want):
      ($cards.seats[$id]) as $r | ($r.mode) as $mode
      | {id: $id, want: $want, name: card($id)}
        + if $want != "free" and $want != "play" and ($d.models[$id] // [] | index($want) | not) then {skip: "no longer has \($want)"}
          elif $want == "play" and ($d.games | index($id) | not) then {skip: "has no games on it"}
          # No answer can also mean awake with Tailscale off here, so nothing is
          # taken for granted about it: Play then asks about training itself.
          elif $r == null and wakes($id) and $want != "free" then {change: true, wake: true}
          elif $r == null then {skip: "does not answer"}
          elif $mode == "unknown" then {skip: "cannot say what it is doing"}
          elif $mode == "trying" then {skip: "is trying \($r.name // "a model")"}
          elif $mode == "job" or $mode == "other" then {skip: "is busy with \($r.name // "another program")"}
          elif $want == "play" then
            if $mode == "gaming" then {same: true}
            elif $mode == "training" and $r.managed then {change: true, pauses: true, stops: "\($r.name) training on \(card($id)), which saves first and carries on after the game"}
            elif $mode == "training" then {skip: "is training \($r.name // "")"}
            elif $mode == "serving" or $mode == "loading" then {change: true, stops: "\($r.profile | titled) on \(card($id))"}
            else {change: true} end
          elif $mode == "training" then {skip: "is training \($r.name // "")"}
          elif $mode == "gaming" then (if $want == "free" then {skip: "has a game on"}
            elif ($r.waiting // 0) > 0 then {skip: "has a game on, and a training run waiting behind it"} else {change: true, game: true, stops: "the game on \(card($id))"} end)
          elif $want == "free" then (if $mode == "free" then {same: true} else {change: true, stops: "\($r.profile | titled) on \(card($id))"} end)
          elif ($mode == "serving" or $mode == "loading") and $r.profile == $want then {same: true}
          elif $mode == "serving" or $mode == "loading" then {change: true, stops: "\($r.profile | titled) on \(card($id))"}
          elif $mode == "free" or $mode == "failed" then {change: true}
          else {skip: "cannot say what it is doing"} end
      # Already so, but about to end: nothing restarts, only its end time moves.
      | if .same and $r.until then del(.same) + {change: true, extend: true} else . end;
    def clock: split(":") | (.[0] | tonumber) as $h | "\(if $h % 12 == 0 then 12 else $h % 12 end)\(if .[1] == "00" then "" else ":" + .[1] end) \(if $h < 12 then "AM" else "PM" end)";
    # What the planner on pelargir would do now (lib/gpu-needs.nix), as a scene.
    # Only names this Mac knows; the steps below judge each card as always. The
    # planner cannot know which card OpenCode is on, so that is settled here: it
    # leaves a card only when that one does not do the work any more.
    def known($id): any($d.seats[]; .id == $id);
    def suggested:
      ($cards.seats[$using]) as $u
      | [$cards.plan.now[]? | select(known(.seat) and known(.home)) | . as $x | $d.needs[.need] as $n | select($n)
          | .title = $n.title
          | .opencode = (if $using == "shared" or ($n.opencode | not) then null
              elif .back then (if $using == .seat then .home else null end)
              elif $u.mode == "serving" and ($n.met_by | index($u.profile // "")) then null
              else .seat end)
          | select((.already | not) or (.opencode and .opencode != $using))] as $now
      | {suggested: {
          name: (if $now == [] then "Suggested" else "Suggested: \([$now[] | if .back then "\(.title) back on \(card(.home))" else "\(.title) on \(card(.seat))" end] | joined)" end),
          cards: ([$now[] | select(.already | not) | {key: .seat, value: .model}] | from_entries),
          opencode: ([$now[].opencode // empty] | first)}};
    ($d.scenes + $saved + suggested)[$scene] as $s
    | if $s == null then error("no such scene") else . end
    | [$d.seats[].id as $id | $s.cards[$id] // empty | step($id; .)] as $steps
    # On the shared address OpenCode finds its card by itself.
    | {name: $s.name, until: $s.until, opencode: (if $using == "shared" then null else $s.opencode end), steps: $steps, changes: [$steps[] | select(.change)]}
    | .text = ([
        (if .changes == [] and .opencode and .opencode != $using then empty
         elif $scene == "suggested" and .steps == [] then "There is nothing to suggest any more."
         elif .changes == [] then "Nothing to change: the cards are already like this."
         else (.changes[] | "\(.name): \(if .want == "play" then "play" elif .want == "free" then "free" else (.want | titled) end)\(if .wake then " (wakes it if it sleeps)" elif .extend then ", as it is now" else "" end)") end),
        (if .until and .changes != [] then "Each goes back to what it did before at \(.until | clock)."
         elif any(.changes[]; .extend) then "Nothing changes back by itself any more." else empty end),
        (if .opencode and .opencode != $using and (.opencode as $o | any(.steps[]; .id == $o and .skip) | not) then "OpenCode moves to \(card(.opencode))." else empty end),
        ([.changes[] | .stops // empty] | if . == [] then empty else "\nThis stops \(joined)." end),
        ([$steps[] | select(.skip) | "\(.name) \(.skip)"] | if . == [] then empty else "\nLeft alone: \(joined)." end)
      ] | join("\n"))
  '';
in
pkgs.writeShellApplication {
  name = "amon-din-scene";
  passthru = { inherit data; };
  runtimeInputs = with pkgs; [
    coreutils
    gnugrep
    gnused
    jq
  ];
  # jq programs, in single quotes on purpose.
  excludeShellChecks = [ "SC2016" ];
  text = ''
    set -uo pipefail
    DIR="$HOME/.config/amon-din"; CFG=$DIR/config; SAVED=$DIR/scenes.json
    mkdir -p "$DIR"
    pref() { [ -f "$CFG" ] && sed -n "s/^$1=//p" "$CFG" | head -1 || true; }
    osa() { ${osascript} "$@" 2>/dev/null; }
    # Text goes in as arguments, never as part of the script.
    notify() { [ "$(pref notify)" = 0 ] || osa -e 'on run a' -e 'display notification (item 1 of a) with title "Amon Dîn"' -e 'end run' "$1" >/dev/null || true; }
    confirm() { osa -e 'on run a' -e 'display dialog (item 2 of a) with title (item 1 of a) buttons {"Cancel", item 3 of a} default button 2 cancel button 1' -e 'end run' "$@" >/dev/null; }
    saved() { jq -ce 'select(type == "object")' "$SAVED" 2>/dev/null || echo '{}'; }
    write_saved() { jq "$@" <<<"$(saved)" > "$SAVED.new" && mv "$SAVED.new" "$SAVED"; }
    using() { local u; u=$(pref opencode_card); echo "''${u:-nardol-4090}"; }
    status() { ${cards}/bin/amon-din-seats --json; }
    make_plan() {
      jq -n --slurpfile data ${dataFile} --argjson cards "$1" --argjson saved "$(saved)" --arg scene "$2" --arg using "$(using)" \
        '$data[0] as $d | '"$(cat ${plan})"
    }
    # 2 means it cannot move there; 1 means it will, once that card serves.
    use_for_opencode() {
      jq -ne --arg c "$1" --slurpfile d ${dataFile} '$d[0].opencode | index($c)' >/dev/null || { echo "OpenCode cannot use $1."; return 2; }
      OPENCODE_CARD=$1 ${sync}/bin/amon-din-opencode-sync --check 2>&1 || return 2
      if grep -qs '^opencode_card=' "$CFG"; then sed -i "s/^opencode_card=.*/opencode_card=$1/" "$CFG"; else printf 'opencode_card=%s\n' "$1" >> "$CFG"; fi
      # The same card for what it asks through the shared address.
      local why=""
      QUIET=1 ${route}/bin/amon-din-route pin coding "$([ "$1" = shared ] && echo auto || echo "$1")" >/dev/null 2>&1 || why="The shared address did not take it, so OpenCode's models there go where they did. "
      # Without an argument it asks the card what it serves, now.
      ${sync}/bin/amon-din-opencode-sync >/dev/null 2>&1 || { echo "''${why}OpenCode moves to $1 once it serves a model."; return 1; }
      [ -z "$why" ] || { echo "$why"; return 1; }
    }

    apply() {
      local p=$1 tmp failed="" n id want game pauses extend why
      tmp=$(mktemp -d)
      n=$(jq '.changes | length' <<<"$p")
      for i in $(seq 0 $((n - 1))); do
        id=$(jq -r ".changes[$i].id" <<<"$p"); want=$(jq -r ".changes[$i].want" <<<"$p"); game=$(jq -r ".changes[$i].game // false" <<<"$p")
        pauses=$(jq -r ".changes[$i].pauses // false" <<<"$p"); extend=$(jq -r ".changes[$i].extend // false" <<<"$p")
        (
          export QUIET=1
          if [ "$extend" = true ]; then ${seat}/bin/amon-din-seat "$id" keep "''${until:-always}"; exit; fi
          case "$want" in
            # Yes to its own question only when this scene's question had it.
            play) if [ "$pauses" = true ]; then export YES=1; fi; ${play}/bin/amon-din "$id" ;;
            free) ${seat}/bin/amon-din-seat "$id" free ;;
            *) ${seat}/bin/amon-din-seat "$id" serve "$want" && { [ "$game" = false ] || ${seat}/bin/amon-din-seat "$id" end-game; } ;;
          esac && { [ "$want" = play ] || [ -z "$until" ] || ${seat}/bin/amon-din-seat "$id" keep "$until"; }
        ) > "$tmp/$id" 2>&1 || : > "$tmp/$id.failed" &
      done
      wait
      for i in $(seq 0 $((n - 1))); do
        id=$(jq -r ".changes[$i].id" <<<"$p")
        sed "s/^/$id: /" "$tmp/$id"
        [ ! -e "$tmp/$id.failed" ] || failed="$failed$(jq -r ".changes[$i].name" <<<"$p"): $(tail -n 1 "$tmp/$id")"$'\n'
      done
      oc=$(jq -r '.opencode // empty' <<<"$p")
      if [ -n "$oc" ] && [ "$oc" != "$(using)" ]; then
        # Not to a card whose model did not load, or that was left alone.
        if [ -e "$tmp/$oc.failed" ] || jq -e --arg c "$oc" 'any(.steps[]; .id == $c and .skip)' <<<"$p" >/dev/null; then
          failed="''${failed}OpenCode stays where it was."
        else
          why=$(use_for_opencode "$oc") || failed="$failed$why"
        fi
      fi
      rm -rf "$tmp"
      if [ -n "$failed" ]; then
        printf '%s\n' "$failed" >&2
        [ -z "''${ASKED:-}" ] || osa -e 'on run a' -e 'display alert (item 1 of a) message (item 2 of a)' -e 'end run' "$name: not everything worked" "$failed" >/dev/null
        return 1
      fi
      notify "$name is on."
    }

    verb=''${1:-list}; scene=''${2:-}
    case "$verb" in
      ask | preview | apply)
        p=$(make_plan "$(status)" "$scene") || { echo "no such scene: $scene" >&2; exit 2; }
        name=$(jq -r .name <<<"$p"); text=$(jq -r .text <<<"$p"); until=$(jq -r '.until // empty' <<<"$p")
        printf '%s\n' "$text"
        [ "$verb" != preview ] || exit 0
        # Whoever asked the question elsewhere (the Mac app) passes what was
        # agreed to. Anything else is not done; the new text is the answer.
        [ "$verb" != apply ] || [ -z "''${AGREED:-}" ] || [ "$AGREED" = "$text" ] || exit 3
        if [ "$verb" = ask ]; then
          ASKED=1
          confirm "$name" "$text" "Apply" || exit 0
          # The dialog can sit there for hours. Ask the cards again, and if the
          # answer changed, show the new one rather than do something unseen.
          while p=$(make_plan "$(status)" "$scene") || exit 1; [ "$(jq -r .text <<<"$p")" != "$text" ]; do
            text=$(jq -r .text <<<"$p")
            confirm "$name" "The cards changed meanwhile. Now:"$'\n\n'"$text" "Apply" || exit 0
          done
          notify "Starting $name..."
        fi
        apply "$p" ;;
      # The planner's suggestion in one line, from a reading taken before, or
      # nothing when agreeing would change nothing.
      suggestion)
        p=$(make_plan "$(cat "$scene")" suggested 2>/dev/null) || exit 0
        jq -r --arg using "$(using)" 'select(.changes != [] or (.opencode and .opencode != $using)) | .name' <<<"$p" ;;
      save)
        name=''${2:-$(osa -e 'text returned of (display dialog "Save what every card is doing now as a scene. Cards that train or run a job are left out." default answer "" with title "Amon Dîn" buttons {"Cancel", "Save"} default button 2 cancel button 1)')} || exit 0
        name=$(tr -cd 'A-Za-z0-9 ._()-' <<<"$name" | sed 's/^ *//; s/ *$//' | cut -c1-40)
        id=saved-$(tr 'A-Z ' 'a-z-' <<<"$name" | tr -cd 'a-z0-9-')
        [ "$id" != saved- ] || { echo "a scene needs a name" >&2; exit 2; }
        made=$(jq -nc --argjson cards "$(status)" --arg name "$name" --arg using "$(using)" '
          {name: $name, opencode: (if $using == "shared" then null else $using end), cards: ($cards.seats | map_values(
            if .mode == "serving" or .mode == "loading" then .profile elif .mode == "gaming" then "play" elif .mode == "free" then "free" else empty end))}')
        [ "$(jq '.cards | length' <<<"$made")" -gt 0 ] || { notify "No card answered, so there is nothing to save."; exit 1; }
        write_saved --arg id "$id" --argjson made "$made" '.[$id] = $made' && notify "Saved $name." ;;
      forget) write_saved --arg id "$scene" 'del(.[$id])' ;;
      opencode)
        if why=$(use_for_opencode "$scene"); then notify "OpenCode now uses $([ "$scene" = shared ] && echo "any ready card" || echo "$scene")."; else printf '%s\n' "$why" >&2; notify "$why"; exit 1; fi ;;
      list) jq -n --slurpfile d ${dataFile} --argjson saved "$(saved)" '($d[0].scenes | map_values(. + {saved: false})) + ($saved | map_values(. + {saved: true}))' ;;
      *) echo "usage: amon-din-scene ask | preview | apply | forget <scene>, save, list, opencode <card>, suggestion <reading>" >&2; exit 2 ;;
    esac
  '';
}
