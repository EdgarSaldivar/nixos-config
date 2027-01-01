# amon-din-scene: change several GPU cards in one go, after saying what stops.
#
#   amon-din-scene ask <scene>       preview in a dialog, then apply   (the menu)
#   amon-din-scene preview <scene>   the same text, and change nothing
#   amon-din-scene apply <scene>     without asking
#   amon-din-scene save | forget <scene> | list
#   amon-din-scene opencode <card>   which card OpenCode talks to
#
# It decides from the hosts' status over HTTP and changes cards only through
# amon-din-seat and amon-din, so a scene can do nothing that a click cannot, and
# each host still refuses what it would refuse a click.
{
  pkgs,
  lib,
  # { seats, labels, models, scenes, opencode }: see pkgs/amon-din.nix.
  data,
  cards,
  seat,
  play,
  serve,
  sync,
  # A check must never open a dialog on the Mac that runs it.
  osascript ? "/usr/bin/osascript",
}:
let
  dataFile = pkgs.writeText "amon-din-scenes.json" (builtins.toJSON data);
  plan = pkgs.writeText "amon-din-scene.jq" ''
    def card($id): $d.seats[] | select(.id == $id) | "\(.host) \(.card)";
    def titled: if . == null or . == "" then "a model" else ($d.labels[.] // .) end;
    def joined: if length < 2 then join("") else (.[:-1] | join(", ")) + " and " + .[-1] end;
    # What one card would do: same, skip (with why), or a change (with what stops).
    def step($id; $want):
      ($cards.seats[$id]) as $r | ($r.mode) as $mode
      | {id: $id, want: $want, name: card($id)}
        + if $want != "free" and $want != "play" and ($d.models[$id] // [] | index($want) | not) then {skip: "no longer has \($want)"}
          elif $r == null and ($id | startswith("nardol")) then (if $want == "free" then {same: true} else {change: true, wake: true} end)
          elif $r == null then {skip: "does not answer"}
          elif $mode == "trying" then {skip: "is trying \($r.name // "a model")"}
          elif $mode == "job" or $mode == "other" then {skip: "is busy with \($r.name // "another program")"}
          elif $want == "play" then
            if $mode == "gaming" then {same: true}
            elif $mode == "training" and $r.managed then {change: true, stops: "\($r.name) training on \(card($id)), which saves first and carries on after the game"}
            elif $mode == "training" then {skip: "is training \($r.name // "")"}
            elif $mode == "serving" or $mode == "loading" then {change: true, stops: "\($r.profile | titled) on \(card($id))"}
            else {change: true} end
          elif $mode == "training" then {skip: "is training \($r.name // "")"}
          elif $mode == "gaming" then (if $want == "free" then {skip: "has a game on"} else {change: true, game: true, stops: "the game on \(card($id))"} end)
          elif $want == "free" then (if $mode == "free" then {same: true} else {change: true, stops: "\($r.profile | titled) on \(card($id))"} end)
          elif ($mode == "serving" or $mode == "loading") and $r.profile == $want then {same: true}
          elif $mode == "serving" or $mode == "loading" then {change: true, stops: "\($r.profile | titled) on \(card($id))"}
          elif $mode == "free" or $mode == "failed" then {change: true}
          else {skip: "cannot say what it is doing"} end;
    def clock: split(":") | (.[0] | tonumber) as $h | "\(if $h % 12 == 0 then 12 else $h % 12 end)\(if .[1] == "00" then "" else ":" + .[1] end) \(if $h < 12 then "AM" else "PM" end)";
    ($d.scenes + $saved)[$scene] as $s
    | if $s == null then error("no such scene") else . end
    | [$d.seats[].id as $id | $s.cards[$id] // empty | step($id; .)] as $steps
    | {name: $s.name, until: $s.until, opencode: $s.opencode, steps: $steps, changes: [$steps[] | select(.change)]}
    | .text = ([
        (if .changes == [] then "Nothing to change: the cards are already like this."
         else (.changes[] | "\(.name): \(if .want == "play" then "play" elif .want == "free" then "free" else (.want | titled) end)\(if .wake then " (wakes it)" else "" end)") end),
        (if .until and .changes != [] then "Each goes back to what it does now at \(.until | clock)." else empty end),
        (if .opencode and .opencode != $using then "OpenCode moves to \(card(.opencode))." else empty end),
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
    use_for_opencode() {
      jq -ne --arg c "$1" --slurpfile d ${dataFile} '$d[0].opencode | index($c)' >/dev/null || { echo "OpenCode cannot use $1" >&2; return 2; }
      if grep -qs '^opencode_card=' "$CFG"; then sed -i "s/^opencode_card=.*/opencode_card=$1/" "$CFG"; else printf 'opencode_card=%s\n' "$1" >> "$CFG"; fi
      # Without an argument it asks the card what it serves, now.
      ${sync}/bin/amon-din-opencode-sync
    }

    apply() {
      local p=$1 tmp failed="" n id want game
      tmp=$(mktemp -d)
      n=$(jq '.changes | length' <<<"$p")
      for i in $(seq 0 $((n - 1))); do
        id=$(jq -r ".changes[$i].id" <<<"$p"); want=$(jq -r ".changes[$i].want" <<<"$p"); game=$(jq -r ".changes[$i].game // false" <<<"$p")
        (
          export QUIET=1
          case "$want" in
            play) YES=1 ${play}/bin/amon-din ;;
            free) ${seat}/bin/amon-din-seat "$id" free ;;
            *) ${seat}/bin/amon-din-seat "$id" serve "$want" && { [ "$game" = false ] || ${serve}/bin/amon-din-serve; } ;;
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
          use_for_opencode "$oc" || failed="''${failed}OpenCode did not move yet; it follows once $oc serves a model."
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
        if [ "$verb" = ask ]; then
          ASKED=1
          confirm "$name" "$text" "Apply" || exit 0
          # The dialog can sit there for hours. Ask the cards again, and if the
          # answer changed, show the new one rather than do something unseen.
          now=$(make_plan "$(status)" "$scene") || exit 1
          if [ "$(jq -r .text <<<"$now")" != "$text" ]; then
            confirm "$name" "The cards changed meanwhile. Now:"$'\n\n'"$(jq -r .text <<<"$now")" "Apply" || exit 0
          fi
          p=$now
          notify "Starting $name..."
        fi
        apply "$p" ;;
      save)
        name=''${2:-$(osa -e 'text returned of (display dialog "Save what every card is doing now as a scene. Cards that train or run a job are left out." default answer "" with title "Amon Dîn" buttons {"Cancel", "Save"} default button 2 cancel button 1)')} || exit 0
        name=$(tr -cd 'A-Za-z0-9 ._()-' <<<"$name" | sed 's/^ *//; s/ *$//' | cut -c1-40)
        id=saved-$(tr 'A-Z ' 'a-z-' <<<"$name" | tr -cd 'a-z0-9-')
        [ "$id" != saved- ] || { echo "a scene needs a name" >&2; exit 2; }
        made=$(jq -nc --argjson cards "$(status)" --arg name "$name" --arg using "$(using)" '
          {name: $name, opencode: $using, cards: ($cards.seats | map_values(
            if .mode == "serving" or .mode == "loading" then .profile elif .mode == "gaming" then "play" elif .mode == "free" then "free" else empty end))}')
        [ "$(jq '.cards | length' <<<"$made")" -gt 0 ] || { notify "No card answered, so there is nothing to save."; exit 1; }
        write_saved --arg id "$id" --argjson made "$made" '.[$id] = $made' && notify "Saved $name." ;;
      forget) write_saved --arg id "$scene" 'del(.[$id])' ;;
      opencode)
        if use_for_opencode "$scene"; then notify "OpenCode now uses $scene."; else notify "OpenCode will use $scene once it serves a model."; fi ;;
      list) jq -n --slurpfile d ${dataFile} --argjson saved "$(saved)" '($d[0].scenes | map_values(. + {saved: false})) + ($saved | map_values(. + {saved: true}))' ;;
      *) echo "usage: amon-din-scene ask | preview | apply | forget <scene>, save, list, opencode <card>" >&2; exit 2 ;;
    esac
  '';
}
