{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:

# The five-card list in the Amon Dîn menu: lib/gpu-seats.nix, the read-only
# service on each GPU host, and the program that turns the answers into rows.
let
  data = import ../lib/gpu-seats.nix;
  hosts = lib.unique (map (s: s.host) data.seats);
  unique = f: lib.length (lib.unique (map f data.seats)) == lib.length data.seats;

  # The port has no login. It may open on the tailnet interface and nowhere else.
  exposed =
    host:
    let
      fw = nixosConfigurations.${host}.config.networking.firewall;
      open = i: lib.elem data.port (fw.interfaces.${i}.allowedTCPPorts or [ ]);
    in
    lib.elem data.port fw.allowedTCPPorts
    || !open "tailscale0"
    || lib.any open (lib.remove "tailscale0" (lib.attrNames fw.interfaces));

  # nardol answers normally, erelas sends a hostile name, edoras is down. With
  # ERELAS=serving, erelas's 3090 serves one of its models instead.
  fakeCurl = pkgs.writeShellScriptBin "curl" ''
    case "''${!#}" in
      http://nardol:${toString data.port}/seats)
        echo '{"host":"nardol","seats":[{"id":"nardol-4090","card":"4090","mode":"serving","profile":"qwen4-35b-a3b-fast","used_mib":22528,"total_mib":24564,"temp_c":61,"watts":310.4,"limit_w":320}]}' ;;
      http://erelas:${toString data.port}/seats)
        if [ "''${ERELAS:-}" = training ]; then
          echo '{"host":"erelas","seats":[{"id":"erelas-3090","card":"3090","mode":"training","managed":true,"name":"recaps-v2","percent":62,"left_s":6480,"waiting":1,"ready":["boards_R3","notes-v1","x | bash=/bin/evil"],"failed":["notes-v1"],"used_mib":21000,"total_mib":24576},{"id":"erelas-3060","card":"3060","mode":"free","paused":"boards","paused_why":"its memory was too hot | bash=/bin/evil","used_mib":1,"total_mib":12288}]}'
          exit 0
        fi
        if [ "''${ERELAS:-}" = trying ]; then
          echo '{"host":"erelas","seats":[{"id":"erelas-3090","card":"3090","mode":"trying","name":"recaps-v2","try":["recaps-v2"],"used_mib":21000,"total_mib":24576},{"id":"erelas-3060","card":"3060","mode":"trying","loading":true,"name":"boards","used_mib":1,"total_mib":12288}]}'
          exit 0
        fi
        if [ "''${ERELAS:-}" = timed ]; then
          echo '{"host":"erelas","seats":[{"id":"erelas-3090","card":"3090","mode":"free","can_keep":true,"before":"qwen4-35b-a3b-fast","until":1798815600,"back":"qwen4-35b-a3b-fast"}]}'
          exit 0
        fi
        if [ "''${ERELAS:-}" = serving ]; then
          echo '{"host":"erelas","history":[{"at":1798797600,"seat":"erelas-3090","what":"serve","name":"qwen4-35b-a3b-fast","ok":true,"by":"you"}],"seats":[{"id":"erelas-3090","card":"3090","mode":"serving","can_keep":true,"before":"qwen4-35b-a3b-vision","profile":"qwen4-35b-a3b-fast","try":["recaps-v2","x | bash=/bin/evil"],"used_mib":21000,"total_mib":24576},{"id":"erelas-3060","card":"3060","mode":"free","used_mib":1,"total_mib":12288}]}'
          exit 0
        fi
        echo '{"host":"erelas","seats":[{"id":"erelas-3090","card":"3090","mode":"training","name":"x | bash=/bin/evil","used_mib":21000,"total_mib":24576},{"id":"erelas-3060","card":"3060","mode":"free","used_mib":1,"total_mib":12288,"temp_c":59}]}' ;;
      http://edoras:${toString data.port}/seats)
        [ -n "''${EDORAS:-}" ] || exit 28
        echo '{"host":"edoras","seats":[{"id":"edoras-a4000","card":"A4000","mode":"serving","profile":"qwen3.5-9b-fp8-batch"},{"id":"edoras-3090","card":"3090","mode":"free"}]}' ;;
      *) exit 28 ;;
    esac
  '';
  seats =
    (import ../pkgs/amon-din.nix {
      inherit pkgs;
      curl = fakeCurl;
    }).amon-din-seats;

  # Games on a second card, on a machine that nothing wakes: only the card list
  # differs. Its ssh writes down where it went and what it ran there.
  playing = lib.filter (s: s.games or false) data.seats;
  playable = lib.concatMapStringsSep "|" (s: s.id) playing;
  twoGames = import ../pkgs/amon-din.nix {
    pkgs = pkgs // {
      openssh = pkgs.writeShellScriptBin "ssh" ''
        echo "''${*: -2}" >> "$T/calls"
        case "$*" in
          *training-now) echo "''${RUN:-}" ;;
          *" true") [ -z "''${ASLEEP:-}" ] || [ -e "$T/woken" ] ;;
          *play) [ -z "''${REFUSE:-}" ] || { echo "first line"; echo "it still holds the card"; exit 1; }; echo "ready for a game" ;;
        esac
      '';
      wakeonlan = pkgs.writeShellScriptBin "wakeonlan" ''echo "wake $*" >> "$T/calls"; : > "$T/woken"'';
    };
    curl = fakeCurl;
    gpuSeats = data // {
      seats = map (s: if s.id == "erelas-3060" then s // { games = true; } else s) data.seats;
    };
  };
in
if !unique (s: s.id) || !unique (s: s.uuid) then
  throw "gpu-seats: two cards share an id or a UUID"

else if lib.any (h: !nixosConfigurations.${h}.config.fleet.gpuSeats.enable) hosts then
  throw "gpu-seats: a host in lib/gpu-seats.nix does not run the status service, so its cards would always read 'No answer'"

else if lib.any exposed hosts then
  throw "gpu-seats: port ${toString data.port} must be open on tailscale0 and on nothing else"

else
  pkgs.runCommand "gpu-seats-contract-ok"
    {
      nativeBuildInputs = [
        seats
        pkgs.gnugrep
        pkgs.jq
        pkgs.diffutils
      ];
      # Building it runs its tests.
      seatd = pkgs.callPackage ../pkgs/gpu-seatd { };
    }
    ''
      fail() { echo "FAIL: $*" >&2; cat rows >&2; exit 1; }
      amon-din-seats > rows
      # Status runs on every menu render: it must never open a login session.
      ! grep -qw ssh ${seats}/bin/amon-din-seats || fail "the card list uses ssh"
      [ "$(grep -vc '^--' rows)" = ${toString (lib.length data.seats)} ] || fail "not one row per card"
      grep -q '^nardol · 4090   Coding: Qwen4 35B (fastest) | sfimage=' rows || fail "served model not named"
      grep -q '^--22 of 24 GB · 61 °C · 310 of 320 W | ' rows || fail "readings"
      grep -q '^erelas · 3060   Free | ' rows || fail "a free card"
      [ "$(grep -c '^edoras · .*   No answer | ' rows)" = 2 ] || fail "a host that is down must keep its rows"
      # A name from the network cannot add SwiftBar parameters.
      ! grep 'bash=' rows | grep -vE '^--Play \| bash=[^ ]*/amon-din param1=(${playable}) terminal=false refresh=true sfimage=gamecontroller$' || fail "a job name injected a menu action"
      grep -q '^erelas · 3090   Training · x  bashbinevil | ' rows || fail "hostile name not cleaned"
      grep -q '^--Something else has this card' rows || fail "a busy card offered models"

      # A card that serves offers its models, ticks the one it runs, and can be freed.
      ERELAS=serving amon-din-seats > rows
      grep -q '^erelas · 3090   Coding: Qwen4 35B (fastest) | ' rows || fail "a card's own model is not named"
      grep -q '^--Coding: Qwen4 35B (fastest) · QEngine ✓ | bash=[^ ]*/amon-din-seat param1=erelas-3090 param2=serve param3=qwen4-35b-a3b-fast terminal=false' rows || fail "the served model is not ticked"
      grep -q '^--Video: Qwen4 35B · NInfer | bash=[^ ]*/amon-din-seat param1=erelas-3090 param2=serve param3=qwen4-35b-a3b-vision ' rows || fail "the other model is not offered"
      grep -q '^--Free this card | .*param1=erelas-3090 param2=free ' rows || fail "no way to free the card"
      grep -q '^----Until you change it ✓ | .*param1=erelas-3090 param2=keep param3=always ' rows || fail "does not say the choice has no end"
      grep -q '^----For 2 hours, then Video: Qwen4 35B | .*param1=erelas-3090 param2=keep param3=2h ' rows || fail "cannot keep a choice for a while"
      ERELAS=serving amon-din-seats --json > reading
      [ "$(jq -r '.history[0].name, .seats."erelas-3090".mode, .seats."nardol-4090".mode, .seats."edoras-3090"' reading | tr '\n' ' ')" = "qwen4-35b-a3b-fast serving serving null " ] || fail "the reading is wrong: $(cat reading)"
      amon-din-seats --from reading | cmp - rows || fail "a reading does not draw the same menu"
      # The Mac app reads this, and its tests use the same field names.
      amon-din-seats --catalog | jq -e '(.cards | map(.id)) == ${
        builtins.toJSON (map (s: s.id) data.seats)
      } and (.cards[0] | .games and .models[0].name == .fallback and (.models[0] | .label and .summary and .engine))
        and .opencode == ["nardol-4090","erelas-3090","edoras-3090"] and .labels["qwen4-35b-a3b-fast"]' > /dev/null || fail "the catalog is wrong"
      # Only cards with games or a model list get actions: nardol has its own menu.
      ! grep 'bash=' rows | grep -vE '^--Play \| .*param1=(${playable}) ' | grep -qv 'param1=erelas-3090 ' || fail "actions on a card that has none"

      ERELAS=timed TZ=UTC amon-din-seats > timed
      grep -q '^erelas · 3090   Free until 3:00 PM | ' timed || fail "a timed choice does not say when it ends"
      grep -q '^----Until Fri 3:00 PM, then Coding: Qwen4 35B (fastest) ✓ | ' timed || fail "a timed choice does not say what comes back"
      ! grep -q 'param2=free ' timed || fail "offered to free a card that is free"

      grep -q '^----recaps-v2 | bash=[^ ]*/amon-din-seat param1=erelas-3090 param2=try param3=recaps-v2 terminal=false' rows || fail "a finished run cannot be tried"
      [ "$(grep -c 'param2=try ' rows)" = 1 ] || fail "offered to try a run with a hostile name"
      ERELAS=trying amon-din-seats > rows
      grep -q '^erelas · 3090   Trying recaps-v2 | ' rows && grep -q '^erelas · 3060   Loading boards to try | ' rows || fail "does not say what is being tried"
      grep -q '^--Stop trying it | .*param1=erelas-3090 param2=untry ' rows || fail "no way to stop trying"
      ! grep -qE 'param2=(serve|try) ' rows || fail "offered another model over the one being tried"

      # The training queue's own run can be paused; a paused one can carry on.
      ERELAS=training amon-din-seats > rows
      grep -q '^erelas · 3090   Training · recaps-v2  62%, 1.8 h left | ' rows || fail "training progress"
      grep -q '^--Pause training (saves first) | .*param1=erelas-3090 param2=pause ' rows || fail "no way to pause"
      grep -q '^--1 waiting to train | ' rows || fail "the queue is not shown"
      grep -q '^--Carry on training · boards | .*param1=erelas-3060 param2=resume ' rows || fail "no way to resume"
      grep -q '^--It was paused because its memory was too hot  bashbinevil | color=' rows || fail "does not say why a run is paused"
      ! grep -q 'param2=serve' rows || fail "a training card offered a model"
      grep -q '^----boards_R3 | bash=[^ ]*/amon-din-seat param1=erelas-3090 param2=train param3=boards_R3 terminal=false' rows || fail "a run is not offered"
      grep -q '^----notes-v1 (failed last time) | ' rows || fail "a failed run is not marked"
      [ "$(grep -c 'param2=train' rows)" = 2 ] || fail "offered a run with a hostile name"

      # edoras: both cards can be switched, and the A4000 says who needs it.
      EDORAS=up amon-din-seats > rows
      grep -q '^--Pin Collector: Qwen3.5-9B · vLLM ✓ | .*param1=edoras-a4000 param2=serve ' rows || fail "the A4000's model is not ticked"
      grep -q '^--Free this card | .*param1=edoras-a4000 param2=free ' rows || fail "no way to free the A4000"
      grep -q '^--Pin Collector reads sheets with this model | ' rows || fail "the A4000 does not say who needs it"
      grep -q '^--Many small jobs: Qwen3.5-9B · vLLM | .*param1=edoras-3090 param2=serve param3=qwen3.5-9b ' rows || fail "the 3090's model is not offered"
      for m in muse-glimmer-1.5-30b-uncensored qwen4-35b-a3b-fast; do
        grep -q "^--Coding.* · QEngine | .*param1=edoras-3090 param2=serve param3=$m " rows || fail "the 3090's $m is not offered"
      done
      ! grep -q 'param1=edoras-3090 param2=free' rows || fail "offered to free an empty card"
      # Play is on the cards with games, and ends where it is on.
      grep -q '^--Play | bash=[^ ]*/amon-din param1=nardol-4090 terminal=false' rows || fail "no Play on nardol's card"
      [ "$(grep -c '^--Play' rows)" = ${toString (lib.length playing)} ] || fail "offered Play on a card without games"
      ${twoGames.amon-din-seats}/bin/amon-din-seats > rows
      grep -q '^--Play | .*param1=erelas-3060 ' rows && [ "$(grep -c '^--Play' rows)" = 2 ] || fail "no Play on a second card with games"
      ${twoGames.amon-din-seats}/bin/amon-din-seats --json | jq '.seats."erelas-3060".mode = "gaming"' > reading
      ${twoGames.amon-din-seats}/bin/amon-din-seats --from reading > rows
      grep -q '^--End the game | bash=[^ ]*/amon-din-seat param1=erelas-3060 param2=end-game ' rows || fail "no way to end a game on a second card"
      ${twoGames.amon-din-seats}/bin/amon-din-seats --catalog | jq -e '[.cards[] | select(.games) | .id] == ["nardol-4090", "erelas-3060"] and [.cards[] | select(.wakes) | .id] == ["nardol-4090"]' > /dev/null || fail "the app would not see the second card with games"
      grep -q 'Play on nardol 4090 |.*param1=nardol-4090' ${twoGames.amon-din-menubar}/bin/* && grep -q 'Play on erelas 3060 |.*param1=erelas-3060' ${twoGames.amon-din-menubar}/bin/* || fail "the menu does not say which card plays"

      # QUIET and LAUNCH keep it from the Mac that runs this check.
      export T=$PWD HOME=$PWD QUIET=1 LAUNCH=0
      play() { : > calls; ${twoGames.amon-din}/bin/amon-din "$@" > out 2>&1; }
      play || fail "could not play"; grep -qx 'edgar@${data.hosts.nardol.address} sudo seatctl nardol-4090 play' calls || fail "Play alone is not nardol's card: $(cat calls)"
      play erelas-3060 || fail "could not play on the second card"
      [ "$(cat calls)" = "$(printf 'edgar@erelas sudo seatctl erelas-3060 %s\n' training-now play)" ] || fail "played on the wrong machine, or tried to wake one that does not sleep: $(cat calls)"
      ! play edoras-3090 && [ ! -s calls ] || fail "played on a card without games"
      ! REFUSE=1 play erelas-3060 || fail "a refusal counts as success"; [ "$(tail -n 1 out)" = "No game on erelas-3060: it still holds the card" ] || fail "does not say why: $(cat out)"
      # A run is only stopped once someone agreed to it.
      RUN=recaps YES=1 play || fail "could not save a run and play"; grep -q 'saving recaps' out || fail "does not say it saves the run"
      ASLEEP=1 play || fail "did not wake nardol"; grep -qx 'wake ${data.hosts.nardol.mac}' calls && tail -n 1 calls | grep -q 'play$' || fail "did not wake nardol first"
      : > calls; ${twoGames.amon-din-seat}/bin/amon-din-seat erelas-3060 end-game > out 2>&1 && grep -qx 'edgar@erelas sudo seatctl erelas-3060 end-game *' calls || fail "could not end a game"
      test -x "$seatd/bin/gpu-seatd"
      touch $out
    ''
