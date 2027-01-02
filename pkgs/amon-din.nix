# Amon Dîn — wake nardol, prove its GPU is usable, play.
#
# ⛔ PACKAGED STANDALONE ON PURPOSE, not as a nix-darwin module.
#
# dol-amroth has nix-darwin installed but its last activation was 2025-04-05 on
# nixpkgs 24.11, while this flake targets 26.05. Delivering a menu bar icon by
# way of `darwin-rebuild switch` would drag a dormant seventeen-month-old system
# forward and switch on home-manager and the linux-builder as a side effect —
# far too much to happen because someone wanted a status glyph.
#
# So these are plain packages. `nix run`, `nix profile install`, or import the
# module. It also makes them shareable: nothing here assumes this fleet beyond
# the defaults, and every host-specific value is overridable at runtime.
{
  pkgs,
  lib ? pkgs.lib,
  # Overridable so someone else can point it at their own machine.
  relayHost ? "pelargir",
  sshUser ? "edgar",
  # The servable models, shared with hosts/nixos/nardol/inference.nix. Passed as
  # an argument rather than imported so a recipient of this package can point it
  # at their own list.
  profiles ? import ../lib/inference-profiles.nix,
  # Every GPU the menu shows, and how to reach and wake its machine, shared with
  # modules/nixos/fleet/gpu-seats.nix.
  gpuSeats ? import ../lib/gpu-seats.nix,
  # What the cards outside nardol can serve, shared with gpu-serve.nix.
  seatModels ? import ../lib/seat-models.nix,
  # Several cards changed in one click.
  scenes ? import ../lib/gpu-scenes.nix,
  # What the cards are for, shared with the planner on pelargir.
  needs ? import ../lib/gpu-needs.nix,
  # The apps that use the cards through the router on pelargir.
  apps ? import ../lib/gpu-apps.nix,
  # Overridable so the checks for the opencode sync and the card list can answer
  # every request. ⚠️ As a lexical binding it also wins over `with pkgs;` below, which
  # is the same package unless a check substitutes it.
  curl ? pkgs.curl,
}:
let
  # Which engine a model runs on, for its row in the menu. The A4000's model is
  # another module's unit, which its entry says by naming no `engine`.
  engineOf =
    m:
    let
      e = m.engine or m.shownEngine or "";
    in
    {
      basalt = "Basalt";
      ninfer = "NInfer";
      qengine = "QEngine";
      seppia = "Seppia";
      vllm = "vLLM";
    }
    .${e} or e;
  onEngine = m: lib.optionalString (engineOf m != "") " · ${engineOf m}";

  nardolIp = gpuSeats.hosts.nardol.address;
  # The card whose models are switched with nardol-model, from `profiles`. Any
  # other, in nardol too, has its list in lib/seat-models.nix.
  ofNardol = s: s.id == "nardol-4090";
  seatList = map (s: { inherit (s) id host card; }) gpuSeats.seats;
  # The cards with games, in menu order. Play without a card is the first.
  playing = lib.filter (s: s.games or false) gpuSeats.seats;
  labels = lib.mapAttrs (_: p: p.label) (
    lib.foldl' (all: s: all // s.models) profiles.profiles (lib.attrValues seatModels)
  );
  # Each card's default, for naming what a timed choice goes back to.
  defaults = {
    nardol-4090 = profiles.default;
  }
  // lib.mapAttrs (_: s: s.default) (lib.filterAttrs (_: s: s ? default) seatModels);

  # The cards OpenCode can use: nardol's, and any other with an address and a
  # model whose window holds an agent's work. Pin Collector's 16k reader is not one.
  forOpencode = lib.filter (
    s:
    ofNardol s
    || lib.any (m: m.maxModelLen or 0 >= 65536) (lib.attrValues (seatModels.${s.id}.models or { }))
  ) gpuSeats.seats;
  # The router's address for one app. OpenCode's is the choice "shared": its
  # requests then follow the models, and nothing here has to move it.
  routerUrl = "http://${apps.host}:${toString apps.port}";
  appUrl = id: "${routerUrl}/${id}/v1";
  # The cards that apps are sent to, which can be reserved.
  routed = lib.unique (lib.concatMap (a: a.cards) apps.apps);
  appList = map (a: {
    inherit (a) id title cards;
    address = appUrl a.id;
  }) apps.apps;
  # What OpenCode can ask the router for, and the shortest window behind it.
  codingChoices =
    let
      coding = lib.findFirst (a: a.id == "coding") { models = [ ]; } apps.apps;
      windows =
        m:
        lib.concatMap (
          s:
          let
            models = if ofNardol s then profiles.profiles else seatModels.${s.id}.models or { };
          in
          lib.optional (lib.elem s.id coding.cards && models ? ${m}) models.${m}.maxModelLen
        ) gpuSeats.seats;
      shortest = ms: lib.foldl' lib.min 262144 (lib.concatMap windows ms);
    in
    lib.optionals (coding.models != [ ]) (
      [
        {
          id = "coding";
          context = shortest coding.models;
        }
      ]
      ++ map (m: {
        id = "coding:${m}";
        context = shortest [ m ];
      }) coding.models
    );

  # Everything that does not change while the cards work, for the Mac app.
  catalog = pkgs.writeText "amon-din-catalog.json" (
    builtins.toJSON {
      inherit labels;
      opencode = map (s: s.id) forOpencode;
      apps = appList;
      cards = map (
        s:
        let
          default = if ofNardol s then profiles.default else seatModels.${s.id}.default or null;
          models = if ofNardol s then profiles.profiles else seatModels.${s.id}.models or { };
        in
        {
          inherit (s) id host card;
          games = s.games or false;
          wakes = gpuSeats.hosts.${s.host}.mac or null != null;
          note = seatModels.${s.id}.note or null;
          fallback = default;
          models = map (name: {
            inherit name;
            inherit (models.${name}) label summary;
            engine = engineOf models.${name};
          }) (lib.sort (a: _: a == default) (lib.attrNames models));
        }
      ) gpuSeats.seats;
    }
  );
  cardUrl = s: "http://${s.host}:${toString (seatModels.${s.id}.port or 8000)}";

  scene = import ./amon-din-scene.nix {
    inherit pkgs lib;
    data = {
      seats = seatList;
      inherit labels scenes;
      needs = lib.listToAttrs (
        map (
          n:
          lib.nameValuePair n.id {
            inherit (n) title;
            met_by = n.metBy;
            opencode = n.opencode or false;
          }
        ) needs.needs
      );
      models = {
        nardol-4090 = lib.attrNames profiles.profiles;
      }
      // lib.mapAttrs (_: s: lib.attrNames s.models) (lib.filterAttrs (_: s: s.models != { }) seatModels);
      opencode = map (s: s.id) forOpencode ++ [ "shared" ];
      games = map (s: s.id) playing;
      wakes = lib.attrNames (lib.filterAttrs (_: h: h ? mac) gpuSeats.hosts);
    };
    cards = amonDinSeats;
    seat = amonDinSeat;
    inherit play;
    sync = amonDinOpencodeSync;
    route = amonDinRoute;
  };

  # A wired relay, kept as redundancy rather than necessity.
  #
  # ⚠️ The obvious diagnosis here was wrong, and the wrong version is worth
  # recording. When nardol would not wake, a magic packet from this Mac over
  # Wi-Fi failed and the same packet from pelargir on the wired segment also
  # failed — but the Wi-Fi attempt came first, so "the AP is not forwarding
  # directed broadcasts onto the wired side" looked like the answer. It was not.
  # The cause was ErP Ready in firmware, which cuts PCIe standby power in S5, and
  # the machine was not listening on any path. Once that was disabled, a
  # Mac-direct broadcast over Wi-Fi woke it on the first try (measured
  # 2026-09-12).
  #
  # The relay stays because it is nearly free and covers a genuinely different
  # failure — a Mac on a segment or VLAN whose broadcasts really are not
  # forwarded. It is not load-bearing today.

  # ⛔ STATUS MUST NEVER USE SSH.
  #
  # The rule was written for nardol's idle loop, which blocked suspend on
  # `loginctl list-sessions`: a menu bar item that SSHed in every minute would
  # have held the machine awake forever. nardol no longer suspends itself, but
  # the rule stays. Status runs on every menu render and must never hang the
  # UI, and a login per minute is slower and noisier than one HTTP request.
  #
  # Wolf's Moonlight endpoint answers all of this over plain HTTP on 47989:
  #   <state>SUNSHINE_SERVER_FREE</state>  or  ..._BUSY
  #   <currentgame>0</currentgame>
  # No login session and no inhibitor. A ping cannot wake a suspended host
  # either — only a magic packet can — so polling is free in both directions.
  amonDinStatus = pkgs.writeShellApplication {
    name = "amon-din-status";
    runtimeInputs = with pkgs; [
      curl
      coreutils
    ];
    text = ''
      set -uo pipefail
      CFG="$HOME/.config/amon-din/config"
      HOST=''${NARDOL:-$( [ -f "$CFG" ] && sed -n "s/^host=//p" "$CFG" | head -1 || true )}
      HOST=''${HOST:-${nardolIp}}
      # Short timeouts: this runs on a menu render and must never hang the UI.
      if ! /sbin/ping -c1 -W 1200 "$HOST" >/dev/null 2>&1; then
        echo "asleep"; exit 0
      fi
      info=$(curl -s --max-time 3 "http://$HOST:47989/serverinfo?uuid=0" 2>/dev/null) || {
        echo "waking"; exit 0
      }
      case "$info" in
        *SUNSHINE_SERVER_BUSY*) echo "busy" ;;
        *SUNSHINE_SERVER_FREE*) echo "ready" ;;
        *)                      echo "waking" ;;
      esac
    '';
  };

  # Read-only controller integration for the local inference seat. Keep this a
  # standalone Amon Dîn package: dol-amroth intentionally does not activate the
  # nix-darwin configuration, and installing this package must not change that.
  nardolLocalSeatProbe = pkgs.callPackage ./nardol-local-seat-probe.nix { };

  # The card list: one menu row per GPU in lib/gpu-seats.nix, each with its
  # readings one level down.
  #
  # ⛔ HTTP ONLY, AND ONE UNREACHABLE HOST COSTS SECONDS, NOT THE MENU. The hosts
  # are asked at the same time with short timeouts, and one that does not answer
  # still gets its rows, saying so. Names come over the network, so anything
  # SwiftBar could read as a parameter ("|") is dropped before printing.
  amonDinSeats = pkgs.writeShellApplication {
    name = "amon-din-seats";
    runtimeInputs = [
      curl
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      set -uo pipefail
      if [ "''${1:-}" = --catalog ]; then cat ${catalog}; exit 0; fi
      # --json prints the reading itself; --from draws the menu from one taken before.
      tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
      if [ "''${1:-}" = --from ]; then
        got=$(cat "$2")
      else
      hosts=(${lib.escapeShellArgs (lib.unique (map (s: s.host) gpuSeats.seats))})
      for h in "''${hosts[@]}"; do
        curl -fsS --connect-timeout 2 --max-time 4 "http://$h:${toString gpuSeats.port}/seats" > "$tmp/$h" 2>/dev/null &
      done
      curl -fsS --connect-timeout 2 --max-time 4 "http://${needs.host}:${toString needs.port}/plan" > "$tmp/.plan" 2>/dev/null &
      curl -fsS --connect-timeout 2 --max-time 4 "${routerUrl}/apps" > "$tmp/.apps" 2>/dev/null &
      curl -fsS --connect-timeout 2 --max-time 4 "${routerUrl}/usage" > "$tmp/.usage" 2>/dev/null &
      wait
      got='{"seats":{},"history":[]}'
      for h in "''${hosts[@]}"; do
        next=$(jq -c --slurpfile r "$tmp/$h" '.seats += ($r[0].seats | map({key: .id, value: .}) | from_entries)
          | .history = ([.history[], ($r[0].history // [])[]] | sort_by(-.at) | .[:12])' <<<"$got" 2>/dev/null) && got=$next
      done
      # Which card each app would land on, told by the router the same way.
      next=$(jq -c --slurpfile a "$tmp/.apps" '
        .apps = [$a[0].apps[] | select(type == "object" and (.id | type) == "string" and (.state | type) == "string")
          | {id, state, card, model, pin} | select(all(.card, .model, .pin; . == null or type == "string"))]
        | .reserved = [$a[0].reserved // [] | .[] | strings]' <<<"$got" 2>/dev/null) && got=$next
      # Who used the cards, counted by the router. Numbers and plain names only.
      next=$(jq -c --slurpfile u "$tmp/.usage" '
        def plain: type == "string" and test("^[A-Za-z0-9._-]{1,80}$");
        def counts: with_entries(select((.key | plain) and (.value | type) == "number"));
        def span: {
          apps: [.apps[] | select((.id | plain) and (.title | type) == "string") | {id, title, card: (.card | if plain then . else null end)} + ({requests, failed, read, wrote, speed} | map_values(numbers))],
          cards: [.cards[] | select((.card | plain) and (.working | type) == "number") | {card, working, modes: (.modes | counts)}]};
        .usage = ($u[0] | {today: (.today | span), week: (.week | span), days: [.days[] | select(.day | plain) | {day, apps: (.apps | counts), cards: (.cards | counts)}]})' <<<"$got" 2>/dev/null) && got=$next
      # Without the planner everything else works the same, and so it does with one
      # of another version: an entry of a shape not known here is left out.
      next=$(jq -c --slurpfile p "$tmp/.plan" '
        def text($k): (.[$k] | type) == "string";
        def maybe($k): .[$k] == null or text($k);
        def entry: type == "object" and text("need") and text("title") and text("home") and maybe("cause") and maybe("seat") and maybe("model");
        .plan = ($p[0] | {
          now: [.now[] | select(entry and .seat and .model)],
          log: [.log[] | select(entry and (.at | type) == "number" and (.end | type) == "number")]})' <<<"$got" 2>/dev/null) && got=$next
      fi
      if [ "''${1:-}" = --json ]; then printf '%s\n' "$got"; exit 0; fi
      jq -rn --argjson got "$got" \
        --argjson seats ${lib.escapeShellArg (builtins.toJSON seatList)} \
        --argjson labels ${lib.escapeShellArg (builtins.toJSON labels)} \
        --argjson defaults ${lib.escapeShellArg (builtins.toJSON defaults)} \
        --arg act ${amonDinSeat}/bin/amon-din-seat \
        --arg route ${amonDinRoute}/bin/amon-din-route \
        --argjson routed ${lib.escapeShellArg (builtins.toJSON routed)} \
        --arg play ${play}/bin/amon-din \
        --argjson games ${lib.escapeShellArg (builtins.toJSON (map (s: s.id) playing))} \
        --argjson notes ${
          lib.escapeShellArg (
            builtins.toJSON (lib.mapAttrs (_: s: s.note) (lib.filterAttrs (_: s: s ? note) seatModels))
          )
        } \
        --argjson menus ${
          lib.escapeShellArg (
            builtins.toJSON (
              lib.mapAttrs (
                _: s:
                map (name: {
                  inherit name;
                  inherit (s.models.${name}) label summary;
                  on = onEngine s.models.${name};
                }) (lib.sort (a: _: a == s.default) (lib.attrNames s.models))
              ) (lib.filterAttrs (_: s: s.models != { }) seatModels)
            )
          )
        } '
        def clean: tostring | gsub("[^A-Za-z0-9 ._()-]"; "");
        def gb: . / 1024 * 10 | round / 10;
        def model: if . == null or . == "" then "a model" else ($labels[.] // clean) end;
        def named($what): if .name then "\($what) · \(.name | clean)" else $what end;
        def left: if . >= 5400 then "\(. / 3600 * 10 | round / 10) h" else "\([. / 60 | round, 1] | max) min" end;
        def progress: (if .percent != null then "  \(.percent | round)%" else "" end) + (if .left_s != null then ", \(.left_s | left) left" else "" end);
        def look:
          if . == null then ["No answer", "wifi.slash", "secondaryLabelColor"]
          elif .mode == "serving" then [(.profile | model), "brain.head.profile", "orange"]
          elif .mode == "loading" then ["Loading \(.profile | model)", "hourglass", "yellow"]
          elif .mode == "training" then [named("Training") + progress, "graduationcap.fill", "purple"]
          elif .mode == "trying" then [(if .loading then "Loading \(.name | clean) to try" else "Trying \(.name | clean)" end), "testtube.2", "purple"]
          elif .mode == "job" then [named("Job"), "hammer.fill", "blue"]
          elif .mode == "gaming" then ["Gaming", "gamecontroller.fill", "green"]
          elif .mode == "other" then [named("In use"), "app.dashed", "blue"]
          elif .mode == "failed" then ["\(.profile | model) stopped with an error", "exclamationmark.triangle.fill", "red"]
          elif .mode == "free" then ["Free", "circle.dashed", "secondaryLabelColor"]
          else ["Card not answering", "questionmark.circle", "red"] end;
        def named_choice: if . == "free" then "free" else model end;
        # What a timed choice would go back to; the same rule as in seatctl.
        def goes_back($id): (if .mode == "free" then "free" else .profile end) as $now
          | (.before // $defaults[$id]) | if . == $now then $defaults[$id] else . end | if . == $now then "free" else . end;
        def readings:
          [ (if .used_mib and .total_mib then "\(.used_mib | gb) of \(.total_mib | gb) GB" else empty end),
            (if .temp_c then "\(.temp_c | round) °C" else empty end),
            (if .watts and .limit_w then "\(.watts | round) of \(.limit_w | round) W" else empty end)
          ] | join(" · ");
        $seats[] as $s | $got.seats[$s.id] as $r | ($r | look) as [$text, $icon, $color]
        | (($got.reserved // []) | index($s.id) != null) as $reserved
        | "\($s.host) · \($s.card)   \($text)\(if $r.until and $r.mode != "gaming" then " until \($r.until | strflocaltime("%-I:%M %p"))" else "" end)\(if $reserved then " · reserved" else "" end) | sfimage=\($icon) sfcolor=\($color)",
          if $r == null then
            "--\($s.host) is off, Tailscale is not connected, or its status service is down | color=secondaryLabelColor size=11"
          else
            "--\($r | readings) | color=secondaryLabelColor size=11",
            (if $games | index($s.id) | not then empty
              elif $r.mode == "gaming" then "--End the game | bash=\($act) param1=\($s.id) param2=end-game terminal=false refresh=true sfimage=stop.fill"
              elif $r.managed or (["serving", "loading", "failed", "free"] | index($r.mode)) then "--Play | bash=\($play) param1=\($s.id) terminal=false refresh=true sfimage=gamecontroller"
              else empty end),
            (if $r.managed then "--Pause training (saves first) | bash=\($act) param1=\($s.id) param2=pause terminal=false refresh=true sfimage=pause.fill" else empty end),
            (if $r.paused then "--Carry on training · \($r.paused | clean) | bash=\($act) param1=\($s.id) param2=resume terminal=false refresh=true sfimage=play.fill" else empty end),
            (if $r.paused and $r.paused_why then "--It was paused because \($r.paused_why | clean) | color=secondaryLabelColor size=11" else empty end),
            (if $r.waiting then "--\($r.waiting | tonumber) waiting to train | color=secondaryLabelColor size=11" else empty end),
            # Only names seatctl accepts: a changed name would be another run.
            ([$r.ready // [] | .[] | tostring | select(test("^[A-Za-z0-9][A-Za-z0-9._-]{0,47}$"))]
              | if . == [] then empty else "--Train | sfimage=graduationcap",
                  (.[] | . as $run | "----\($run)\(if $r.failed // [] | index($run) then " (failed last time)" else "" end) | bash=\($act) param1=\($s.id) param2=train param3=\($run) terminal=false refresh=true")
                end),
            (if $r.mode == "trying" then "--Stop trying it | bash=\($act) param1=\($s.id) param2=untry terminal=false refresh=true sfimage=stop.fill" else empty end),
            ([$r.try // [] | .[] | tostring | select(test("^[A-Za-z0-9][A-Za-z0-9._-]{0,47}$"))]
              | if . == [] or $r.mode == "trying" then empty else "--Try a finished run | sfimage=testtube.2",
                  (.[] | "----\(.) | bash=\($act) param1=\($s.id) param2=try param3=\(.) terminal=false refresh=true")
                end),
            ($menus[$s.id] // empty | . as $models
              | if ["serving", "loading", "failed", "free"] | index($r.mode) then
                  ($models[] | "--\(.label)\(.on)\(if .name == $r.profile then " ✓" else "" end) | bash=\($act) param1=\($s.id) param2=serve param3=\(.name) terminal=false refresh=true tooltip=\"\(.summary)\""),
                  ($notes[$s.id] // empty | "--\(.) | color=secondaryLabelColor size=11")
                elif $r.mode == "trying" then "--Stop trying it to serve a model here | color=secondaryLabelColor size=11"
                elif $r.managed then "--Pause the training to serve a model here | color=secondaryLabelColor size=11"
                else "--Something else has this card, so it cannot serve now | color=secondaryLabelColor size=11" end),
            (if ($r.can_keep or $menus[$s.id]) and (["serving", "loading", "failed"] | index($r.mode)) then
              "--Free this card | bash=\($act) param1=\($s.id) param2=free terminal=false refresh=true sfimage=stop" else empty end),
            (if $r.can_keep and (["serving", "loading", "free"] | index($r.mode)) then
              ($r | goes_back($s.id) | named_choice) as $back
              | "--Keep it like this | sfimage=clock",
                "----Until you change it\(if $r.until then "" else " ✓" end) | bash=\($act) param1=\($s.id) param2=keep param3=always terminal=false refresh=true",
                (if $r.until then "----Until \($r.until | strflocaltime("%a %-I:%M %p")), then \($r.back | named_choice) ✓ | color=secondaryLabelColor" else empty end),
                (["2h", "For 2 hours"], ["8h", "For 8 hours"], ["07:00", "Until 7 AM"]
                  | "----\(.[1]), then \($back) | bash=\($act) param1=\($s.id) param2=keep param3=\(.[0]) terminal=false refresh=true")
              else empty end)
          end,
          # Of use for a machine that sleeps too: then no app wakes it.
          (if $got.apps == null or ($routed | index($s.id) | not) then empty else
            "--Keep apps off this card\(if $reserved then " ✓" else "" end) | bash=\($route) param1=reserve param2=\($s.id) param3=\(if $reserved then "off" else "on" end) terminal=false refresh=true sfimage=hand.raised tooltip=\"The shared address skips it, except for an app you set to use only this card\"" end)'
    '';
  };

  # Change what one card does, except starting a game (`play` below) and nardol's
  # own models (amon-din-model). SSH, because a person clicked; the card list
  # above never does.
  amonDinSeat = pkgs.writeShellApplication {
    name = "amon-din-seat";
    runtimeInputs = wakeInputs;
    text = ''
      set -euo pipefail
      seat="''${1:?usage: amon-din-seat <card> serve <model> | free | restore | keep <hours>h, HH:MM or always | train <run> | pause | resume | try <run> | untry | end-game}"; verb="''${2:?serve, free, restore, keep, train, pause, resume, try, untry or end-game}"; what="''${3:-}"
      case "$seat" in
      ${lib.concatMapStringsSep "\n" (s: "  ${s.id}) host=${s.host} ;;") (
        lib.filter (s: seatModels ? ${s.id} || s.games or false) gpuSeats.seats
      )}
        *) echo "no such card: $seat" >&2; exit 2 ;;
      esac
      case "$verb" in serve | free | restore | keep | train | pause | resume | try | untry | end-game) ;; *) echo "bad action" >&2; exit 2 ;; esac
      # It goes into a command line on the host.
      [[ "$what" =~ ^([A-Za-z0-9][A-Za-z0-9.:_-]{0,47})?$ ]] || { echo "bad name" >&2; exit 2; }
      ${wakeLib}
      wake "$host"
      notify "$seat: $verb $what..."
      if out=$(ssh_n "sudo seatctl $seat $verb $what" 2>&1); then
        notify "$out"
      else
        alert "Could not change $seat" "''${out//\"/}"; exit 1
      fi
    '';
  };

  # What the router on pelargir is told by hand: which card an app may use, and
  # which cards no app gets. It keeps both, for every device.
  amonDinRoute = pkgs.writeShellApplication {
    name = "amon-din-route";
    runtimeInputs = [
      curl
      pkgs.coreutils
      pkgs.gnused
      pkgs.jq
    ];
    text = ''
      set -uo pipefail
      usage() { echo "usage: amon-din-route pin <app> <card or auto> | reserve <card> on | reserve <card> off" >&2; exit 2; }
      what=''${1:-}; id=''${2:-}; to=''${3:-}
      [[ "$id" =~ ^[a-z0-9-]+$ && "$to" =~ ^[a-z0-9-]+$ ]] || usage
      case "$what:$to" in
        pin:auto) path="pin/$id?card="; said="$id uses any ready card." ;;
        pin:*) path="pin/$id?card=$to"; said="$id uses only $to." ;;
        reserve:on) path="reserve/$id?on=true"; said="Apps stay off $id." ;;
        reserve:off) path="reserve/$id?on=false"; said="Apps may use $id again." ;;
        *) usage ;;
      esac
      notify() {
        [ -z "''${QUIET:-}" ] && [ "$(sed -n 's/^notify=//p' "$HOME/.config/amon-din/config" 2>/dev/null)" != 0 ] || return 0
        /usr/bin/osascript -e 'on run a' -e 'display notification (item 1 of a) with title "Amon Dîn"' -e 'end run' "$1" >/dev/null 2>&1 || true
      }
      got=$(curl -sS --connect-timeout 3 --max-time 8 -X PUT "${routerUrl}/$path" 2>/dev/null) || true
      if jq -e '.error | not' <<<"''${got:-x}" >/dev/null 2>&1; then
        echo "$said"; notify "$said"
      else
        why=$(jq -r '.error.message // empty' <<<"$got" 2>/dev/null) || true
        why="Nothing changed: ''${why:-the shared address does not answer}."
        echo "$why" >&2; notify "$why"; exit 1
      fi
    '';
  };

  copyAddress = pkgs.writeShellScriptBin "amon-din-copy" ''
    printf %s "$1" | /usr/bin/pbcopy
    [ "$(sed -n 's/^notify=//p' "$HOME/.config/amon-din/config" 2>/dev/null)" = 0 ] || /usr/bin/osascript \
      -e 'on run a' -e 'display notification (item 1 of a) with title "Address copied"' -e 'end run' "$1" >/dev/null
  '';

  # This Mac's own model, for opencode subagents. See pkgs/amon-din-local.nix.
  localSeat = import ./amon-din-local.nix { inherit pkgs lib; };
  localCtl = "${localSeat.amon-din-local}/bin/amon-din-local";
  # Everything a limit in OpenCode's config can come from.
  profilesHash = builtins.hashString "sha256" (
    builtins.toJSON [
      profiles
      seatModels
      apps
    ]
  );

  # Keep opencode's context limit for nardol equal to what nardol is serving.
  #
  # ⛔ OPENCODE CANNOT LEARN THIS BY ITSELF. NInfer uses distinct model IDs.
  # Other engines use "default". OpenCode 2.0 neither reads max_model_len from a custom
  # provider's /v1/models (a model without "limit" gets a built-in 200000) nor
  # discovers ik_llama (its vLLM discovery keeps only cards owned by "vllm";
  # ik's say "llamacpp"). Measured 2026-10-11. A limit above the served window
  # fails at depth (vLLM rejects prompt + max_tokens past it); one below
  # compacts early: 37888 against a 147456 model left ~13k usable after the
  # system prompt and the 16k output reserve.
  #
  # So this rewrites the number and served model ID in opencode's config and
  # reloads opencode. Only lines carrying `amon-din:nardol-context`,
  # `amon-din:nardol-output`, `amon-din:nardol-model` or `amon-din:nardol-input` are touched, so the rest of a hand-edited JSONC
  # file is left alone. The model marker is independent: older context-only
  # configs continue to work without requiring a modelID entry.
  #
  # ⛔ ONE REQUEST PER CHANGE, NEVER PER POLL. The menu calls this every minute
  # with the profile the lease reports serving; it returns before touching
  # nardol unless that profile, the shipped profiles or marked settings changed. Old stamps
  # containing only a name are stale. /v1/models is on the inference port, and
  # per-minute traffic there is what the status design keeps off it. The stamp
  # is written only after a successful sync, so a failed one retries next poll.
  amonDinOpencodeSync = pkgs.writeShellApplication {
    name = "amon-din-opencode-sync";
    runtimeInputs = [
      curl
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.gnused
      pkgs.jq
    ];
    text = ''
      set -uo pipefail
      CFG="$HOME/.config/amon-din/config"
      pref() { [ -f "$CFG" ] && sed -n "s/^$1=//p" "$CFG" | head -1 || true; }
      HOST=''${NARDOL:-$(pref host)}; HOST=''${HOST:-${nardolIp}}
      # The card OpenCode uses ("OpenCode" in the menu), and its address.
      CARD=''${OPENCODE_CARD:-$(pref opencode_card)}; CARD=''${CARD:-nardol-4090}
      case "$CARD" in
      ${lib.concatMapStringsSep "\n" (
        s: "  ${s.id}) url=${cardUrl s}/v1; ask=${if ofNardol s then "http://$HOST:8000" else cardUrl s} ;;"
      ) forOpencode}
        shared) url=${appUrl "coding"}; ask=''${url%/v1} ;;
        *) echo "amon-din-opencode-sync: OpenCode cannot use '$CARD'" >&2; exit 1 ;;
      esac
      OC=''${OPENCODE_CONFIG_FILE:-$(pref opencode_config)}
      OC=''${OC:-$HOME/.config/opencode/opencode.jsonc}
      STAMP="$HOME/.config/amon-din/opencode-synced"
      CONTEXT_MARK='amon-din:nardol-context'
      OUTPUT_MARK='amon-din:nardol-output'
      MODEL_MARK='amon-din:nardol-model'
      INPUT_MARK='amon-din:nardol-input'
      URL_MARK='amon-din:nardol-url'
      # A model that OpenCode asks the router for. Its window is known here.
      APP_MARK='amon-din:app'
      # The profile that card reports serving. Without one, sync unconditionally.
      profile=''${1:-}
      sync_identity() {
        # Hash the marked settings after an edit too, so our own rewrite
        # does not cause a second request on the next menu refresh.
        local digest
        digest=$(grep -e "$CONTEXT_MARK" -e "$OUTPUT_MARK" -e "$MODEL_MARK" -e "$INPUT_MARK" -e "$URL_MARK" -e "$APP_MARK" "$OC" | sha256sum)
        printf '%s' "$profile:${profilesHash}:$CARD:$digest"
      }

      [ -f "$OC" ] || exit 0
      grep -q -e "$CONTEXT_MARK" -e "$OUTPUT_MARK" -e "$MODEL_MARK" -e "$INPUT_MARK" -e "$URL_MARK" "$OC" || exit 0
      if [ -n "$profile" ] && [ "$(cat "$STAMP" 2>/dev/null || true)" = "$(sync_identity)" ]; then
        exit 0
      fi

      # The other cards' settings must not reach a config that still asks nardol.
      if ! grep -q "$URL_MARK" "$OC"; then
        if [ "$CARD" != nardol-4090 ]; then
          echo "OpenCode stays on nardol: its config has no $URL_MARK beside nardol's baseURL." >&2
          exit 1
        fi
      elif grep "$URL_MARK" "$OC" | grep -Ev '"baseURL":[[:space:]]*"[^"]*"' >/dev/null; then
        echo "amon-din-opencode-sync: place the url marker beside its baseURL" >&2
        exit 1
      fi
      [ "$profile" != --check ] || exit 0
      reload() {
        # Only a running service has a config to reload; never start one.
        pgrep -f 'opencode serve --service' >/dev/null || return 0
        local oc
        oc=$(PATH="$PATH:/opt/homebrew/bin:/usr/local/bin" command -v opencode || true)
        [ -z "$oc" ] || "$oc" reload >/dev/null 2>&1 || true
      }
      # These do not depend on what any card serves now.
      apps=(${
        lib.concatMapStringsSep " " (
          c:
          "-e "
          + lib.escapeShellArg ''/amon-din:app ${c.id}$/ s/("context":[[:space:]]*)[0-9]+/\1${toString c.context}/''
        ) codingChoices
      })
      if [ "$(sed -E "''${apps[@]}" "$OC" | sha256sum)" != "$(sha256sum < "$OC")" ]; then
        sed -i -E "''${apps[@]}" "$OC"
        reload
      fi
      models=$(curl -fs --max-time 5 "$ask/v1/models" 2>/dev/null || true)
      printf '%s' "$models" | jq -e '.data[0] | type == "object"' >/dev/null || exit 1
      # A misplaced marker must not advance the stamp after a no-op edit.
      if grep "$CONTEXT_MARK" "$OC" | grep -Ev '"context":[[:space:]]*[0-9]+' >/dev/null ||
         grep "$OUTPUT_MARK" "$OC" | grep -Ev '"output":[[:space:]]*[0-9]+' >/dev/null ||
         grep "$OUTPUT_MARK" "$OC" | grep -Fv "$CONTEXT_MARK" >/dev/null ||
         grep "$INPUT_MARK" "$OC" | grep -Ev '"input":[[:space:]]*\[[^]]*\]' >/dev/null; then
        echo "amon-din-opencode-sync: place each marker beside its value" >&2
        exit 1
      fi
      contextChanged=0
      outputChanged=0
      modelChanged=0
      inputChanged=0
      if grep -q "$CONTEXT_MARK" "$OC"; then
        ctx=$(printf '%s' "$models" | jq -r '.data[0] | .max_model_len // .context_length // empty' 2>/dev/null || true)
        if ! [[ "$ctx" =~ ^[0-9]+$ ]] || [ "$ctx" -lt 8192 ]; then
          echo "amon-din-opencode-sync: nardol reported no usable context ('$ctx'); left as is" >&2
          exit 1
        fi
        cur=$(grep "$CONTEXT_MARK" "$OC" | sed -nE 's/.*"context":[[:space:]]*([0-9]+).*/\1/p' | sort -u | tr '\n' ' ')
        if [ "$cur" != "$ctx " ]; then
          contextChanged=1
        fi
      fi
      if grep -q "$OUTPUT_MARK" "$OC"; then
        # OpenCode's established reserve is 16k.  Two long-context profiles
        # can use 32k, but never reserve more than half the served window.
        output=16384
        outputModel=$(printf '%s' "$models" | jq -r '.data[0].id // empty' 2>/dev/null || true)
        if [ "$ctx" = 262144 ] && { [ "$outputModel" = muse-glimmer-1.5 ] || [ "$outputModel" = qwen4-35b-a3b ] || [ "$outputModel" = coding ]; }; then
          output=32768
        fi
        halfContext=$((ctx / 2))
        if [ "$output" -gt "$halfContext" ]; then
          output=$halfContext
        fi
        curOutput=$(grep "$OUTPUT_MARK" "$OC" | sed -nE 's/.*"output":[[:space:]]*([0-9]+).*/\1/p' | sort -u | tr '\n' ' ')
        if [ "$curOutput" != "$output " ]; then
          outputChanged=1
        fi
      fi
      if grep -q "$MODEL_MARK" "$OC"; then
        markedModels=$(grep -c "$MODEL_MARK" "$OC")
        modelFields=$(grep "$MODEL_MARK" "$OC" | sed -nE 's/.*"modelID":[[:space:]]*"([^"]*)".*/\1/p' | wc -l | tr -d ' ')
        if [ "$modelFields" != "$markedModels" ]; then
          echo "amon-din-opencode-sync: every nardol model marker must share a modelID line; left as is" >&2
          exit 1
        fi
        model=$(printf '%s' "$models" | jq -r '.data[0].id // empty' 2>/dev/null || true)
        # This value is interpolated into sed below. Restrict it to OpenCode's
        # ordinary model-ID alphabet so malformed server output cannot rewrite
        # another part of a JSONC file.
        if ! [[ "$model" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]*$ ]]; then
          echo "amon-din-opencode-sync: nardol reported no safe model ID ('$model'); left as is" >&2
          exit 1
        fi
        modelCur=$(grep "$MODEL_MARK" "$OC" | sed -nE 's/.*"modelID":[[:space:]]*"([^"]*)".*/\1/p' | sort -u | tr '\n' ' ')
        if [ "$modelCur" != "$model " ]; then
          modelChanged=1
        fi
      fi
      # NInfer publishes vision support. Preserve the existing image capability
      # on older engines that omit modalities.
      if grep -q "$INPUT_MARK" "$OC"; then
        inputs='["text", "image"]'
        if printf '%s' "$models" | jq -e '.data[0].modalities.vision == false' >/dev/null; then
          inputs='["text"]'
        fi
        if grep "$INPUT_MARK" "$OC" | grep -Fv "\"input\": $inputs" >/dev/null; then
          inputChanged=1
        fi
      fi
      # Validate every requested value before changing either field. A bad
      # model ID must not leave a context-only partial update behind.
      edits=()
      if [ "$contextChanged" = 1 ]; then
        edits+=(-e "/$CONTEXT_MARK/ s/(\"context\":[[:space:]]*)[0-9]+/\1$ctx/")
      fi
      if [ "$outputChanged" = 1 ]; then
        edits+=(-e "/$OUTPUT_MARK/ s/(\"output\":[[:space:]]*)[0-9]+/\1$output/")
      fi
      if [ "$modelChanged" = 1 ]; then
        edits+=(-e "/$MODEL_MARK/ s/(\"modelID\":[[:space:]]*)\"[^\"]*\"/\1\"$model\"/")
      fi
      if [ "$inputChanged" = 1 ]; then
        edits+=(-e "/$INPUT_MARK/ s/\"input\":[[:space:]]*\[[^]]*\]/\"input\": $inputs/")
      fi
      if grep "$URL_MARK" "$OC" | grep -Fv "\"baseURL\": \"$url\"" >/dev/null; then
        edits+=(-e "/$URL_MARK/ s|(\"baseURL\":[[:space:]]*)\"[^\"]*\"|\1\"$url\"|")
      fi
      if [ "''${#edits[@]}" -gt 0 ]; then
        sed -i -E "''${edits[@]}" "$OC"
        reload
        echo "opencode: nardol config synchronized"
        if [ "$(pref notify)" != 0 ]; then
          /usr/bin/osascript -e "display notification \"Now on $CARD''${profile:+ ($profile)}\" with title \"OpenCode\"" >/dev/null 2>&1 || true
        fi
      fi
      [ -z "$profile" ] || { mkdir -p "$(dirname "$STAMP")"; printf '%s\n' "$(sync_identity)" > "$STAMP"; }
    '';
  };

  # Shell shared by every action that goes to a machine by SSH: where it is, and
  # waking it first when it can sleep (`hosts` in lib/gpu-seats.nix). One copy, so
  # a wake fix lands everywhere.
  #
  # Precedence for nardol: environment (scripting) > config file (the UI) >
  # build-time default.
  wakeLib = ''
    CFG="$HOME/.config/amon-din/config"
    pref() { [ -f "$CFG" ] && sed -n "s/^$1=//p" "$CFG" | head -1 || true; }
    RELAY=''${RELAY:-$(pref relay)};  RELAY=''${RELAY:-${relayHost}}
    # S3 resume measured at 6-10s; S5 cold boot including Tang unlock at 58s.
    # 180 leaves headroom for a cold boot that also fscks or waits on DHCP.
    DEADLINE=''${DEADLINE:-180}
    say() { printf '%s\n' "$*" >&2; }
    notify() { /usr/bin/osascript -e "display notification \"$1\" with title \"Amon Dîn\"" >/dev/null 2>&1 || true; }
    alert() { /usr/bin/osascript -e "display alert \"$1\" message \"$2\"" >/dev/null 2>&1 || true; }
    # A scene and the Mac app say how it went themselves.
    if [ -n "''${QUIET:-}" ]; then
      notify() { echo "$1"; }
      alert() { echo "$1: $2" >&2; }
    fi
    # Where a machine answers, and the address that wakes it, if anything does.
    reach() {
      ADDR=$1 WAKES=
      case "$1" in
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        host: h: "    ${host}) ADDR=${h.address or host} WAKES=${h.mac or ""} ;;"
      ) gpuSeats.hosts
    )}
      esac
      if [ "$1" = nardol ]; then
        local a
        a=''${NARDOL:-$(pref host)}; ADDR=''${a:-$ADDR}
        a=''${MAC:-$(pref mac)}; WAKES=''${a:-$WAKES}
      fi
    }
    ssh_n() { ssh -o ConnectTimeout=6 -o BatchMode=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=4 -o StrictHostKeyChecking=accept-new "${sshUser}@$ADDR" "$@"; }
    # Returns at once for a machine that nothing wakes: what follows says if it is off.
    wake() {
      reach "$1"
      [ -n "$WAKES" ] || return 0
      ssh_n true 2>/dev/null && return 0
      say "waking $1..."; notify "Waking $1..."
      wakeonlan "$WAKES" >/dev/null 2>&1 || true
      wakeonlan -i 10.0.0.255 "$WAKES" >/dev/null 2>&1 || true
      # ⚠️ BACKGROUNDED DELIBERATELY. Measured 2026-09-12: running this inline
      # turned a 6s wake into 25s of wall time, because resolving wakeonlan on
      # the relay is slow. Redundancy must not sit on the critical path of the
      # thing it is backing up; the poll below is what decides success.
      ( ssh -o ConnectTimeout=6 -o BatchMode=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=4 "$RELAY" \
          "wakeonlan $WAKES >/dev/null 2>&1 || nix run --quiet nixpkgs#wakeonlan -- $WAKES >/dev/null 2>&1" \
          >/dev/null 2>&1 || true ) &
      local start
      start=$(date +%s)
      until ssh_n true 2>/dev/null; do
        if [ $(( $(date +%s) - start )) -ge "$DEADLINE" ]; then
          # Powered off, wake-on-LAN also needs ErP Ready disabled in the
          # firmware (hosts/nixos/nardol/default.nix).
          alert "$1 did not wake" "No answer within ''${DEADLINE}s."; return 1
        fi
        sleep 2
      done
    }
  '';
  wakeInputs = with pkgs; [
    openssh
    wakeonlan
    coreutils
    gnused
  ];

  # Wake Nardol and deliberately hand the GPU back to inference. This is the
  # operator override: the host command stops gaming even when a stream is live.
  amonDinServe = pkgs.writeShellApplication {
    name = "amon-din-serve";
    runtimeInputs = wakeInputs;
    text = ''
      set -euo pipefail
      ${wakeLib}
      wake nardol
      say "preparing inference..."
      if out=$(ssh_n 'sudo nardol-model serve' 2>&1); then
        notify "$out"
      else
        alert "Could not serve inference" "$out"; exit 1
      fi
    '';
  };

  # Play on a card with games: wake its machine if it sleeps, ask before a
  # training run has to stop, and let the machine do the rest (`seatctl <card>
  # play`, modules/nixos/fleet/gpu-serve.nix).
  play = pkgs.writeShellApplication {
    name = "amon-din";
    runtimeInputs = wakeInputs;
    text = ''
      set -euo pipefail
      card=${lib.escapeShellArg (lib.head (playing ++ [ { id = ""; } ])).id}
      for a in "$@"; do
        case "$a" in
          serve) exec ${amonDinServe}/bin/amon-din-serve ;;
          --no-launch) LAUNCH=0 ;;
          *) card=$a ;;
        esac
      done
      case "$card" in
      ${lib.concatMapStringsSep "\n" (s: "  ${s.id}) host=${s.host} ;;") playing}
        *) echo "usage: amon-din [<card>] [--no-launch]; cards with games: ${
          lib.concatMapStringsSep " " (s: s.id) playing
        }" >&2; exit 2 ;;
      esac
      ${wakeLib}
      LAUNCH=''${LAUNCH:-$(pref launch_moonlight)}

      wake "$host" || exit 1
      # A training run is hours of work, so ask. It saves before the game, and
      # carries on when gaming mode ends. YES=1 skips the question.
      run=$(ssh_n "sudo seatctl $card training-now" 2>/dev/null || true)
      run=$(printf '%s' "$run" | tr -cd 'A-Za-z0-9._-')
      if [ -n "$run" ]; then
        if [ "''${YES:-0}" != 1 ] && ! /usr/bin/osascript -e "display dialog \"$run is training on $card. Save it and play? It carries on when you end gaming mode.\" with title \"Amon Dîn\" buttons {\"Cancel\", \"Save and play\"} default button 2 cancel button 1" >/dev/null 2>&1; then
          say "$run keeps training; not starting a game."
          exit 0
        fi
        say "saving $run (up to 15 minutes)..."
      fi
      say "getting $card ready..."
      if ! out=$(ssh_n "sudo seatctl $card play" 2>&1); then
        say "$out"
        out=$(tail -n 1 <<<"$out")
        alert "No game on $card" "''${out//[\"\\]/}"
        exit 1
      fi
      say "$out"
      if [ "''${LAUNCH:-1}" = 1 ]; then
        open -a Moonlight 2>/dev/null || say "  (Moonlight not installed; launch your client manually)"
      fi
    '';
  };

  # The menu bar item, as a SwiftBar plugin.
  #
  # SwiftBar re-runs this script on its refresh interval and renders whatever it
  # prints: the first block is the title, everything after "---" is the menu.
  #
  # ⛔ ONE SOURCE OF TRUTH, OVER HTTP. Everything shown comes from nardol-lease's
  # /status (via nardol-local-seat-probe): what is ACTUALLY serving, whether it
  # is loading, gaming, busy or down, and whether the unit hit its restart
  # limit. Polling must never use SSH (see amonDinStatus above). Actions
  # (clicks) may SSH; status may not.
  #
  # Redesigned 2026-10-08: the old menu ticked the model this Mac last chose,
  # showed only gaming state, and buried the model picker under Preferences.
  amonDinPlugin = pkgs.writeShellApplication {
    name = "amondin.1m.sh";
    runtimeInputs = with pkgs; [
      coreutils
      gnused
      jq
      nardolLocalSeatProbe
    ];
    text = ''
      set -uo pipefail
      CFG="$HOME/.config/amon-din/config"
      mkdir -p "$(dirname "$CFG")"
      [ -f "$CFG" ] || printf 'launch_moonlight=1\nnotify=1\npoll=1\nmodel=${profiles.default}\n' > "$CFG"
      get() { sed -n "s/^$1=//p" "$CFG" | head -1; }
      SELF="${placeholder "out"}/bin/amondin.1m.sh"
      HOST=$(get host); HOST=''${HOST:-${nardolIp}}

      case "''${1:-}" in
        # ⚠️ GNU sed, not BSD: runtimeInputs supplies gnused, so plain -i.
        toggle) k="$2"; v=$(get "$k"); n=$([ "$v" = "1" ] && echo 0 || echo 1)
                sed -i "s/^$k=.*/$k=$n/" "$CFG"; exit 0 ;;
      esac

      if [ "$(get poll)" = "1" ]; then
        # Every card, asked while nardol's own status is being read.
        cards=$(mktemp); trap 'rm -f "$cards"' EXIT
        ${amonDinSeats}/bin/amon-din-seats --json > "$cards" 2>/dev/null &
        cardsPid=$!
        st=$(nardol-local-seat-probe "http://$HOST:8002/status")
      else
        st='{"state":"off"}'
      fi
      field() { printf '%s' "$st" | jq -r "$1 // empty" 2>/dev/null; }
      state=$(field .state); detail=$(field .detail)
      serving=$(field .serving_profile); saved=$(field .model_profile)
      since=$(field .since_seconds); limited=$(field .restart_limited)
      # Lease not answering yet while the host boots reads as "degraded"; it is
      # really still waking.
      case "$detail" in *refused*) state=waking ;; esac

      label() {
        case "$1" in
      ${lib.concatStringsSep "\n" (
        lib.mapAttrsToList (name: p: ''${name}) echo "${p.label}" ;;'') profiles.profiles
      )}
          "") echo "nothing" ;;
          *) echo "$1" ;;
        esac
      }
      ago() { [ -n "$1" ] && printf '%dm %02ds' $(( $1 / 60 )) $(( $1 % 60 )); }

      # A lease older than the serving file reports only the saved choice;
      # show that rather than "nothing" while it is up.
      if [ -z "$serving" ] && { [ "$state" = ready ] || [ "$state" = busy ]; }; then
        serving="$saved"
      fi
      # The checkmark: what is serving; mid-switch, what is loading; asleep, the
      # last choice made from this Mac (nardol cannot be asked without waking).
      current="$serving"
      [ "$state" = loading ] && current="$saved"
      [ -z "$current" ] && current=$(get model)

      # Keep opencode's nardol context equal to what is serving (see
      # amonDinOpencodeSync). Detached and silent so the menu never waits on
      # it; it touches nardol only when the serving profile changed.
      oc=$(get opencode_card); oc=''${oc:-nardol-4090}
      if [ "$oc" = nardol-4090 ] && [ -n "$serving" ] && { [ "$state" = ready ] || [ "$state" = busy ]; }; then
        ( ${amonDinOpencodeSync}/bin/amon-din-opencode-sync "$serving" >/dev/null 2>&1 & )
      fi

      case "$state" in
        ready)    echo ":brain.head.profile: | sfcolor=orange" ;;
        busy)     echo ":brain.head.profile: | sfcolor=green" ;;
        loading)  echo ":hourglass: | sfcolor=yellow" ;;
        gaming)   echo ":gamecontroller.fill: | sfcolor=green" ;;
        training) echo ":graduationcap.fill: | sfcolor=purple" ;;
        waking)   echo ":sunrise: | sfcolor=yellow" ;;
        asleep)   echo ":moon.zzz: | sfcolor=secondaryLabelColor" ;;
        free)     echo ":circle.dashed: | sfcolor=secondaryLabelColor" ;;
        degraded) echo ":exclamationmark.triangle.fill: | sfcolor=red" ;;
        *)        echo ":questionmark.circle: | sfcolor=secondaryLabelColor" ;;
      esac
      echo "---"
      if [ -n "''${cardsPid:-}" ]; then
        wait "$cardsPid" || true
        ${amonDinSeats}/bin/amon-din-seats --from "$cards"
        echo "---"
        ocServes=$(jq -r --arg c "$oc" '.seats[$c] | select(.mode == "serving") | .profile // empty' "$cards" 2>/dev/null || true)
        if [ "$oc" != nardol-4090 ] && [[ "$ocServes" =~ ^[A-Za-z0-9._-]+$ ]]; then
          ( ${amonDinOpencodeSync}/bin/amon-din-opencode-sync "$ocServes" >/dev/null 2>&1 & )
        fi
        # Its stamp makes this one request per change of the shipped models.
        if [ "$oc" = shared ]; then
          ( ${amonDinOpencodeSync}/bin/amon-din-opencode-sync shared >/dev/null 2>&1 & )
        fi
        # Say once when a model stops with an error, not at every refresh.
        failed=$(jq -r '.seats | to_entries[] | select(.value.mode == "failed") | .key' "$cards" 2>/dev/null | tr '\n' ' ')
        was=$(get failed)
        for c in $failed; do
          case " $was " in
            *" $c "*) ;;
            *) [ "$(get notify)" != 1 ] || /usr/bin/osascript -e "display notification \"The model on $c stopped with an error\" with title \"Amon Dîn\"" >/dev/null 2>&1 || true ;;
          esac
        done
        # A card that did not answer keeps what was known about it.
        for c in $was; do
          jq -e --arg c "$c" '.seats[$c]' "$cards" >/dev/null 2>&1 || failed="$failed$c "
        done
        if [ "$failed" != "$was" ]; then
          if grep -q '^failed=' "$CFG"; then sed -i "s/^failed=.*/failed=$failed/" "$CFG"; else printf 'failed=%s\n' "$failed" >> "$CFG"; fi
        fi

        # What the planner would do: one click to look at it and agree.
        ${scene}/bin/amon-din-scene suggestion "$cards" | while IFS= read -r line; do
          echo "$line | bash=${scene}/bin/amon-din-scene param1=ask param2=suggested terminal=false refresh=true sfimage=lightbulb.max"
        done
        echo "Scenes | sfimage=square.stack.3d.up"
        ${scene}/bin/amon-din-scene list | jq -r --arg act ${scene}/bin/amon-din-scene '
          to_entries as $all
          | ($all[] | "--\(.value.name) | bash=\($act) param1=ask param2=\(.key) terminal=false refresh=true\(if .value.summary then " tooltip=\"\(.value.summary)\"" else "" end)"),
            "-----",
            "--Save how the cards are now… | bash=\($act) param1=save terminal=false refresh=true sfimage=plus",
            ([$all[] | select(.value.saved)] | if . == [] then empty else "--Forget a saved scene", (.[] | "----\(.value.name) | bash=\($act) param1=forget param2=\(.key) terminal=false refresh=true") end),
            "--It shows what would stop and asks first | color=secondaryLabelColor size=11"'
        jq -r --arg oc "$oc" --arg act ${scene}/bin/amon-din-scene --argjson cards ${
          lib.escapeShellArg (
            builtins.toJSON (
              map (s: {
                inherit (s) id;
                name = "${s.host} ${s.card}";
              }) forOpencode
            )
          )
        } --arg copy ${copyAddress}/bin/amon-din-copy --arg route ${amonDinRoute}/bin/amon-din-route --argjson apps ${lib.escapeShellArg (builtins.toJSON appList)} --argjson labels ${lib.escapeShellArg (builtins.toJSON labels)} --argjson names ${
          lib.escapeShellArg (
            builtins.toJSON (
              lib.listToAttrs (map (s: lib.nameValuePair s.id "${s.host} ${s.card}") gpuSeats.seats)
            )
          )
        } '
          def clean: tostring | gsub("[^A-Za-z0-9 ._()-]"; "");
          def model: $labels[.] // clean;
          .seats as $seats
          | "OpenCode uses \(if $oc == "shared" then "any ready card" else $names[$oc] // $oc end) | sfimage=chevron.left.forwardslash.chevron.right",
            ($cards[] | $seats[.id] as $r
              | "--\(.name) · \(if $r.mode == "serving" then ($r.profile | model) else "no model ready there" end)\(if .id == $oc then " ✓" else "" end) | bash=\($act) param1=opencode param2=\(.id) terminal=false refresh=true"),
            "--Any ready card\(if $oc == "shared" then " ✓" else "" end) | bash=\($act) param1=opencode param2=shared terminal=false refresh=true tooltip=\"Through the shared address: the first card with a coding model\"",
            ((.reserved // []) | map(select($names[.]))) as $reserved
            | "Shared address\(if $reserved != [] or any(.apps[]?; .pin) then " · set by hand" else "" end) | sfimage=arrow.triangle.branch",
            (if .apps == null then "--It does not answer | color=secondaryLabelColor" else
              (.apps as $at | $apps[] | . as $a | ($at[] | select(.id == $a.id)) as $r
                | "--\($a.title) · \(
                  if $r.pin and $r.state != "ready" then "only \($names[$r.pin] // "one card"), \({loading: "which is loading", asleep: "which it wakes"}[$r.state] // "which has no model for it")"
                  elif $r.pin then "only \($names[$r.pin] // "one card"), \($r.model // "" | model)"
                  elif $r.state == "ready" then "\($names[$r.card] // "another card"), \($r.model // "" | model)"
                  elif $r.state == "loading" then "\($names[$r.card] // "another card") is loading"
                  elif $r.state == "asleep" then "wakes \($names[$r.card] // "a card")"
                  else "no card has a model for it" end)",
                  # OpenCode has one setting, whichever way it asks.
                  (if ($a.cards | length) < 2 then empty else
                    (if $a.id == "coding" then "bash=\($act) param1=opencode param2=" else "bash=\($route) param1=pin param2=\($a.id) param3=" end) as $set
                    | "----Any ready card\(if $r.pin then "" else " ✓" end) | \($set)\(if $a.id == "coding" then "shared" else "auto" end) terminal=false refresh=true",
                      ($a.cards[] | "----Only \($names[.])\(if . == $r.pin then " ✓" else "" end) | \($set)\(.) terminal=false refresh=true") end),
                  "----Copy its address | bash=\($copy) param1=\($a.address) terminal=false sfimage=doc.on.doc tooltip=\"\($a.address)\""),
              ($reserved[] | "--\($names[.]) is reserved, click to let apps use it | bash=\($route) param1=reserve param2=\(.) param3=off terminal=false refresh=true sfimage=hand.raised"),
              "--Where each app would go now | color=secondaryLabelColor size=11" end),
            (if .usage == null then empty else
              def many: if . >= 999500 then "\(. / 100000 | round / 10)M" elif . >= 1000 then "\(. / 1000 | round)k" else tostring end;
              def long: if . >= 3600 then "\(. / 360 | round / 10) h" elif . >= 60 then "\(. / 60 | round) min" else "under a minute" end;
              def grey: "\(.) | color=secondaryLabelColor size=12";
              def lines($none):
                (if .apps == [] then "--\($none)" | grey else (.apps[]
                  | "--\(.title | clean) · \(.requests | many) request\(if .requests == 1 then "" else "s" end)\(if $names[.card // ""] then ", mostly \($names[.card])" else "" end)",
                    ([(if (.read // 0) > 0 or (.wrote // 0) > 0 then "read \(.read // 0 | many) and wrote \(.wrote // 0 | many) tokens" else empty end),
                      (if .speed then "\(.speed) tokens/s" else empty end),
                      (if (.failed // 0) > 0 then "\(.failed | many) failed" else empty end)] | if . == [] then empty else "--   \(join(" · "))" | grey end)) end),
                (.cards[] | select($names[.card]) | ([.modes | to_entries[] | select(.key != "off") | .value] | add // 0) as $on
                  | "--\($names[.card]) · \(if $on < 60 then "off" elif .working < 60 then "idle for \($on | long)" else "worked \(.working | long) of \($on | long) on" end)\(if (.modes.gaming // 0) >= 60 then ", \(.modes.gaming | long) of games" else "" end)\(if (.modes.training // 0) >= 60 then ", \(.modes.training | long) of training" else "" end)");
              "Usage | sfimage=chart.bar.xaxis",
              ("--Today" | grey), (.usage.today | lines("No app used the shared address yet")),
              "-----",
              ("--Last 7 days" | grey), (.usage.week | lines("No app used the shared address")),
              "-----",
              ("--Apps that talk to a card directly count only in its hours" | grey) end),
            "Recent changes | sfimage=clock.arrow.circlepath",
            (if .history == [] then "--Nothing yet | color=secondaryLabelColor" else
              (.history[] | (.name // "") as $n
                | "--\(.at | strflocaltime("%a %-I:%M %p"))  \($names[.seat] // (.seat | clean)) · \(
                    if .what == "serve" then ($n | model) + (if .ok then "" else " did not start" end)
                    elif .what == "free" then "freed"
                    elif .what == "play" then "game started"
                    elif .what == "play-end" then "game ended"
                    elif .what == "train" then "queued \($n | clean)"
                    elif .what == "pause" then "training paused"
                    elif .what == "resume" then "training carried on"
                    elif .what == "try" then "trying \($n | clean)"
                    elif .what == "untry" then "stopped trying"
                    else (.what | clean) end)\(if .by == "timer" then ", time was up" else "" end) | color=secondaryLabelColor size=12") end),
            (if .plan == null then empty else
              "What Auto would have done | sfimage=lightbulb",
              (if .plan.log == [] then "--Nothing yet | color=secondaryLabelColor" else
                (.plan.log[] | "--\(.at | strflocaltime("%a %-I:%M %p")) to \(.end | strflocaltime("%-I:%M %p"))  \(.title | clean) · \(
                  {gaming: "a game", training: "training", job: "a job", failed: "an error", away: "no answer"}[.cause // ""] // "busy") on \($names[.home] // (.home | clean)): \(
                  if .seat == null then "no card was free for it" elif .already then "\($names[.seat] // (.seat | clean)) already had it" else "\(.model // "" | model) on \($names[.seat] // (.seat | clean))\(if .done then ", and you did" else "" end)" end) | color=secondaryLabelColor size=12") end),
              "--Auto only watches for now. It changes nothing | color=secondaryLabelColor size=11" end)' "$cards"
        echo "---"
      fi
      # nardol's games and models. The other cards' controls are in their rows.
      case "$state" in
        ready)    echo "Nardol · ready · $(label "$serving")" ;;
        busy)     echo "Nardol · working · $(label "$serving")" ;;
        loading)  echo "Nardol · loading $(label "$saved") · $(ago "$since")" ;;
        gaming)   echo "Nardol · gaming session on" ;;
        training) echo "Nardol · training" ;;
        waking)   echo "Nardol · waking up…" ;;
        asleep)   echo "Nardol · asleep, wakes when needed" ;;
        free)     echo "Nardol · free, no model will load" ;;
        degraded) if [ "$limited" = true ]; then echo "Nardol · inference down, restart limit hit"
                  else echo "Nardol · inference down"; fi ;;
        *)        echo "Status polling is off" ;;
      esac
      engine=$(field .engine)
      if [ -n "$engine" ] && { [ "$state" = ready ] || [ "$state" = busy ]; }; then
        echo "on $engine · up $(ago "$since") | color=secondaryLabelColor size=11"
      fi
      echo "---"

      ${lib.concatMapStringsSep "\n" (
        s:
        ''echo "Play${
          lib.optionalString (lib.length playing > 1) " on ${s.host} ${s.card}"
        } | bash=${play}/bin/amon-din param1=${s.id} terminal=false refresh=true"''
      ) playing}
      case "$state" in
        ready|busy|loading|training) ;;
        gaming) echo "Serve inference (ends the game) | bash=${amonDinServe}/bin/amon-din-serve terminal=false refresh=true" ;;
        *)      echo "Serve inference | bash=${amonDinServe}/bin/amon-din-serve terminal=false refresh=true" ;;
      esac
      if [ "$state" = degraded ]; then
        echo "Restore default model | bash=${amonDinRestore}/bin/amon-din-restore terminal=false refresh=true sfimage=arrow.counterclockwise"
      fi

      # ⛔ THE LIST COMES FROM lib/inference-profiles.nix, WHICH NARDOL ALSO
      # READS, so the menu cannot offer a model the host cannot serve.
      # ⚠️ NEEDS SwiftBar >= 2.1.2. 2.1.0-2.1.1 gray out a submenu after an
      # incremental change to its children or title (swiftbar #512/#514/#515),
      # and this one changes on nearly every refresh: the tick moves, the title
      # names the current model, the Tried section comes and goes. Every model
      # was unclickable until SwiftBar restarted (2026-10-08). The colon was
      # suspected first and removed; it was not the cause.
      echo "Model · $(label "$current")"
      ${lib.concatStringsSep "\n" (
        map (name: ''
          mark=""; [ "$current" = "${name}" ] && mark=" ✓"
          echo "--${
            profiles.profiles.${name}.label + onEngine profiles.profiles.${name}
          }$mark | bash=${amonDinModel}/bin/amon-din-model param1=${name} terminal=false refresh=true tooltip=\"${
            profiles.profiles.${name}.summary
          }\""'') ([ profiles.default ] ++ (lib.remove profiles.default (lib.attrNames profiles.profiles)))
      )}
      # Tried models (nardol-model try): listed by the lease, so only while
      # nardol is up; the host validated each name when it was added.
      tried=$(printf '%s' "$st" | jq -r '.user_profiles[]? | "\(.name)\t\(.engine)\t\(.repo)"' 2>/dev/null || true)
      if [ -n "$tried" ]; then
        echo "-----"
        echo "--Tried | color=secondaryLabelColor size=11"
        while IFS=$'\t' read -r n e r; do
          [[ "$n" =~ ^[a-z0-9][a-z0-9.-]{0,39}$ ]] || continue
          mark=""; [ "$current" = "$n" ] && mark=" ✓"
          echo "--$n$mark | bash=${amonDinModel}/bin/amon-din-model param1=$n terminal=false refresh=true tooltip=\"$r on $e\""
        done <<<"$tried"
      fi
      echo "-----"
      if [ "$state" = ready ] || [ "$state" = busy ] || [ "$state" = loading ] || [ "$state" = degraded ] || [ "$state" = free ]; then
        echo "--Try a model from Hugging Face… | bash=${amonDinTry}/bin/amon-din-try terminal=false refresh=true sfimage=arrow.down.circle"
        if [ -n "$tried" ]; then
          echo "--Forget a tried model"
          while IFS=$'\t' read -r n _ r; do
            [[ "$n" =~ ^[a-z0-9][a-z0-9.-]{0,39}$ ]] || continue
            echo "----$n | bash=${amonDinTry}/bin/amon-din-try param1=--forget param2=$n terminal=false refresh=true tooltip=\"Deletes $r from nardol\""
          done <<<"$tried"
        fi
      fi
      echo "--Switching restarts the server: ~1 min, ~2.5 min on vLLM | color=secondaryLabelColor size=11"

      # This Mac's own model (pkgs/amon-din-local.nix). Local, so polling is
      # free, but only through `amon-din-local status`: some llama-server
      # endpoints reload the sleeping model, and a poll must never do that.
      echo "---"
      lname=$(${localCtl} name)
      lstate=$(${localCtl} status 2>/dev/null || echo off)
      lmem=$(${localCtl} memory 2>/dev/null || true)
      case "$lstate" in
        busy)     echo "This Mac · $lname · working · ''${lmem:-?}" ;;
        awake)    echo "This Mac · $lname · ready · ''${lmem:-?}" ;;
        asleep)   echo "This Mac · $lname · asleep" ;;
        starting) echo "This Mac · $lname · loading…" ;;
        *)        if ${localCtl} installed; then echo "This Mac · $lname · stopped"; else echo "This Mac · no local model"; fi ;;
      esac
      case "$lstate" in
        asleep)
          echo "--Wake now (loads ~19 GB, ~6 s) | bash=${localCtl} param1=wake terminal=false refresh=true sfimage=sunrise" ;;
      esac
      case "$lstate" in
        off)
          if ${localCtl} installed; then
            echo "--Start | bash=${localCtl} param1=start terminal=false refresh=true sfimage=play"
          else
            echo "--Install service | bash=${localCtl} param1=install terminal=false refresh=true sfimage=square.and.arrow.down tooltip=\"Needs amon-din-local-serve in the nix profile\""
          fi ;;
        *)
          echo "--Restart | bash=${localCtl} param1=restart terminal=false refresh=true sfimage=arrow.clockwise"
          echo "--Stop until next login (frees memory) | bash=${localCtl} param1=stop terminal=false refresh=true sfimage=stop" ;;
      esac
      echo "--Open log | bash=${localCtl} param1=log terminal=false sfimage=doc.text"
      if [ "$(${localCtl} keep-awake status 2>/dev/null)" = on ]; then
        echo "--Keep Mac awake on power ✓ | bash=${localCtl} param1=keep-awake param2=off terminal=false refresh=true tooltip=\"On for remote opencode sessions. Battery and lid-close are unchanged.\""
      else
        echo "--Keep Mac awake on power | bash=${localCtl} param1=keep-awake param2=on terminal=false refresh=true tooltip=\"Remote opencode sessions die when the Mac sleeps. Asks for your password.\""
      fi
      echo "--Sleeps after 10 idle min · wakes on use | color=secondaryLabelColor size=11"
      echo "---"
      if [ "$state" = gaming ]; then
        echo "Sleep | color=secondaryLabelColor tooltip=\"Not during a game session\""
      else
        echo "Sleep | bash=${sleepNow}/bin/amon-din-sleep terminal=false refresh=true"
      fi
      # The window (apps/amon-din), when it is installed. The earlier app of this
      # name only started a game, so look for the new one's program.
      if [ -x "/Applications/Amon Dîn.app/Contents/MacOS/AmonDin" ]; then
        echo "Open Amon Dîn… | bash=/usr/bin/open param1=-b param2=io.saldivar.amon-din terminal=false sfimage=macwindow"
      fi
      echo "Settings"
      echo "--Launch Moonlight after Play $([ "$(get launch_moonlight)" = 1 ] && echo '✓') | bash=$SELF param1=toggle param2=launch_moonlight terminal=false refresh=true"
      echo "--Show notifications $([ "$(get notify)" = 1 ] && echo '✓') | bash=$SELF param1=toggle param2=notify terminal=false refresh=true"
      echo "--Poll status $([ "$(get poll)" = 1 ] && echo '✓') | bash=$SELF param1=toggle param2=poll terminal=false refresh=true"
      echo "-----"
      echo "--Edit config ($HOST)… | bash=/usr/bin/open param1=-t param2=$CFG terminal=false"
      echo "Refresh | refresh=true"
    '';
  };

  # Switching the served model. A separate binary for the same reason as
  # sleeping: the menu passes one argument to one program, so a mix-up cannot
  # turn a preference click into something else.
  #
  # ⛔ SSH IS FINE HERE AND ONLY HERE. The no-SSH rule covers POLLING — a login
  # session every minute would hold nardol awake forever. This runs when a human
  # clicks, which is exactly when a session is harmless, and it is the same path
  # `amon-din` already takes to start the gaming target.
  amonDinModel = pkgs.writeShellApplication {
    name = "amon-din-model";
    runtimeInputs = wakeInputs;
    text = ''
      set -euo pipefail
      WANT="''${1:?usage: amon-din-model <profile>}"
      # Tried-profile names arrive from the lease's JSON; never let one become shell.
      [[ "$WANT" =~ ^[a-z0-9][a-z0-9.-]{0,39}$ ]] || { echo "bad profile name" >&2; exit 2; }
      ${wakeLib}
      wake nardol
      notify "Switching to $WANT..."
      # The menu now ticks what nardol reports serving; this local record only
      # labels the menu while nardol is asleep. Written after the host accepts.
      if out=$(ssh_n "sudo nardol-model switch $WANT" 2>&1); then
        if [ -f "$CFG" ] && grep -q '^model=' "$CFG"; then
          sed -i "s/^model=.*/model=$WANT/" "$CFG"
        else
          printf 'model=%s\n' "$WANT" >> "$CFG"
        fi
        notify "$out"
      else
        alert "Could not switch model" "$out"; exit 1
      fi
    '';
  };

  # "Try a model from Hugging Face…" and "Forget": the menu face of
  # `nardol-model try` / `forget`. A download can take many minutes, so the
  # dialog returns at once and the result arrives as a notification.
  amonDinTry = pkgs.writeShellApplication {
    name = "amon-din-try";
    runtimeInputs = wakeInputs;
    text = ''
      set -uo pipefail
      ${wakeLib}
      reach nardol
      osa() { /usr/bin/osascript "$@" 2>/dev/null; }
      if [ "''${1:-}" = --forget ]; then
        n="''${2:-}"
        [[ "$n" =~ ^[a-z0-9][a-z0-9.-]{0,39}$ ]] || exit 2
        osa -e "display dialog \"Forget $n and delete its files from nardol?\" with title \"Amon Dîn\" buttons {\"Cancel\", \"Forget\"} default button \"Cancel\"" >/dev/null || exit 0
        if out=$(ssh_n "sudo nardol-model forget $n" 2>&1); then notify "$out"; else alert "Could not forget $n" "$out"; exit 1; fi
        exit 0
      fi
      repo=$(osa -e 'text returned of (display dialog "Hugging Face model (org/repo). GGUF repos run on ik_llama (Q4_K_M by default); safetensors on vLLM (FP8 if unquantized). Gated repos need the token in /var/lib/nardol-inference/hf-token on nardol." default answer "" with title "Try a model" buttons {"Cancel", "Download and serve"} default button "Download and serve")') || exit 0
      repo=''${repo#https://huggingface.co/}; repo=''${repo%%/tree/*}; repo=''${repo%/}
      if ! [[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
        alert "Not a model id" "Expected org/repo, got: $repo"; exit 2
      fi
      wake nardol
      notify "Downloading $repo… (the menu updates when it is serving)"
      if out=$(ssh_n "sudo nardol-model try $repo" 2>&1); then
        notify "$(tail -1 <<<"$out")"
      else
        alert "Could not try $repo" "$(tail -5 <<<"$out")"; exit 1
      fi
    '';
  };

  # The way out of a restart-limited inference unit (see `nardol-model restore`).
  amonDinRestore = pkgs.writeShellApplication {
    name = "amon-din-restore";
    runtimeInputs = wakeInputs;
    text = ''
      set -euo pipefail
      ${wakeLib}
      wake nardol
      notify "Restoring the default model..."
      if out=$(ssh_n 'sudo nardol-model restore' 2>&1); then
        notify "$out"
      else
        alert "Could not restore inference" "$out"; exit 1
      fi
    '';
  };

  # Sleeping is a deliberate, separate binary so the menu cannot invoke it by
  # accident through an argument mix-up.
  sleepNow = pkgs.writeShellApplication {
    name = "amon-din-sleep";
    runtimeInputs = with pkgs; [ openssh ];
    text = ''
      set -euo pipefail
      ssh -o ConnectTimeout=6 -o BatchMode=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=4 "${sshUser}@${nardolIp}" \
        'sudo systemctl suspend' 2>/dev/null || true
    '';
  };
in
{
  # kebab-case so `nix run .#amon-din` reads naturally.
  amon-din = play;
  amon-din-status = amonDinStatus;
  amon-din-menubar = amonDinPlugin;
  amon-din-sleep = sleepNow;
  amon-din-serve = amonDinServe;
  amon-din-model = amonDinModel;
  amon-din-restore = amonDinRestore;
  amon-din-try = amonDinTry;
  amon-din-seats = amonDinSeats;
  amon-din-seat = amonDinSeat;
  amon-din-scene = scene;
  amon-din-route = amonDinRoute;
  nardol-local-seat-probe = nardolLocalSeatProbe;
  amon-din-opencode-sync = amonDinOpencodeSync;
  inherit (localSeat) amon-din-local amon-din-local-serve;
}
