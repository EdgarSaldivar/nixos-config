# Serve one chosen model on each GPU of this host, switchable while it runs.
#
# The cards are lib/gpu-seats.nix, what each may serve is lib/seat-models.nix,
# and how an engine starts is lib/engines. A card's choice is one word in
# /var/lib/gpu-seats/<id>: a model, or `free`. It survives reboots.
#
#   sudo seatctl                              the cards and their choices
#   sudo seatctl erelas-3090 serve <model>
#   sudo seatctl erelas-3090 free             stop, and stay empty after a reboot
#   sudo seatctl erelas-3090 restore          back to the default model
#   sudo seatctl erelas-3090 keep 2h          then back to what it was set to before
#   sudo seatctl erelas-3090 keep 07:00       the same, at that time; `always` cancels it
#
# Training runs wait in one queue per card. A run is a folder with a `run.sh`;
# which trainer it uses is its own business. The contract is in
# docs/operations/gpu-training.md.
#
#   sudo seatctl new <name>                  a run folder to fill in, in ~/training
#   sudo seatctl erelas-3090 train <folder> [name]   or a name in ~/training
#   sudo seatctl erelas-3090 pause            save, stop, and serve again
#   sudo seatctl erelas-3090 resume
#   sudo seatctl erelas-3090 queue
#   sudo seatctl erelas-3090 drop <name>      take a waiting or paused run out
#   sudo seatctl erelas-3090 try <name>       serve that run's result, by its try.sh
#   sudo seatctl erelas-3090 untry            stop that, and go on as before
#
# A card with games (modules/nixos/games) also takes:
#
#   sudo seatctl nardol-4090 play             save a run, stop the model, get ready for a game
#   sudo seatctl nardol-4090 end-game         and go on with what the card did before
#
# While a run is queued and not paused, the card's model server stays down. It
# returns by itself when the queue is empty.
#
# ⛔ IT NEVER TAKES A CARD FROM ANYTHING ELSE. A held job lock, or a program that
# is not ours with more than 1.5 GB on the card, stops both the command and the
# unit's own start (at boot, after a deploy, after a crash). It says who, and
# nothing is stopped to make room.
#
# nardol's models have their own module (hosts/nixos/nardol/inference.nix),
# because that server came first. Its training queue is here, and `free` and
# `keep`: `external` names the unit to stop for a run, and the command that
# switches its models.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet.gpuServe;
  listed = import ../../../lib/seat-models.nix;
  allHere =
    lib.filter (s: s.host == config.networking.hostName)
      (import ../../../lib/gpu-seats.nix).seats;
  # A card with games and nothing else needs no entry in lib/seat-models.nix.
  seats = lib.filter (s: listed ? ${s.id} || cfg.games ? ${s.id}) allHere;
  models = lib.listToAttrs (
    map (
      s:
      lib.nameValuePair s.id (
        {
          default = "";
          port = 0;
          train = false;
          trainWatts = 0;
          models = { };
        }
        // listed.${s.id} or { }
      )
    ) seats
  );
  # The cards this module runs a server on; an external one has its own unit.
  servers = lib.filter (s: models.${s.id}.models != { } && !(cfg.external ? ${s.id})) seats;
  trainers = lib.filter (s: models.${s.id}.train) seats;
  engines = {
    basalt = import ../../../lib/engines/basalt.nix;
    ninfer = import ../../../lib/engines/ninfer.nix;
    qengine = import ../../../lib/engines/qengine.nix;
    seppia = import ../../../lib/engines/seppia.nix;
    vllm = import ../../../lib/engines/vllm.nix;
  };
  stateDir = "/var/lib/gpu-seats";
  runsDir = "${config.users.users.${cfg.trainUser}.home}/training";
  unitOf = s: "gpu-seat-${s.id}";
  trainUnitOf = s: "gpu-train-${s.id}";
  externalOf =
    s:
    cfg.external.${s.id} or {
      unit = "";
      publish = "";
      switch = "";
      default = "";
    };
  # Where a tried model listens: the card's usual address.
  publishOf =
    s:
    if cfg.external ? ${s.id} then
      (externalOf s).publish
    else
      "127.0.0.1:${toString models.${s.id}.port}";
  # What `docker run --device` calls this card. nardol names its one card "all";
  # the hosts with two name theirs by UUID.
  byUuid = config.hardware.nvidia-container-toolkit.device-name-strategy == "uuid";
  deviceOf = s: "nvidia.com/gpu=${if byUuid then s.uuid else "all"}";
  # The memory of a 3090 runs hotter than nvidia-smi can show, so a run there
  # is watched through fleet.vramTemp. The other cards have no such reading.
  heatOf =
    s:
    lib.optionalString (
      s.card == "3090" && config.fleet.vramTemp.enable or false
    ) "/run/vram-temp/rtx3090";
  nvidiaSmi = "${config.hardware.nvidia.package.bin}/bin/nvidia-smi";

  # The full `docker run` for one model on one card. Published on loopback only;
  # the tailnet reaches it through `tailscale serve` below.
  runArgs =
    s: m:
    [
      "run"
      "--name=${unitOf s}"
      "--log-driver=journald"
      "--rm"
      "--pull"
      "missing"
      "--device=nvidia.com/gpu=${s.uuid}"
      "--cap-drop"
      "ALL"
      "--security-opt"
      "no-new-privileges"
    ]
    # On a small host: a hard limit, and the first to go if RAM still runs out,
    # so another model there is never the one the kernel stops.
    ++ lib.optionals (m ? ramLimit) [
      "--memory=${toString m.ramLimit}g"
      "--memory-swap=${toString m.ramLimit}g"
      "--oom-score-adj=1000"
    ]
    ++ engines.${m.engine}.containerArgs {
      publish = "127.0.0.1:${toString models.${s.id}.port}";
      inherit (cfg) modelRoot;
    } m;

  launcher =
    s:
    let
      mine = models.${s.id};
    in
    ''
      choice=$(cat ${stateDir}/${s.id} 2>/dev/null || true)
      # `free` never gets here: the unit's ExecCondition skips that start.
      fell=0
      case "''${choice:=${mine.default}}" in
        ${lib.concatStringsSep " | " (lib.attrNames mine.models)}) ;;
        *)
          # A model can leave the list while its name is still saved, after a
          # rollback for one. Serving the default beats serving nothing.
          echo "gpu-seat: unknown model '$choice'; serving ${mine.default}" >&2
          choice=${mine.default}
          fell=1
          ;;
      esac
      case "$choice" in
      ${lib.concatStringsSep "\n" (
        lib.mapAttrsToList (name: m: ''
          ${name})
            echo "gpu-seat: serving ${name} on ${m.engine}" >&2
            printf 'profile=%s\nengine=%s\nstarted=%(%s)T\nfallback=%s\n' ${name} ${m.engine} -1 "$fell" > "$RUNTIME_DIRECTORY/serving"
            exec docker ${lib.escapeShellArgs (runArgs s m)}
            ;;'') mine.models
      )}
      esac
    '';

  seatctl = pkgs.writeShellApplication {
    name = "seatctl";
    runtimeInputs = with pkgs; [
      config.systemd.package
      coreutils
      curl
      gawk
      gnugrep
      gnused
      util-linux
    ];
    text = ''
      STATE=${stateDir}
      TRAIN_USER=${lib.escapeShellArg cfg.trainUser}
      TRAIN_HOME=${lib.escapeShellArg config.users.users.${cfg.trainUser}.home}
      RUNS=${lib.escapeShellArg runsDir}
      SEATS="${lib.concatMapStringsSep " " (s: s.id) seats}"
      load() {
        locks=()
        case "$1" in
        ${lib.concatMapStringsSep "\n" (s: ''
          ${s.id})
            uuid=${s.uuid}
            device=${deviceOf s}
            port=${toString models.${s.id}.port}
            default=${if (externalOf s).switch != "" then (externalOf s).default else models.${s.id}.default}
            switch=${lib.escapeShellArg (externalOf s).switch}
            models="${lib.concatStringsSep " " (lib.attrNames models.${s.id}.models)}"
            trains=${if models.${s.id}.train then "1" else "0"}
            watts=${toString models.${s.id}.trainWatts}
            heat=${lib.escapeShellArg (heatOf s)}
            publish=${lib.escapeShellArg (publishOf s)}
            external=${lib.escapeShellArg (externalOf s).unit}
            record=${
              lib.escapeShellArg (toString (config.fleet.gpuSeats.seats.${s.id} or { }).servingFile or "")
            }
            games=${lib.escapeShellArg (cfg.games.${s.id} or { name = ""; }).name}
            gate=(${lib.escapeShellArgs (cfg.games.${s.id} or { gate = [ ]; }).gate})
            locks=(${lib.escapeShellArgs s.locks})
            ;;'') seats}
          *) echo "no card '$1' here to control; this host has: $SEATS" >&2; exit 2 ;;
        esac
        seat=$1
        unit=''${external:-gpu-seat-$1}
        # Is there a model server to stop for a run, and to bring back after it?
        served="$models$external"
        external_s=600
        [ -z "$external" ] || external_s=900
        tunit=gpu-train-$1
        tdir=$STATE/$1.train
      }
      # A saved name that left the list counts as no choice, as in the launcher.
      chosen() {
        local c
        c=$(cat "$STATE/$seat" 2>/dev/null || true)
        # That command keeps the model's name itself; only `free` is ours.
        if [ -n "$switch" ] && [ "$c" != free ]; then "$switch" current; return; fi
        case " $models free " in *" ''${c:-?} "*) echo "$c" ;; *) echo "$default" ;; esac
      }
      # A new choice ends a timed one, and remembers what it replaced.
      save() {
        local old
        # The timer only ends the choice it read: someone may have just made another.
        if [ -n "''${SEAT_STILL:-}" ] && [ "$(cat "$STATE/$seat.until" 2>/dev/null || true)" != "$SEAT_STILL" ]; then
          echo "$seat: changed meanwhile; left as it is"; exit 1
        fi
        old=$(chosen)
        mkdir -p "$STATE"
        [ "$old" = "$1" ] || echo "$old" > "$STATE/$seat.before"
        echo "$1" > "$STATE/$seat"
        rm -f "$STATE/$seat.until"
        acted=1
      }
      # What a timed choice goes back to.
      before() {
        local b
        b=$(cat "$STATE/$seat.before" 2>/dev/null || true)
        [ -n "$b" ] && [ "$b" != "$(chosen)" ] || b=$default
        [ "$b" != "$(chosen)" ] || b=free
        echo "$b"
      }
      # What changed here and when, for the menu: time, card, what, which, result, who.
      note() {
        mkdir -p "$STATE"
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$seat" "$1" "$2" "$3" "''${SEAT_BY:-you}" >> "$STATE/history"
        if [ "$(wc -l < "$STATE/history")" -gt 400 ]; then
          tail -n 200 "$STATE/history" > "$STATE/.history" && mv "$STATE/.history" "$STATE/history"
        fi
      }
      # An external unit with a model list has just the one, and records nothing.
      serving() { if [ -n "$switch" ]; then sed -n "s/^$1=//p" "$record" 2>/dev/null || true; elif [ -n "$external" ]; then echo "$models"; else sed -n "s/^$1=//p" "/run/$unit/serving" 2>/dev/null || true; fi; }

      # The queue is one file per run, named <number>-<name>, holding its folder.
      runs() { local f; for f in "$tdir"/queue/*; do [ -f "$f" ] && basename "$f"; done; true; }
      next_run() { runs | sort -n | head -n 1; }
      run_name() { echo "''${1#*-}"; }
      # The folder whose finished model is being tried, or nothing.
      trying() { cat "$tdir/try" 2>/dev/null || true; }
      # The run that has or is about to get this card, or nothing.
      training() { if [ -s "$tdir/try" ]; then basename "$(trying)"; elif [ ! -e "$tdir/paused" ]; then run_name "$(next_run)"; fi; }
      not_trying() {
        [ ! -s "$tdir/try" ] || { echo "$seat is trying $(training); stop that first. Nothing was changed." >&2; exit 1; }
      }
      # "$want" as a folder that has an executable $1. A bare name is one in
      # RUNS, which is also what the menu offers.
      run_folder() {
        case "$want" in "" | . | .. | */*) ;; *) want=$RUNS/$want ;; esac
        folder=$(realpath -e "''${want:-/nonexistent}" 2>/dev/null) || { echo "no such folder: '$want'" >&2; exit 2; }
        [ -x "$folder/$1" ] || { echo "$folder has no executable $1" >&2; exit 2; }
      }

      # Who else has this card, or nothing. Our own server is not "else".
      other_user() {
        local l
        for l in "''${locks[@]}"; do
          # Shared and instant: it fails only while a job holds the lock. Opened
          # here, for reading: flock itself opens with O_CREAT, which the kernel
          # refuses even to root for another user's file in /tmp
          # (fs.protected_regular), and that looked like a held lock.
          if [ -e "$l" ] && ! flock -n -s 8 8< "$l"; then
            echo "a job holds $(basename "$(dirname "$l")")/$(basename "$l")"
            return
          fi
        done
        [ "$(systemctl show -P ActiveState "$unit")" = active ] && return
        foreign_program
      }
      foreign_program() {
        local pid
        pid=$(${nvidiaSmi} --query-compute-apps=gpu_uuid,pid,used_memory --format=csv,noheader,nounits 2>/dev/null |
          awk -F', *' -v u="$uuid" '$1 == u && $3 + 0 >= 1536 { print $2; exit }') || true
        [ -z "$pid" ] || echo "another program is using it: $(cat "/proc/$pid/comm" 2>/dev/null || echo unknown) (pid $pid)"
      }

      # Everything on the card, games too: those are not compute programs.
      empty_card() {
        local used
        used=$(${nvidiaSmi} -i "$uuid" --query-gpu=memory.used --format=csv,noheader,nounits 2>/dev/null) || return 1
        [[ "$used" =~ ^[0-9]+$ ]] && [ "$used" -lt 1536 ]
      }
      # Closed while a game has, or is getting, the card.
      gate_open() { [ "''${#gate[@]}" = 0 ] || "''${gate[@]}" >/dev/null 2>&1; }

      wait_ready() {
        local state
        # Ten minutes, or fifteen for another module's server: vLLM is slow.
        for _ in $(seq $((external_s / 2))); do
          state=$(systemctl show -P ActiveState "$unit")
          case "$state" in failed | inactive) break ;; esac
          if [ "$state" = active ] && curl -fsS -m 2 "http://127.0.0.1:$port/v1/models" >/dev/null 2>&1; then
            echo "$seat: serving $(serving profile)"
            return 0
          fi
          sleep 2
        done
        echo "$seat: $1 did not start; see: journalctl -u $unit" >&2
        return 1
      }

      show_queue() {
        local r state=waiting
        ! grep -qsx state=training "/run/$tunit/current" || state=training
        [ ! -e "$tdir/paused" ] || state=paused
        for r in $(runs | sort -n); do
          echo "  $state: $(run_name "$r") ($(cat "$tdir/queue/$r"))"
          state=waiting
        done
      }

      if [ $# = 0 ]; then
        for s in $SEATS; do
          load "$s"
          if [ -n "$models" ]; then
            echo "$seat: $(chosen) ($(systemctl show -P ActiveState "$unit"))"
            for m in $models; do echo "  $m"; done
          else
            echo "$seat: $([ "$trains" = 1 ] && echo training || echo games)''${external:+; its models are switched with their own command}"
          fi
          show_queue
        done
        exit 0
      fi

      if [ "$1" = new ]; then
        name=''${2:-}
        [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,47}$ ]] || { echo "usage: seatctl new <name>: letters, digits, '.', '_' and '-', up to 48" >&2; exit 2; }
        [ ! -e "$RUNS/$name" ] || { echo "$RUNS/$name is already there" >&2; exit 1; }
        mkdir -p "$RUNS/$name"
        # Not executable yet: until it is, the menu does not offer the run.
        for f in run.sh seat_run.py try.sh prove.py; do install -m 644 "${../../../pkgs/seat-run}/$f" "$RUNS/$name/"; done
        if [ "$(id -u)" = 0 ]; then
          group=$(id -g "$TRAIN_USER")
          chown "$TRAIN_USER:$group" "$RUNS"
          chown -R "$TRAIN_USER:$group" "$RUNS/$name"
        fi
        echo "$RUNS/$name is ready to fill in; run.sh says how"
        exit 0
      fi

      if [ "$1" = run-timed ]; then
        # The unit that ends timed choices. Always running, so that setting one
        # never races with it stopping.
        while :; do
          for f in "$STATE"/*.until; do
            [ -s "$f" ] || continue
            s=$(basename "$f" .until)
            case " $SEATS " in *" $s "*) ;; *) continue ;; esac
            read -r at back < "$f" || continue
            [[ "$at" =~ ^[0-9]+$ ]] && [ "$(date +%s)" -ge "$at" ] || continue
            rc=0
            SEAT_BY=timer SEAT_STILL="$at $back" "$BASH" "$0" "$s" end-timed "$back" || rc=$?
            # 75 is "not yet": a job has the card. Any other end is the end of
            # it, unless a new one was set meanwhile.
            [ "$rc" = 75 ] || [ "$(cat "$f" 2>/dev/null || true)" != "$at $back" ] || rm -f "$f"
          done
          sleep 30
        done
      fi

      load "$1"
      verb=''${2:-}
      want=''${3:-}
      [ "$verb" != restore ] || { verb=serve; want=$default; }
      [ "$verb/$want" != serve/free ] || verb=free
      acted=
      case "$verb" in
        serve | free | keep)
          [ -n "$models$switch" ] || { echo "$seat has no models to switch here" >&2; exit 2; } ;;
        train | pause | resume | drop | queue | try | untry)
          [ "$trains" = 1 ] || { echo "$seat does not take training runs" >&2; exit 2; } ;;
        play | end-game)
          [ -n "$games" ] || { echo "$seat is not set up for games" >&2; exit 2; } ;;
      esac
      # A refusal changed nothing, so it is not history. What nardol's own
      # command changes, it notes itself.
      case "$verb" in
        serve) [ -n "$switch" ] || trap 'rc=$?; [ -z "$acted" ] || note serve "$want" "$([ "$rc" = 0 ] && echo ok || echo failed)"' EXIT ;;
        free | train | pause | resume | try | untry) trap 'rc=$?; [ "$rc" != 0 ] || note "$verb" "$(basename "$want")" ok' EXIT ;;
      esac
      case "$verb" in
        train)
          run_folder run.sh
          name=''${4:-$(basename "$folder")}
          [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,47}$ ]] || { echo "a run's name takes letters, digits, '.', '_' and '-', up to 48" >&2; exit 2; }
          for r in $(runs); do
            if [ "$(run_name "$r")" = "$name" ] || [ "$(cat "$tdir/queue/$r")" = "$folder" ]; then
              echo "$seat: $name is already queued" >&2; exit 1
            fi
          done
          mkdir -p "$tdir/queue"
          echo "$folder" > "$tdir/.new"
          mv "$tdir/.new" "$tdir/queue/$(date +%s%N)-$name"
          if [ -e "$tdir/paused" ]; then
            echo "$seat: $name is queued; training here is paused (resume to start)"
          else
            systemctl start "$tunit"
            echo "$seat: $name is queued"
            show_queue
          fi
          ;;
        try)
          run_folder try.sh
          not_trying
          case "$(systemctl show -P ActiveState "$tunit")/$(sed -n 's/^state=//p' "/run/$tunit/current" 2>/dev/null)" in
            active/held) ;; # just finished a run, and holding the next one back for this
            active/training) echo "$seat is training $(training); pause it first. Nothing was changed." >&2; exit 1 ;;
            active/* | activating/* | deactivating/*) echo "$seat: the training queue is waiting for the card or letting go of it; try again later" >&2; exit 1 ;;
            *)
              gate_open || { echo "$seat: a game has the card. Nothing was changed." >&2; exit 1; }
              who=$(other_user)
              if [ -n "$who" ]; then echo "$seat is busy: $who. Nothing was changed." >&2; exit 1; fi
              ;;
          esac
          mkdir -p "$tdir"
          echo "$folder" > "$tdir/.new"
          mv "$tdir/.new" "$tdir/try"
          systemctl reset-failed "$tunit" 2>/dev/null || true
          systemctl start "$tunit"
          name=$(basename "$folder")
          echo "$seat: loading $name..."
          for _ in $(seq 900); do
            if [ "$(trying)" != "$folder" ]; then
              echo "$seat: $name did not load, or is no different from its base; see: journalctl -u $tunit" >&2
              exit 1
            fi
            if grep -qsx state=trying "/run/$tunit/current"; then echo "$seat: trying $name"; exit 0; fi
            sleep 2
          done
          echo "$seat: $name is still loading; see: journalctl -u $tunit" >&2; exit 1
          ;;
        untry)
          [ -s "$tdir/try" ] || { echo "$seat: nothing is being tried" >&2; exit 1; }
          name=$(training)
          rm "$tdir/try"
          # The queue sees that, stops it, and goes on with what is waiting.
          for _ in $(seq 60); do
            grep -qsxE 'state=(loading|trying)' "/run/$tunit/current" || break
            sleep 1
          done
          echo "$seat: stopped trying $name"
          ;;
        pause)
          not_trying
          [ -n "$(next_run)" ] || { echo "$seat: nothing is training" >&2; exit 1; }
          : > "$tdir/paused" # a pause of its own says why in here
          echo "$seat: saving $(run_name "$(next_run)")..."
          # Waits for the run to save. The unit's last step brings the model back.
          systemctl stop "$tunit"
          echo "$seat: paused"
          ;;
        resume)
          not_trying
          rm -f "$tdir/paused"
          [ -n "$(next_run)" ] || { echo "$seat: nothing is waiting"; exit 0; }
          systemctl reset-failed "$tunit" 2>/dev/null || true
          systemctl start "$tunit"
          echo "$seat: $(run_name "$(next_run)") carries on"
          ;;
        drop)
          for r in $(runs); do
            [ "$(run_name "$r")" = "$want" ] || continue
            if [ "$r" = "$(next_run)" ] && [ ! -e "$tdir/paused" ]; then
              echo "$seat: $want has the card; pause it first" >&2; exit 1
            fi
            rm "$tdir/queue/$r"
            [ -n "$(next_run)" ] || rm -f "$tdir/paused"
            echo "$seat: $want is out of the queue; its folder was not touched"
            exit 0
          done
          echo "$seat: no run '$want' in the queue" >&2; exit 1
          ;;
        queue) show_queue ;;
        may-train) [ -n "$(training)" ] ;;
        who-trains) training ;;
        training-now) ! grep -qsx state=training "/run/$tunit/current" || sed -n 's/^name=//p' "/run/$tunit/current" ;;
        may-load)
          # For a model server that is not ours: 1 skips its start.
          if [ "$(cat "$STATE/$seat" 2>/dev/null || true)" = free ]; then echo "$seat is set to free"; exit 1; fi
          who=$(training)
          if [ -n "$who" ]; then echo "not loading a model: $who has the card for training"; exit 1; fi
          ;;
        after-train)
          # systemd runs this after a skipped start too, when nothing was stopped.
          [ "''${SERVICE_RESULT:-}" != exec-condition ] || exit 0
          rm -f "/run/$tunit/current" "$tdir/try"
          if [ -s "/run/$tunit/watts" ]; then
            ${nvidiaSmi} -i "$uuid" -pl "$(cat "/run/$tunit/watts")" || true
            rm -f "/run/$tunit/watts"
          fi
          # The card goes back to its model, unless it is free or still queued for.
          # Not when a game just took it: that start would be killed at once, and
          # leave the unit marked as failed.
          if [ -n "$served" ] && gate_open; then systemctl start --no-block "$unit" || true; fi
          ;;
        run-queue)
          # The training unit's main process. It holds the card's locks for the
          # whole queue, so nothing slips in between two runs.
          stopping=0
          child=
          trap 'stopping=1; [ -z "$child" ] || kill -TERM "$child" 2>/dev/null || true' TERM
          say() { printf 'name=%s\nstate=%s\npercent=%s\nleft_s=%s\n' "$1" "$2" "$3" "$4" > "/run/$tunit/.new" && mv "/run/$tunit/.new" "/run/$tunit/current"; }
          pause_for() { sleep "$1" & wait $! || true; }
          wait_for() { until "$@"; do [ "$stopping" = 0 ] || exit 0; pause_for 5; done; }
          say "$(training)" waiting "" ""
          wait_for gate_open
          held=()
          for l in "''${locks[@]}"; do
            [ -e "$l" ] || continue
            exec {fd}< "$l"
            wait_for flock -n "$fd"
            held+=("$fd")
          done
          # Again: the locks can take hours. From here a game stops this unit.
          wait_for gate_open
          # Only now does the model leave: until here someone else had the card.
          [ -z "$served" ] || systemctl stop "$unit"
          wait_for empty_card
          systemd-inhibit --what=sleep --who=training --why="a training run has the GPU" --mode=block sleep infinity &
          if [ "$watts" != 0 ]; then
            ${nvidiaSmi} -i "$uuid" --query-gpu=power.limit --format=csv,noheader,nounits | cut -d. -f1 > "/run/$tunit/watts"
            ${nvidiaSmi} -i "$uuid" -pl "$watts" || true
          fi
          # Starts a folder's script as the login user, and sets `child`. The
          # locks are not inherited: a stray process of the run would hold them.
          start_in() {
            (
              for fd in "''${held[@]}"; do exec {fd}<&-; done
              cd "$1"
              exec setpriv --reuid="$TRAIN_USER" --regid="$(id -g "$TRAIN_USER")" --init-groups \
                env -i HOME="$TRAIN_HOME" USER="$TRAIN_USER" LOGNAME="$TRAIN_USER" \
                PATH=/run/wrappers/bin:/run/current-system/sw/bin \
                CUDA_VISIBLE_DEVICES="$uuid" SEAT_GPU="$uuid" SEAT_DEVICE="$device" SEAT_LOCK_HELD=1 SEAT_PUBLISH="$publish" "./$2"
            ) &
            child=$!
            [ "$stopping" = 0 ] || kill -TERM "$child" 2>/dev/null || true
          }
          # Serves a finished run until it is told to stop or ends by itself. Its
          # try.sh says `ready` only once the model has proved to be the new one.
          try_model() {
            folder=$(trying)
            name=$(basename "$folder")
            rm -f "$folder/ready"
            echo "trying $name in $folder"
            say "$name" loading "" ""
            start_in "$folder" try.sh
            while kill -0 "$child" 2>/dev/null; do
              if [ "$stopping" = 1 ] || [ "$(trying)" != "$folder" ]; then kill -TERM "$child" 2>/dev/null || true
              elif [ -e "$folder/ready" ]; then say "$name" trying "" ""; fi
              pause_for 2
            done
            rc=0
            wait "$child" || rc=$?
            child=
            if [ "$stopping" = 0 ] && [ "$(trying)" = "$folder" ]; then
              echo "$name ended by itself with $rc" >&2
              rm "$tdir/try"
            fi
          }
          hold=
          while [ "$stopping" = 0 ]; do
            if [ -s "$tdir/try" ]; then hold=; try_model; continue; fi
            [ ! -e "$tdir/paused" ] || break
            r=$(next_run)
            [ -n "$r" ] || break
            # A run that can be tried just finished: ten minutes to do that
            # before the next one takes the card.
            if [ -n "$hold" ]; then
              say "$hold" held 100 ""
              hold=
              for _ in $(seq 120); do
                if [ "$stopping" = 1 ] || [ -s "$tdir/try" ] || [ -e "$tdir/paused" ]; then break; fi
                pause_for 5
              done
              continue
            fi
            folder=$(cat "$tdir/queue/$r")
            name=$(run_name "$r")
            echo "training $name in $folder"
            say "$name" training "" ""
            start_in "$folder" run.sh
            began=$(date +%s)
            first=
            hot=0
            while kill -0 "$child" 2>/dev/null; do
              # `progress` holds "<step> <steps>". The time left is judged from
              # the steps made since this start, so a resumed run is not off.
              if read -r step all _ 2>/dev/null < "$folder/progress" && [[ "$step $all" =~ ^[0-9]{1,9}\ [1-9][0-9]{0,8}$ ]]; then
                : "''${first:=$step}"
                left=
                [ "$step" -le "$first" ] || left=$(( ($(date +%s) - began) * (all - step) / (step - first) ))
                say "$name" "$([ "$stopping" = 0 ] && echo training || echo saving)" $(( step * 100 / all )) "$left"
              fi
              # A minute at 98 C or more: two over the monitor's "hot" line, and
              # under the 110 C where the card slows itself down.
              if [ -n "$heat" ] && t=$(cat "$heat" 2>/dev/null) && [[ "$t" =~ ^[0-9]{1,3}$ ]] && [ "$t" -ge 98 ]; then hot=$((hot + 1)); else hot=0; fi
              if [ "$hot" -ge 12 ] && [ "$stopping" = 0 ]; then
                echo "$name: the card's memory stayed at 98 C or more for a minute ($t C now); pausing it" >&2
                echo "its memory was too hot" > "$tdir/paused"
                # The same way out as a pause by hand, with its time limit.
                systemctl stop --no-block "$tunit"
              fi
              pause_for 5
            done
            rc=0
            wait "$child" || rc=$?
            child=
            if [ "$rc" = 0 ]; then
              mkdir -p "$tdir/done"; mv "$tdir/queue/$r" "$tdir/done/$r"
              echo "$name finished"
              [ ! -x "$folder/try.sh" ] || hold=$name
            elif [ "$stopping" = 1 ]; then
              # Not finished, so it stays first in the queue.
              if [ "$rc" = 85 ]; then echo "$name saved"; else
                echo "$name stopped with $rc, not 85: it may go back to an earlier save" >&2
              fi
            else
              mkdir -p "$tdir/failed"; mv "$tdir/queue/$r" "$tdir/failed/$r"
              echo "$name failed with $rc; the queue goes on" >&2
            fi
          done
          ;;
        chose)
          # From a card's own switch command, before it writes the new name.
          save "$want"
          ;;
        choice) chosen ;;
        who-else) other_user ;;
        noted) note "$want" "''${4:-}" "''${5:-ok}" ;;
        keep)
          now=$(date +%s)
          case "$want" in
            always) rm -f "$STATE/$seat.until"; echo "$seat stays as it is until you change it"; exit 0 ;;
            [1-9]h | [1-9][0-9]h) at=$((now + ''${want%h} * 3600)) ;;
            [0-2][0-9]:[0-5][0-9])
              at=$(date -d "$want" +%s) || exit 2
              [ "$at" -gt "$now" ] || at=$(date -d "tomorrow $want" +%s) ;;
            *) echo "usage: seatctl $seat keep <hours>h | HH:MM | always" >&2; exit 2 ;;
          esac
          back=$(before)
          mkdir -p "$STATE"
          printf '%s %s\n' "$at" "$back" > "$STATE/.until"
          mv "$STATE/.until" "$STATE/$seat.until"
          echo "$seat: $(chosen) until $(date -d "@$at" '+%a %H:%M'), then $back"
          ;;
        end-timed)
          if [ -s "$tdir/try" ]; then exit 75; fi
          # After training the card takes up its choice by itself.
          if [ -z "$switch" ] && [ -n "$(training)" ]; then save "$want"; note serve "$want" ok; exit 0; fi
          if [ "$want" != free ] && [ -z "$(training)" ] && gate_open && [ -n "$(other_user)" ]; then exit 75; fi
          echo "$seat: its time is up; back to $want"
          exec "$BASH" "$0" "$seat" serve "$want"
          ;;
        serve)
          # nardol's own command also knows its games and its tried models.
          if [ -n "$switch" ]; then
            not_trying
            [[ "$want" =~ ^[a-z0-9][a-z0-9.-]{0,39}$ ]] || { echo "bad model name" >&2; exit 2; }
            if [ -z "$(training)" ] && gate_open; then
              who=$(other_user)
              if [ -n "$who" ]; then echo "$seat is busy: $who. Nothing was changed." >&2; exit 1; fi
            fi
            "$switch" switch "$want"
            # It leaves a server that was stopped by hand alone. This was asked to
            # serve, so start it; the unit itself refuses during a game.
            if gate_open && [ -z "$(training)" ] && [ "$(systemctl show -P ActiveState "$unit")" != active ]; then
              systemctl reset-failed "$unit" 2>/dev/null || true
              systemctl start "$unit"
              port=$publish
              wait_ready "$want" || { note serve "$want" failed; exit 1; }
            fi
            exit 0
          fi
          case " $models " in
            *" $want "*) [ -n "$want" ] ;;
            *) echo "$seat cannot serve '$want'; it has: $models" >&2; exit 2 ;;
          esac
          not_trying
          who=$(training)
          if [ -n "$who" ]; then echo "$seat is training $who; pause it first. Nothing was changed." >&2; exit 1; fi
          if ! gate_open; then
            save "$want"
            echo "$seat: recorded $want; a game is on, and it loads when that ends"
            exit 0
          fi
          who=$(other_user)
          if [ -n "$who" ]; then echo "$seat is busy: $who. Nothing was changed." >&2; exit 1; fi
          if [ "$(systemctl show -P ActiveState "$unit")" = active ] && [ "$(serving profile)" = "$want" ]; then
            save "$want"
            acted=
            echo "$seat: already serving $want"
            exit 0
          fi
          save "$want"
          # A unit that hit its restart limit refuses every start until this.
          systemctl reset-failed "$unit" 2>/dev/null || true
          systemctl restart "$unit"
          wait_ready "$want"
          ;;
        free)
          not_trying
          save free
          systemctl stop "$unit"
          systemctl reset-failed "$unit" 2>/dev/null || true
          who=$(training)
          if [ -n "$who" ]; then echo "$seat: no model will load here; $who keeps training (pause stops it)"; else echo "$seat: free"; fi
          ;;
        play)
          # Was the card ours, with a model or a run? Otherwise what holds it is
          # someone's job, and a model must not load on top of that.
          ours=$(training)
          case "$(systemctl show -P ActiveState "$unit")" in inactive | failed) ;; *) ours=1 ;; esac
          give_back() { if "$BASH" "$0" "$seat" end-game >&2; then echo "$seat: $1. What it did before is back." >&2; else echo "$seat: $1, and what it did before did not come back" >&2; fi; }
          # The target's handover stops what has the card, after a run has saved,
          # and proves that it is free. Starting it waits for all of that.
          if ! systemctl start "$games-gaming.target"; then
            systemctl status "$games-gpu-handover" --no-pager -n 15 >&2 || true
            if ! systemctl is-failed --quiet "$games-gpu-handover"; then
              echo "$seat: could not get the card ready for a game" >&2
            elif [ -n "$ours" ]; then
              give_back "something still holds the card, so no game"
            else
              # Only the claim goes. Stopping the target would load the model.
              systemctl stop "$games-gpu-handover"
              systemctl reset-failed "$games-gpu-handover" 2>/dev/null || true
              who=$(other_user)
              echo "$seat: no game: ''${who:-something still holds the card}. Nothing was changed." >&2
            fi
            exit 1
          fi
          # ⛔ THE VERIFIER, NEVER THE READINESS GATE. That one reports its check
          # at boot for ever, and restarting it stops Wolf and any stream. See
          # modules/nixos/games/wolf/readiness-assertions.nix.
          if ! systemctl start --wait "$games-gaming-verify"; then
            systemctl status "$games-gaming-verify" --no-pager -n 15 >&2 || true
            give_back "the card failed its check, so it cannot stream a game"
            exit 1
          fi
          systemctl is-active --quiet docker-wolf || systemctl start docker-wolf || { give_back "could not start Wolf, which streams the games"; exit 1; }
          echo "$seat is ready for a game"
          ;;
        end-game)
          systemctl stop "$games-gaming.target"
          # Also a claim left by a Play that failed or was cut short.
          systemctl stop "$games-gpu-handover"
          systemctl reset-failed "$games-gpu-handover" 2>/dev/null || true
          who=$(training)
          if [ -n "$who" ]; then
            systemctl start "$tunit"
            echo "$seat: the game is over; $who carries on training"
          elif [ -z "$served" ] || [ "$(chosen)" = free ]; then
            echo "$seat: the game is over; the card is free"
          else
            systemctl reset-failed "$unit" 2>/dev/null || true
            systemctl start "$unit"
            [ -z "$external" ] || port=''${publish##*:}
            wait_ready "$(chosen)"
          fi
          ;;
        may-start)
          # The unit's ExecCondition: 1 skips the start without failing it.
          gate_open || { echo "not starting $seat: a game has the card"; exit 1; }
          if [ "$(chosen)" = free ]; then echo "$seat is set to free"; exit 1; fi
          who=$(training)
          if [ -n "$who" ]; then echo "not starting $seat: $who has the card for training"; exit 1; fi
          who=$(other_user)
          if [ -n "$who" ]; then echo "not starting $seat: $who"; exit 1; fi
          ;;
        *) echo "usage: seatctl [new <name> | <card> serve <model> | free | restore | keep <hours>h, HH:MM or always | train <folder> [name] | pause | resume | drop <name> | queue | try <folder> | untry | play | end-game]" >&2; exit 2 ;;
      esac
    '';
  };
in
{
  options.fleet.gpuServe = {
    enable = lib.mkEnableOption "switchable model serving on this host's GPUs";
    modelRoot = lib.mkOption {
      type = lib.types.str;
      default = "/srv/models";
      example = "/srv/models";
      description = "The host folder every model path in lib/seat-models.nix is relative to.";
    };
    trainUser = lib.mkOption {
      type = lib.types.str;
      default = "edgar";
      description = "Who training runs run as.";
    };
    external = lib.mkOption {
      default = { };
      description = ''
        Cards whose model server is another module's unit. The training queue stops and starts it,
        and `free` and `restore` do too when lib/seat-models.nix lists its model. That unit then
        needs `<command> <card> may-start` as an ExecCondition, to stay empty after a reboot.
      '';
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            unit = lib.mkOption {
              type = lib.types.str;
              description = "The model server, stopped for a run and started after it.";
            };
            switch = lib.mkOption {
              type = lib.types.str;
              default = "";
              description = ''
                A command with its own list of models for this card, taking `current` and
                `switch <model>`. It must call `<command> <card> chose <model>` before it
                records a model. Empty when lib/seat-models.nix has the list.
              '';
            };
            default = lib.mkOption {
              type = lib.types.str;
              default = "";
              description = "The default model of `switch`.";
            };
            publish = lib.mkOption {
              type = lib.types.str;
              default = "";
              example = "8000";
              description = "The host side of `docker run -p` that a tried model takes, as the unit's own.";
            };
          };
        }
      );
    };
    games = lib.mkOption {
      default = { };
      description = "Cards that games may take. modules/nixos/games fills this in.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "What the gaming units start with: <name>-gaming.target.";
            };
            gate = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              description = "A command that fails while a game has, or is getting, the card.";
            };
          };
        }
      );
    };
    package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = seatctl;
      defaultText = lib.literalMD "the `seatctl` command for this host";
      description = "seatctl, for the units of other modules.";
    };
    command = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = "/run/current-system/sw/bin/seatctl";
      description = "seatctl for a model server's ExecCondition: a path that stays the same when seatctl changes.";
    };
    after = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Units a server starts after, such as the card's power cap.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = seats != [ ];
        message = "fleet.gpuServe: ${config.networking.hostName} has no card in lib/seat-models.nix, or with games";
      }
      {
        assertion = trainers == [ ] || byUuid || lib.length allHere == 1;
        message = "fleet.gpuServe: with two cards, containers must name them by UUID (device-name-strategy)";
      }
      {
        assertion = lib.all (s: lib.length (lib.attrNames models.${s.id}.models) <= 1) (
          lib.filter (s: cfg.external ? ${s.id}) seats
        );
        message = "fleet.gpuServe: a card with another module's unit can only list that unit's one model";
      }
      {
        assertion = lib.all (s: publishOf s != "") trainers;
        message = "fleet.gpuServe: a card that trains needs an address for the models tried on it (external.<card>.publish)";
      }
    ];

    environment.systemPackages = [ seatctl ];

    systemd.services =
      lib.listToAttrs (
        map (
          s:
          lib.nameValuePair (unitOf s) {
            description = "Model server on the ${s.card}";
            wantedBy = [ "multi-user.target" ];
            wants = [ "network-online.target" ];
            requires = [ "docker.service" ];
            after = [
              "docker.service"
              "docker.socket"
              "network-online.target"
              "nvidia-persistenced.service"
              "nvidia-container-toolkit-cdi-generator.service"
            ]
            ++ cfg.after;
            path = [
              config.virtualisation.docker.package
              pkgs.coreutils
            ];
            preStart = "docker rm -f ${unitOf s} || true";
            script = launcher s;
            preStop = "docker stop ${unitOf s} || true";
            postStop = "docker rm -f ${unitOf s} || true";
            # [Unit] options, not serviceConfig: see nardol's inference.nix.
            startLimitBurst = 5;
            startLimitIntervalSec = 600;
            serviceConfig = {
              # By its installed path, so that a change to seatctl alone does not
              # restart, and so unload, every model at the next deploy.
              ExecCondition = "${cfg.command} ${s.id} may-start";
              Restart = "on-failure";
              RestartSec = "30s";
              TimeoutStartSec = 0;
              TimeoutStopSec = 120;
              RuntimeDirectory = unitOf s;
              # SIGTERM and SIGKILL on a requested stop are clean exits.
              SuccessExitStatus = "143 137";
              # Killed for memory also ends in 137. It must come back, or the
              # card would just look free. A stop that was asked for never restarts.
              RestartForceExitStatus = "137";
            };
          }
        ) servers
      )
      // lib.listToAttrs (
        map (
          s:
          lib.nameValuePair (trainUnitOf s) {
            description = "Training queue of the ${s.card}";
            # At boot too: a run that was going carries on from its last save.
            wantedBy = [ "multi-user.target" ];
            wants = [ "network-online.target" ];
            after = [
              "docker.service"
              "network-online.target"
              "nvidia-persistenced.service"
              "nvidia-container-toolkit-cdi-generator.service"
            ]
            ++ cfg.after;
            # A deploy must not interrupt hours of work.
            restartIfChanged = false;
            startLimitBurst = 5;
            startLimitIntervalSec = 600;
            serviceConfig = {
              ExecCondition = "${seatctl}/bin/seatctl ${s.id} may-train";
              ExecStart = "${seatctl}/bin/seatctl ${s.id} run-queue";
              ExecStopPost = "${seatctl}/bin/seatctl ${s.id} after-train";
              # Only the queue is told to stop; it tells the run, which saves.
              KillMode = "mixed";
              TimeoutStopSec = "15min";
              Restart = "on-failure";
              RestartSec = "30s";
              RuntimeDirectory = trainUnitOf s;
            };
          }
        ) trainers
      )
      // {
        # Ends timed choices (`seatctl <card> keep`). On the host, so that it works
        # with the Mac asleep; the time is in a file, so a reboot does not lose it.
        gpu-seat-timed = {
          description = "Put GPU cards back when their timed choice ends";
          wantedBy = [ "multi-user.target" ];
          after = [
            "docker.service"
            "network-online.target"
          ];
          wants = [ "network-online.target" ];
          serviceConfig = {
            ExecStart = "${seatctl}/bin/seatctl run-timed";
            Restart = "always";
            RestartSec = "30s";
          };
        };
      }
      // lib.optionalAttrs (servers != [ ]) {
        # The same shape as edoras's vllm-tailnet-serve: plain HTTP inside
        # WireGuard, on the tailnet addresses only. The engines have no login.
        gpu-serve-tailnet = {
          description = "Offer this host's model servers to the tailnet";
          wantedBy = [ "multi-user.target" ];
          requires = [ "tailscaled.service" ];
          after = [ "tailscaled.service" ];
          partOf = [ "tailscaled.service" ];
          path = [ pkgs.tailscale ];
          script = lib.concatMapStringsSep "\n" (
            s:
            let
              port = toString models.${s.id}.port;
            in
            "tailscale serve --bg --tcp=${port} tcp://127.0.0.1:${port}"
          ) servers;
          preStop = lib.concatMapStringsSep "\n" (
            s: "tailscale serve --tcp=${toString models.${s.id}.port} off || true"
          ) servers;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            Restart = "on-failure";
            RestartSec = "10s";
          };
        };
      };

    fleet.gpuSeats.historyFile = "${stateDir}/history";
    fleet.gpuSeats.seats = lib.listToAttrs (
      map (
        s:
        lib.nameValuePair s.id (
          lib.optionalAttrs (lib.elem s servers) {
            inferenceUnit = "${unitOf s}.service";
            healthUrl = "http://127.0.0.1:${toString models.${s.id}.port}/v1/models";
            servingFile = "/run/${unitOf s}/serving";
          }
          // lib.optionalAttrs (models.${s.id}.models != { } || (externalOf s).switch != "") {
            choiceFile = "${stateDir}/${s.id}";
          }
          // lib.optionalAttrs models.${s.id}.train {
            trainFile = "/run/${trainUnitOf s}/current";
            trainDir = "${stateDir}/${s.id}.train";
            inherit runsDir;
          }
        )
      ) seats
    );
  };
}
