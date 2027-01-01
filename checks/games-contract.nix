{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:

# Games are a setting of a card, not of nardol (modules/nixos/games). What a
# machine with a second card gets is checked on a made-up one: edoras with games on its 3090, which also serves and trains, beside a
# second card that must not notice.
let
  data = import ../lib/gpu-seats.nix;
  card = "edoras-3090";
  seat = lib.findFirst (s: s.id == card) null data.seats;
  other = lib.findFirst (s: s.host == seat.host && s.id != card) null data.seats;
  withGames =
    host: settings:
    (nixosConfigurations.${host}.extendModules {
      modules = [
        ../modules/nixos/games
        { fleet.games = lib.mapAttrs (_: lib.mkForce) settings; }
      ];
    }).config;
  node = "/dev/dri/by-path/pci-0000:01:00.0-render";
  made = withGames seat.host {
    inherit card;
    renderNode = node;
  };
  # On its own assertions only: building every one evaluates the whole system.
  complaints =
    cfg:
    map (a: a.message) (
      lib.filter (a: !a.assertion && lib.hasPrefix "fleet.games:" a.message) cfg.assertions
    );
  refuses = cfg: text: lib.any (lib.hasInfix text) (complaints cfg);

  # What the Mac offers and what the machines are set up for must agree.
  disagree = lib.filter (
    s:
    let
      unit =
        (nixosConfigurations.${s.host}.config.fleet.gpuSeats.seats.${s.id} or { }).gamingUnit or null;
    in
    (s.games or false) != (unit != null) || (s.games or false && s ? noGames)
  ) data.seats;

  text = builtins.unsafeDiscardStringContext;
  services = made.systemd.services;
  wolf = made.virtualisation.oci-containers.containers.wolf.environment;
  ready = text services.edoras-gaming-readiness.script;
  runtime = made.environment.etc."nvidia-container-runtime/config.toml".text;
in
if disagree != [ ] then
  throw "games: ${
    toString (map (s: s.id) disagree)
  } must have `games = true` in lib/gpu-seats.nix exactly when its machine imports modules/nixos/games, and never with noGames"
else if complaints made != [ ] then
  throw "games: a second machine cannot have them: ${toString (complaints made)}"
else if
  !refuses (withGames "erelas" {
    card = "erelas-3090";
    renderNode = node;
  }) "only hidden from CUDA"
then
  throw "games: erelas's 3090 must refuse them; its bad core is only hidden from CUDA"
else if !refuses (withGames "edoras" { }) "exactly one card" then
  throw "games: a machine without a card for them must say so"
else if !refuses (withGames "edoras" { inherit card; }) "PCI address" then
  throw "games: with two cards, the graphics device must be named by its PCI address"
else if
  made.fleet.gpuSeats.seats.${card}.gamingUnit != "edoras-gaming.target"
  || made.fleet.gpuSeats.seats.${other.id}.gamingUnit != null
  || wolf.WOLF_RENDER_NODE != node
  # Wolf itself must not reach the other card's graphics device either.
  || lib.any (lib.hasPrefix "/dev/dri") made.virtualisation.oci-containers.containers.wolf.devices
  || !lib.hasInfix "test -c ${node}" ready
  || !lib.hasInfix "readlink -f ${node}" ready
  || lib.hasInfix "renderD128" ready
  # Nor must a renumbered one pass for it.
  || !lib.hasInfix "-i ${seat.uuid} --query-gpu=pci.bus_id" ready
  || !lib.hasInfix "default-kind = \"fleet.games/gpu\"" runtime
  ||
    lib.hasInfix "default-kind"
      nixosConfigurations.nardol.config.environment.etc."nvidia-container-runtime/config.toml".text
  || lib.any (lib.hasPrefix "nardol-") (lib.attrNames services)
then
  throw "games: a made-up second machine is set up for the wrong card, or as nardol"
else
  pkgs.runCommand "games-contract-ok"
    {
      nativeBuildInputs = with pkgs; [
        coreutils
        flock
        gawk
        gnugrep
        gnused
        jq
        shellcheck
      ];
      script = text made.fleet.gpuServe.package.text;
      handover = text services.edoras-gpu-handover.script;
      restore = text services.edoras-inference-restore.serviceConfig.ExecStop.text;
      cdi = text services.nvidia-container-toolkit-cdi-generator.serviceConfig.ExecStartPost.text;
      gate = "${../modules/nixos/games/inference-gaming-gate.sh}";
      gateName = lib.last made.fleet.games.gate;
      smi = text "${made.hardware.nvidia.package.bin}/bin/nvidia-smi";
      locks = seat.locks;
      model = lib.head (lib.attrNames (import ../lib/seat-models.nix).${card}.models);
      inherit card;
      inherit (seat) uuid;
      otherUuid = other.uuid;
      passAsFile = [
        "script"
        "handover"
        "restore"
        "cdi"
      ];
    }
    ''
      fail() { echo "FAIL: $*" >&2; cat out calls handover.log >&2 2>/dev/null; exit 1; }
      t=$PWD; mkdir -p bin u state "run/gpu-seat-$card"; export PATH="$t/bin:$PATH"
      shellcheck "$scriptPath" || fail "seatctl would not build"
      local_paths() {
        sed -e '/^export PATH=/d' -e "s|/nix/store/[^ ]*/bin/systemctl|systemctl|g" -e "s|/nix/store/[^ ]*/bin/jq|jq|g" -e "s|/nix/store/[^ ]*/bin/awk|awk|g" \
          -e "s|/var/lib/gpu-seats|$t/state|g" -e "s|/run/\$unit|$t/run/\$unit|g" -e "s|$smi|nvidia-smi|g" \
          -e "s|/run/current-system/sw/bin/seatctl|bash $t/seatctl|g" -e "s|/var/run/cdi|$t/cdi|g" \
          -e "s|^\( *\)gate=(..*edoras.*|\1gate=(bash $gate $t/bin/systemctl $gateName)|" "$1"
      }
      local_paths "$scriptPath" > seatctl; local_paths "$handoverPath" > handover; local_paths "$restorePath" > restore; local_paths "$cdiPath" > cdi.sh
      for l in $locks; do sed -i "s|$l|$t/none|g" seatctl; done
      [ "$(grep -c "gate=(bash $gate $t/bin/systemctl edoras)" seatctl)" = 1 ] || fail "the card's gate is not its own machine's"

      # Just enough systemd: u/<unit> holds a state, and the gaming target does
      # what its handover and restore do.
      cat > bin/systemctl <<'S'
      #!${pkgs.runtimeShell}
      echo "$*" >> "$T/calls"
      verb=$1; shift
      args=(); for a in "$@"; do case "$a" in --quiet | --wait | --no-block | --no-pager | -P | --value | --property=* | ActiveState | -n | 15) ;; *) args+=("$a") ;; esac; done
      unit=''${args[0]:-}; unit=''${unit%.service}; f=$T/u/$unit
      is() { [ "$(cat "$T/u/$1" 2>/dev/null || echo inactive)" = "$2" ]; }
      case "$verb/$unit" in
        is-system-running/*) echo running ;;
        show/*) cat "$f" 2>/dev/null || echo inactive ;;
        is-active/*) is "$unit" active ;;
        is-failed/*) is "$unit" failed ;;
        reset-failed/*) ! is "$unit" failed || echo inactive > "$f" ;;
        start/edoras-gaming.target)
          is "$unit" active && exit 0
          echo on > "$T/u/restore"
          echo activating > "$T/u/edoras-gpu-handover"
          if bash "$T/handover" > "$T/handover.log" 2>&1; then echo active > "$T/u/edoras-gpu-handover"; echo active > "$f"
          else echo failed > "$T/u/edoras-gpu-handover"; exit 1; fi ;;
        stop/edoras-gaming.target)
          # Its restore unit starts with it and stops with it, a failed start too.
          was=$(cat "$T/u/restore" 2>/dev/null); rm -f "$T/u/restore"
          echo inactive > "$f"; is edoras-gpu-handover failed || echo inactive > "$T/u/edoras-gpu-handover"
          [ -z "$was" ] || bash "$T/restore" ;;
        start/edoras-gaming-verify) [ -z "''${BADCARD:-}" ] ;;
        start/gpu-seat-*) bash "$T/seatctl" "''${unit#gpu-seat-}" may-start > "$T/may" || exit 0
          echo active > "$f"; echo "profile=$(cat "$T/state/''${unit#gpu-seat-}" 2>/dev/null)" > "$T/run/$unit/serving" ;;
        start/* | restart/*) echo active > "$f" ;;
        stop/*) echo inactive > "$f" ;;
      esac
      S
      cat > bin/nvidia-smi <<'S'
      #!${pkgs.runtimeShell}
      card=; [ "$1" != -i ] || card=$2
      case "$*" in
        *compute-apps=process_name*) sed -n "s/^$card //p" "$T/apps" ;;
        *compute-apps=gpu_uuid*) awk '{print $1 ", 1, " $NF}' "$T/apps" ;;
        *memory.used*) awk -v c="$card" '$1 == c { n += $NF } END { print n + 10 }' "$T/apps" ;;
      esac
      S
      printf '#!${pkgs.runtimeShell}\nexit 0\n' | tee bin/curl > bin/sleep; chmod +x bin/*; export T=$t
      ctl() { bash ./seatctl "$@" > out 2>&1; }
      on() { [ "$(cat "u/$1" 2>/dev/null || echo inactive)" = "''${2:-active}" ] || fail "$1 should be ''${2:-active}"; }
      begin() { rm -rf u state; mkdir u state; : > calls; : > apps; echo active > u/docker-wolf; }
      serving() { begin; ctl "$card" serve "$model" || fail "could not serve"; echo active > "u/gpu-seat-$card"; echo "profile=$model" > "run/gpu-seat-$card/serving"; : > calls; }

      # Play on a card that serves, while its neighbour works.
      serving; echo "$otherUuid vllm, 13000" > apps
      ctl "$card" play || fail "no game on a card that serves"
      grep -q 'is ready for a game' out; on edoras-gaming.target; on "gpu-seat-$card" inactive
      ! ctl "$card" may-start || fail "its model would load during a game"
      cut -f2,3 state/history | grep -qx "$card	play" || fail "the game is not in the card's history"
      # A model chosen during the game waits for its end, and so does a timed one,
      # even while the game itself computes on the card.
      echo "$uuid game, 9000" > apps; : > calls; bash ./seatctl "$card" end-timed "$model" > out 2>&1 || fail "a timed choice kept waiting during a game"
      grep -q 'a game is on' out && ! grep -qE '^(re)?start' calls || fail "a timed choice loaded a model over a game"
      : > apps; : > calls; ctl "$card" serve "$model" || fail "could not choose a model during a game"
      grep -q 'a game is on' out && ! grep -qE '^(re)?start' calls || fail "loaded a model over a game"
      ctl "$card" end-game || fail "could not end the game"; on edoras-gaming.target inactive; on "gpu-seat-$card"
      grep -q "serving $model" out || fail "does not say what came back"
      # Ending it from the host itself does the same.
      ctl "$card" play && systemctl stop edoras-gaming.target && on "gpu-seat-$card" || fail "the model did not come back"

      # Free before the game is free after it.
      serving; ctl "$card" free && ctl "$card" play && ctl "$card" end-game || fail "a free card"
      on "gpu-seat-$card" inactive; grep -q 'the card is free' out || fail "does not say the card is free"

      # Something small that will not let go of this card: no game, and the model is back.
      sed -i 's/seq 1 60/seq 1 2/' handover
      serving; echo "$uuid blender, 900" > apps
      ! ctl "$card" play || fail "started a game on a card in use"
      grep -q 'What it did before is back' out || fail "does not say the model is back"
      on edoras-gaming.target inactive; on edoras-gpu-handover inactive; on "gpu-seat-$card"

      # Someone's job has the card, with no model beside it: it is left alone.
      begin; echo "$uuid blender, 18000" > apps
      ! ctl "$card" play || fail "started a game over a job"
      on edoras-gpu-handover inactive; on "gpu-seat-$card" inactive; ! grep -q "^start.* gpu-seat-$card" calls || fail "asked for a model on top of a job"
      grep -q 'another program is using it.*Nothing was changed' out || fail "does not say who has the card"

      # Wolf's own leftover from an earlier stream does not count.
      serving; echo "$uuid /wolf/wolf, 412" > apps; ctl "$card" play || fail "Wolf blocked its own game"; ctl "$card" end-game

      # A card that cannot be trusted to stream, and Wolf being down.
      serving; ! BADCARD=1 ctl "$card" play || fail "played on a card that failed its check"; grep -q 'failed its check.*is back' out && on "gpu-seat-$card" && on edoras-gaming.target inactive || fail "a card that failed its check lost its model"
      serving; echo inactive > u/docker-wolf; ctl "$card" play || fail "Wolf was down"; on docker-wolf

      # The run that trains comes back first, and the model only after it.
      serving; mkdir -p "state/$card.train/queue"; echo /x > "state/$card.train/queue/1-recaps"; echo active > "u/gpu-train-$card"
      ctl "$card" play || fail "no game on a card that trains"; on "gpu-train-$card" inactive
      ctl "$card" end-game || fail "could not end a game over training"; on "gpu-train-$card"; on "gpu-seat-$card" inactive
      grep -q 'recaps carries on' out || fail "does not say the run carries on"

      ! ctl ${other.id} play || fail "played on a card without games"; grep -q 'not set up for games' out || fail "does not say why"

      # Wolf asks for all cards; on this machine that is the one with games.
      mkdir cdi; jq -n --arg a "$uuid" --arg b "$otherUuid" '{cdiVersion: "0.5.0", kind: "nvidia.com/gpu", containerEdits: {hooks: [1]},
        devices: [{name: $a, containerEdits: {n: 0}}, {name: $b, containerEdits: {n: 1}}, {name: "all", containerEdits: {n: 2}}]}' > cdi/nvidia-container-toolkit.json
      bash cdi.sh || fail "no device entry for games"
      jq -e '.kind == "fleet.games/gpu" and .devices == [{name: "all", containerEdits: {n: 0}}] and .containerEdits.hooks == [1]' cdi/fleet-games.json > /dev/null || fail "games would see another card: $(cat cdi/fleet-games.json)"
      jq '.devices = []' cdi/nvidia-container-toolkit.json > c2; mv c2 cdi/nvidia-container-toolkit.json; bash cdi.sh 2>/dev/null && [ "$(ls cdi)" = nvidia-container-toolkit.json ] || fail "a missing card would stop Docker, or games would still see the old one"
      touch $out
    ''
