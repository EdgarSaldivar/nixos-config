{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:

# Switchable model serving outside nardol: lib/seat-models.nix, the engine files
# it names, and modules/nixos/fleet/gpu-serve.nix. The built `seatctl` and the
# unit's own start step run here against fakes, because the rule that matters
# most, never taking a card from something else, is behaviour and not text.
let
  seats = (import ../lib/gpu-seats.nix).seats;
  allModels = import ../lib/seat-models.nix;
  # A card can be for training only; the rest of the serving rules skip it.
  # So is a card whose one model is another module's unit: it names no engine.
  external = lib.filterAttrs (
    _: s: s.models != { } && lib.any (m: !(m ? engine)) (lib.attrValues s.models)
  ) allModels;
  models = lib.filterAttrs (id: s: s.models != { } && !(external ? ${id})) allModels;
  # Its unit must be named, ask before it starts, and by a path that does not
  # change with seatctl: Pin Collector's model would restart at every deploy.
  badExternal = lib.filter (
    id:
    let
      cfg = nixosConfigurations.${hostOf id}.config;
      unit = cfg.fleet.gpuServe.external.${id}.unit or "";
    in
    unit == ""
    || lib.attrNames external.${id}.models != [ external.${id}.default ]
    ||
      cfg.systemd.services.${unit}.serviceConfig.ExecCondition or ""
      != "/run/current-system/sw/bin/seatctl ${id} may-start"
    || cfg.fleet.gpuSeats.seats.${id}.inferenceUnit != "${unit}.service"
  ) (lib.attrNames external);
  engineFile = m: ../lib/engines + "/${m.engine}.nix";
  each = lib.concatLists (
    lib.mapAttrsToList (
      id: s:
      lib.mapAttrsToList (name: m: {
        inherit id name m;
      }) s.models
    ) models
  );
  bad = f: map (e: "${e.id}/${e.name}") (lib.filter f each);

  unknownCards = lib.filter (id: !lib.any (s: s.id == id) seats) (lib.attrNames allModels);
  badDefaults = lib.filter (
    id: models.${id}.default != "free" && !(models.${id}.models ? ${models.${id}.default})
  ) (lib.attrNames models);
  badNames = bad (e: builtins.match "[a-z0-9][a-z0-9.-]{0,39}" e.name == null || e.name == "free");
  noEngine = bad (e: !builtins.pathExists (engineFile e.m));
  incomplete = bad (
    e: lib.any (f: !(e.m ? ${f})) ((import (engineFile e.m)).required ++ [ "maxModelLen" ])
  );
  unpinned = bad (e: builtins.match "(.+@)?sha256:[0-9a-f]{64}" e.m.image == null);

  hostOf = id: (lib.findFirst (s: s.id == id) null seats).host;
  # Two servers on one host cannot share a port.
  portClash = lib.any (
    host:
    let
      ports = lib.mapAttrsToList (_: s: s.port) (
        lib.filterAttrs (id: _: hostOf id == host) (models // external)
      );
    in
    lib.length (lib.unique ports) != lib.length ports
  ) (lib.unique (map hostOf (lib.attrNames models)));

  # The engines have no login: loopback for them, the tailnet through tailscaled.
  exposed = lib.filter (
    id:
    let
      cfg = nixosConfigurations.${hostOf id}.config;
      port = models.${id}.port;
      fw = cfg.networking.firewall;
      script = cfg.systemd.services."gpu-seat-${id}".script;
      runs = lib.filter (lib.hasInfix "exec docker run") (lib.splitString "\n" script);
      uuid = (lib.findFirst (s: s.id == id) null seats).uuid;
    in
    lib.elem port fw.allowedTCPPorts
    || lib.any (i: lib.elem port i.allowedTCPPorts) (lib.attrValues fw.interfaces)
    || lib.length runs != lib.length (lib.attrNames models.${id}.models)
    || lib.any (
      r:
      !lib.hasInfix "-p 127.0.0.1:${toString port}:8080" r
      || !lib.hasInfix "--device=nvidia.com/gpu=${uuid}" r
      || lib.hasInfix "--gpus" r
    ) runs
  ) (lib.attrNames models);

  # edoras has 31 GB of RAM and no swap, and Pin Collector's model lives in it.
  # 20 GB is what the host has left beside that model and the system.
  greedy = lib.filter (name: (models.edoras-3090.models.${name}.ramLimit or 999) > 20) (
    lib.attrNames models.edoras-3090.models
  );
  limited = lib.all (
    r: !lib.hasInfix "exec docker run" r || lib.hasInfix "g' '--oom-score-adj=1000' " r
  ) (lib.splitString "\n" edoras.systemd.services.gpu-seat-edoras-3090.script);
  erelas = nixosConfigurations.erelas.config;
  nardol = nixosConfigurations.nardol.config;
  edoras = nixosConfigurations.edoras.config;
  id = "erelas-3090";
  mine = models.${id};
  other = lib.head (lib.remove mine.default (lib.attrNames mine.models));
  text = builtins.unsafeDiscardStringContext;
  # Every card that trains has a queue, asks before it starts, lets a run save
  # when it is told to stop, and is left alone by a deploy.
  badQueues = lib.filter (
    id:
    let
      u = nixosConfigurations.${hostOf id}.config.systemd.services."gpu-train-${id}" or null;
    in
    u == null
    || !lib.hasSuffix "/seatctl ${id} may-train" u.serviceConfig.ExecCondition
    || u.serviceConfig.KillMode != "mixed"
    || u.restartIfChanged
  ) (lib.attrNames (lib.filterAttrs (_: s: s.train or false) allModels));
  seatctl = lib.findFirst (p: lib.getName p == "seatctl") null erelas.environment.systemPackages;
in
if unknownCards != [ ] then
  throw "gpu-serve: ${toString unknownCards} is not a card in lib/gpu-seats.nix"
else if badDefaults != [ ] then
  throw "gpu-serve: the default model of ${toString badDefaults} is not in its list"
else if badNames != [ ] then
  throw "gpu-serve: ${toString badNames} needs a plain lowercase name of at most 40 characters, and not 'free'"
else if noEngine != [ ] then
  throw "gpu-serve: ${toString noEngine} names an engine with no file in lib/engines"
else if incomplete != [ ] then
  throw "gpu-serve: ${toString incomplete} misses a field its engine requires"
else if unpinned != [ ] then
  throw "gpu-serve: ${toString unpinned} must pin its image by digest or image ID"
else if badExternal != [ ] then
  throw "gpu-serve: the unit behind ${toString badExternal} is not the one its card names, or does not ask before it starts"
else if portClash then
  throw "gpu-serve: two cards of one host share a port"
else if badQueues != [ ] then
  throw "gpu-serve: the training queue of ${toString badQueues} is missing or could cut a run off unsaved"
else if exposed != [ ] then
  throw "gpu-serve: a server on ${toString exposed} must use its own card by UUID and publish on loopback only"
else if greedy != [ ] then
  throw "gpu-serve: ${toString greedy} on edoras's 3090 needs a ramLimit of 20 or less, or could take Pin Collector's RAM"
else if !limited then
  throw "gpu-serve: a ramLimit does not reach the container it is for"
else if
  toString erelas.systemd.services."gpu-seat-${id}".serviceConfig.RestartForceExitStatus != "137"
then
  throw "gpu-serve: a model killed for memory would stay down and look like a free card"
else
  pkgs.runCommand "gpu-serve-contract-ok"
    {
      nativeBuildInputs = with pkgs; [
        coreutils
        flock
        gawk
        gnugrep
        gnused
        shellcheck
      ];
      script = text seatctl.text;
      # `text` drops what seatctl depends on, and `new` copies from here.
      runKit = "${../pkgs/seat-run}";
      launcher = text erelas.systemd.services."gpu-seat-${id}".script;
      condition = text erelas.systemd.services."gpu-seat-${id}".serviceConfig.ExecCondition;
      smi = text "${erelas.hardware.nvidia.package.bin}/bin/nvidia-smi";
      lock = lib.head (lib.findFirst (s: s.id == id) null seats).locks;
      uuid = (lib.findFirst (s: s.id == id) null seats).uuid;
      inherit id other;
      trainWatts = toString (mine.trainWatts or 0);
      nardolScript = text nardol.fleet.gpuServe.package.text;
      nardolSmi = text "${nardol.hardware.nvidia.package.bin}/bin/nvidia-smi";
      nardolLocks = (lib.findFirst (s: s.id == "nardol-4090") null seats).locks;
      edorasScript = text edoras.fleet.gpuServe.package.text;
      edorasSmi = text "${edoras.hardware.nvidia.package.bin}/bin/nvidia-smi";
      default = mine.default;
      defaultImage = mine.models.${mine.default}.image;
      otherImage = mine.models.${other}.image;
      passAsFile = [
        "script"
        "launcher"
        "nardolScript"
        "edorasScript"
      ];
    }
    ''
      fail() { echo "gpu-serve: $*" >&2; cat out calls >&2 2>/dev/null; exit 1; }
      t=$PWD; mkdir -p bin state run/gpu-seat-$id locks; : > "$t/locks/gpu.lock"
      # Without its PATH line too: it names the host's own Linux programs.
      local_paths() {
        sed -e '/^export PATH=/d' -e "s|/var/lib/gpu-seats|$t/state|g" -e "s|^RUNS=.*|RUNS=$t/runs|" -e "s|/run/\$unit|$t/run/\$unit|g" \
          -e "s|/run/\$tunit|$t/run/\$tunit|g" \
          -e "s|$smi|$t/bin/nvidia-smi|g" -e "s|$lock|$t/locks/gpu.lock|g" -e "s|/run/vram-temp|$t/heat|g" "$1"
      }
      # The host builds lint it, and this check does not build it for the host.
      shellcheck "$scriptPath" "$nardolScriptPath" "$edorasScriptPath" || fail "seatctl would not build"
      local_paths "$scriptPath" > seatctl; local_paths "$launcherPath" > launcher
      ! grep -qF -e /var/lib/gpu-seats -e "$lock" -e "$smi" seatctl launcher || fail "a host path survived"
      case "$condition" in /run/current-system/sw/bin/seatctl\ $id\ may-start) ;; *) fail "the unit starts without asking whether the card is taken, or reloads its model whenever seatctl changes" ;; esac

      fake() { printf '#!${pkgs.runtimeShell}\n%s\n' "$2" > "bin/$1"; chmod +x "bin/$1"; }
      fake systemctl 'echo "$*" >> '"$t"'/calls; case "$1" in show) cat '"$t"'/unit ;; restart) echo active > '"$t"'/unit; bash '"$t"'/launcher ;; stop) echo inactive > '"$t"'/unit ;; esac'
      fake docker 'echo "docker $*" >> '"$t"'/calls'
      fake curl 'exit 0'
      fake sleep 'exit 0'
      fake systemd-inhibit 'echo "inhibit $*" >> '"$t"'/calls'
      echo 280.00 > limit; echo 1 > used
      fake nvidia-smi 'case "$*" in *compute-apps*) cat '"$t"'/apps ;; *power.limit*) cat '"$t"'/limit ;; *memory.used*) cat '"$t"'/used ;; *-pl*) echo "''${!#}" > '"$t"'/limit; echo "limit ''${!#}" >> '"$t"'/calls ;; esac'
      export PATH="$t/bin:$PATH" RUNTIME_DIRECTORY="$t/run/gpu-seat-$id"
      begin() { echo "$1" > unit; : > apps; : > calls; rm -rf state/* run/gpu-seat-$id/serving; }
      ctl() { bash ./seatctl "$@" > out 2>&1; }
      untouched() { ! grep -qE '^(restart|stop|docker)' calls || fail "$1: it touched the unit"; [ ! -e "state/$id" ] || fail "$1: it saved a choice"; }

      begin inactive; ctl $id serve $other || fail "could not serve"
      grep -qF "docker run --name=gpu-seat-$id" calls && grep -qF "$otherImage" calls || fail "served the wrong model"
      grep -q "serving $other" out || fail "did not say what serves"
      : > calls; ctl $id serve $other || fail "serving twice"
      ! grep -q '^restart' calls || fail "restarted a model that was already serving"
      ctl $id restore && grep -qF "$defaultImage" calls || fail "restore did not serve the default"

      ctl $id free || fail "could not free"
      grep -q '^stop' calls && [ "$(cat state/$id)" = free ] || fail "free did not stop and stay free"
      ! ctl $id may-start || fail "a card set to free would start at boot"
      # What changed, for the menu: two switches, the default, and free. Serving what was served is not one.
      [ "$(cut -f2-6 state/history)" = "$(printf "$id\tserve\t%s\tok\tyou\n" $other $default; printf "$id\tfree\t\tok\tyou")" ] || fail "wrong history: $(cat state/history)"

      # A timed choice: back to what it replaced when the time is up, on the host.
      ctl $id keep 2h || fail "could not keep it for a while"
      read -r at back < "state/$id.until"; left=$((at - $(date +%s)))
      [ "$back" = "$default" ] && [ "$left" -gt 7100 ] && [ "$left" -le 7200 ] || fail "keep 2h: $at $back"
      ctl $id keep 07:00 || fail "could not keep it until a time"; read -r at back < "state/$id.until"
      [ "$at" -gt "$(date +%s)" ] && [ "$(date -d "@$at" +%H:%M)" = 07:00 ] || fail "keep 07:00 is not the next 7:00"
      for w in 0h 25:00 soon 2 ""; do ! ctl $id keep "$w" || fail "accepted keep '$w'"; done
      ctl $id keep always && [ ! -e "state/$id.until" ] || fail "could not cancel the time"
      ctl $id keep 2h; ctl $id serve $other || fail "serve after keep"; [ ! -e "state/$id.until" ] || fail "a new choice must end the timed one"
      [ "$(cat "state/$id.before")" = free ] || fail "did not remember what it replaced"
      # The unit that does it. Its sleep ends it here, after one look at the cards.
      fake sleep 'kill $PPID'
      timed() { bash ./seatctl run-timed > out 2>&1 || true; }
      ctl $id keep 2h; : > calls; timed; ! grep -qE '^(stop|restart)' calls && [ -e "state/$id.until" ] || fail "ended a timed choice early"
      echo "1 free" > "state/$id.until"; timed
      grep -q '^stop' calls && [ "$(cat "state/$id")" = free ] && [ ! -e "state/$id.until" ] || fail "did not go back when the time was up"
      tail -n 1 state/history | grep -q "free.*timer$" || fail "history does not say the time was up"
      # Not while a job has the card, and then it still happens.
      echo "1 $other" > "state/$id.until"; echo inactive > unit; exec 9>>locks/gpu.lock; flock -n 9 || fail "setup"
      : > calls; bash ./seatctl run-timed 9>&- > out 2>&1 || true
      ! grep -q '^restart' calls && [ -s "state/$id.until" ] || fail "took the card from a job when the time was up, or forgot"
      exec 9>&-; timed; grep -q '^restart' calls && [ "$(cat "state/$id")" = "$other" ] && [ ! -e "state/$id.until" ] || fail "did not go back after the job"
      # A click while the timer is busy wins over it.
      echo "99 $other" > "state/$id.until"; : > calls; ! SEAT_STILL="1 $default" ctl $id serve $default || fail "the timer undid a newer choice"
      [ "$(cat "state/$id")" = "$other" ] && [ -e "state/$id.until" ] && ! grep -q '^restart' calls || fail "the timer changed a newer choice"
      # A model that has left the list cannot be tried for ever.
      echo "1 gone" > "state/$id.until"; timed; [ ! -e "state/$id.until" ] || fail "keeps trying a model that is gone"
      fake sleep 'exit 0'

      begin inactive; ctl $id may-start || fail "an empty card refused to start"
      bash ./launcher 2>/dev/null; grep -qF "$defaultImage" calls || fail "no choice must serve the default"
      begin inactive; echo gone > state/$id; bash ./launcher 2>/dev/null
      grep -qF "$defaultImage" calls || fail "an unknown saved model must serve the default"
      begin inactive; ! ctl $id serve no-such-model || fail "accepted an unknown model"; untouched "unknown model"
      ! ctl no-such-card free || fail "accepted an unknown card"

      # Another program on this card, and one on another card.
      begin inactive; echo "$uuid, 1, 18000" > apps
      ! ctl $id serve $other || fail "took the card from another program"; untouched "another program"
      grep -q 'another program' out || fail "did not say who has the card"
      ! ctl $id may-start || fail "the unit would start on top of another program"
      echo "GPU-other, 1, 18000" > apps; ctl $id may-start || fail "blocked by a program on another card"
      # Our own server counts as ours while its unit is up.
      begin active; echo "$uuid, 1, 18000" > apps; ctl $id serve $other || fail "blocked by its own server"

      # A job's lock. flock must not open the file itself: for root the kernel
      # refuses that in /tmp, which a build cannot show.
      ! grep -qE 'flock [^|;]*"\$l"( true|;)' <(sed 's/8< "\$l"//' seatctl) || fail "flock opens the lock file itself"
      begin active; exec 9>>locks/gpu.lock; flock -n 9 || fail "setup"
      ! ctl $id serve $other 9>&- || fail "took the card from a job"; untouched "a job"
      grep -q 'a job holds' out || fail "did not say a job has the card"
      ! ctl $id may-start 9>&- || fail "the unit would start under a job"
      exec 9>&-; ctl $id may-start || fail "a released lock still blocks"

      # The training queue. Runs are folders with a run.sh; these ones are fakes.
      real=${pkgs.coreutils}/bin
      fake sleep "exec $real/sleep 0.05"
      fake setpriv 'while [ "$1" != env ]; do shift; done; exec "$@"'
      q=$t/state/$id.train; now=$t/run/gpu-train-$id/current; mkdir -p "$t/run/gpu-train-$id"
      run() { mkdir -p "runs/$1"; printf '#!${pkgs.runtimeShell}\n%s\n' "$2" > "runs/$1/run.sh"; chmod +x "runs/$1/run.sh"; }
      until_true() { local i; for i in $(seq 200); do "$@" && return; $real/sleep 0.05; done; fail "timed out: $*"; }
      queue_up() { bash ./seatctl $id run-queue > queue.log 2>&1 & qpid=$!; }
      locked() { ! flock -n "$t/locks/gpu.lock" true; }

      begin active; mkdir -p runs/empty
      ! ctl $id train "$t/runs/empty" || fail "queued a folder without run.sh"
      run first 'echo "$PWD $SEAT_GPU $CUDA_VISIBLE_DEVICES $SEAT_DEVICE $SEAT_LOCK_HELD" > ran; echo secret >> ran; '"$real"'/sleep 4 & exit 0'
      run second 'echo ran >> ran; exit 3'; run third 'echo ran > ran'
      ! ctl $id train "$t/runs/first" 'a b' || fail "accepted a bad name"
      [ ! -e "$q" ] || fail "a refused run was queued"
      ! ctl $id train no-such-run || fail "queued a name that is not in the training folder"
      ctl $id train first || fail "could not queue a run by its name"
      grep -q "^start gpu-train-$id" calls || fail "did not start the queue"
      ! ctl $id train "$t/runs/first" || fail "queued the same run twice"
      ctl $id train "$t/runs/second" two && ctl $id train "$t/runs/third" || fail "could not queue more"
      ctl $id may-train || fail "a queued run would not start"
      ! ctl $id may-start || fail "a model would load on a card that is training"
      : > calls; ! ctl $id serve $other || fail "took the card from training"; untouched "training"
      grep -q 'is training first' out || fail "did not say what is training"
      ! ctl $id drop first || fail "dropped the run that has the card"

      queue_up; wait $qpid || fail "the queue failed: $(cat queue.log)"
      grep -q "^stop gpu-seat-$id" calls || fail "trained beside a loaded model"
      grep -q '^inhibit .*--what=sleep' calls || fail "the host could sleep during a run"
      [ "$(cat limit)" = "$trainWatts" ] || fail "trained at the wrong power limit"
      : > calls; SERVICE_RESULT=exec-condition ctl $id after-train; [ ! -s calls ] || fail "a skipped queue touched the card"
      SERVICE_RESULT=success ctl $id after-train || fail "after-train failed"
      [ "$(cat limit)" = 280 ] || fail "the power limit did not come back"
      grep -q "^start --no-block gpu-seat-$id" calls || fail "the model does not come back after training"
      grep -qx "$t/runs/first $uuid $uuid nvidia.com/gpu=$uuid 1" runs/first/ran || fail "the run was not told its folder and card"
      ls "$q/done" | grep -q -- '-first$' && ls "$q/done" | grep -q -- '-third$' || fail "finished runs are not in done"
      ls "$q/failed" | grep -q -- '-two$' && [ "$(wc -l < runs/second/ran)" = 1 ] || fail "a failed run must run once and move aside"
      # The first run left a program behind for a while. It must not keep the lock.
      ! locked || fail "a run inherited the card's lock"
      ! ctl $id may-train || fail "an empty queue would start"
      ctl $id may-start || fail "the model cannot come back after training"

      # A new run folder: complete, but not offered until it is filled in.
      ctl new fresh && [ -f runs/fresh/seat_run.py ] && [ -f runs/fresh/run.sh ] && [ -f runs/fresh/prove.py ] && [ ! -x runs/fresh/try.sh ] && [ ! -x runs/fresh/run.sh ] || fail "could not make a run folder"
      ! ctl new fresh || fail "overwrote a run folder"; ! ctl new ../x || fail "made a folder outside the training folder"
      ! ctl $id train fresh || fail "queued a run nobody filled in"

      # Pause: the run is told, saves, stays first, and the model may load again.
      begin active; run long 'trap "echo saved > saved; exit 85" TERM; [ ! -e saved ] || exit 0; echo "50 200" > progress; while :; do '"$real"'/sleep 0.05; done'
      ctl $id train "$t/runs/long"; queue_up
      until_true grep -qs '^percent=25$' "$now"; locked || fail "training without the card's lock"
      # A timed choice that ends meanwhile is for after the run.
      echo "1 $other" > "state/$id.until"; : > calls
      bash ./seatctl $id end-timed $other > out 2>&1 && [ "$(cat "state/$id")" = "$other" ] && [ ! -e "state/$id.until" ] && ! grep -qE '^(stop|restart)' calls || fail "a timed choice disturbed training"
      ctl $id pause || fail "could not pause"; kill -TERM $qpid; wait $qpid || fail "a pause is not a failure"
      grep -qx saved runs/long/saved && grep -q 'long saved' queue.log || fail "the run could not save"
      ls "$q/queue" | grep -q -- '-long$' || fail "a paused run left the queue"
      ! ctl $id may-train || fail "a paused queue would start"; ctl $id may-start || fail "a pause must give the card back"
      ctl $id resume && ctl $id may-train || fail "could not resume"
      queue_up; wait $qpid; ls "$q/done" | grep -q -- '-long$' || fail "the run did not carry on"

      # Hot memory: a moment is nothing, a minute saves the run and holds it.
      mkdir -p heat; begin active; run warm 'trap "exit 85" TERM; while :; do '"$real"'/sleep 0.05; done'
      echo 97 > heat/rtx3090; ctl $id train "$t/runs/warm"; queue_up; until_true grep -qs '^state=training$' "$now"
      $real/sleep 2; [ ! -e "$q/paused" ] || fail "paused a run that was not too hot"
      echo 99 > heat/rtx3090; until_true grep -q "^stop --no-block gpu-train-$id\$" calls
      grep -qx 'its memory was too hot' "$q/paused" || fail "did not say why it paused"
      kill -TERM $qpid; wait $qpid || fail "a hot card is not a failure"
      grep -q 'warm saved' queue.log && ls "$q/queue" | grep -q -- '-warm$' && ! ctl $id may-train || fail "a hot run was not kept for later"
      ctl $id resume && [ ! -e "$q/paused" ] || fail "could not resume a run that was hot"
      ctl $id pause && [ ! -s "$q/paused" ] || fail "a pause by hand claims to be about heat"
      ctl $id drop warm; rm -r heat

      # Try a finished run: its own server takes the model's place, and only a
      # try.sh that says so counts as ready.
      trying() { run "$1" 'exit 0'; printf '#!${pkgs.runtimeShell}\n%s\n' "$2" > "runs/$1/try.sh"; chmod +x "runs/$1/try.sh"; }
      good='echo "$SEAT_PUBLISH" > at; trap "echo bye > bye; exit 0" TERM; '"$real"'/sleep 0.3; echo x > ready; while :; do '"$real"'/sleep 0.05; done'
      trying good "$good"; trying bad 'exit 1'; rm -f runs/bad/ready
      # `systemctl start` of the queue is what runs it, so do that here; like
      # systemd, it starts nothing when the queue is already running.
      fake systemctl 'echo "$*" >> '"$t"'/calls; case "$1 $*" in show*gpu-train*) cat '"$t"'/tunit ;; show*) cat '"$t"'/unit ;; stop*) echo inactive > '"$t"'/unit ;; start*start\ gpu-train*) grep -qx active '"$t"'/tunit && exit 0; echo active > '"$t"'/tunit; (bash '"$t"'/seatctl '"$id"' run-queue > '"$t"'/queue.log 2>&1; bash '"$t"'/seatctl '"$id"' after-train; echo inactive > '"$t"'/tunit) & ;; esac'
      idle() { until_true grep -qx inactive tunit; }
      begin active; echo inactive > tunit
      ctl $id try good || fail "could not try a finished run"; grep -q 'trying good' out || fail "did not say it is ready"
      grep -qx "127.0.0.1:$(sed -n 's/^ *port=//p' seatctl | head -1)" runs/good/at || fail "a tried model is not at the card's address"
      grep -qx state=trying "$now" && grep -q "^stop gpu-seat-$id\$" calls && locked || fail "tried it beside the model, or without the lock"
      ! ctl $id serve $other && ! ctl $id try good && ! ctl $id pause && ! ctl $id may-start || fail "took the card from a model being tried"
      : > calls; ctl $id untry || fail "could not stop trying"; idle
      grep -qx bye runs/good/bye && grep -q "^start --no-block gpu-seat-$id\$" calls || fail "the model does not come back after a try"
      ! ctl $id untry || fail "stopped trying nothing"
      ! ctl $id try bad || fail "a server that failed, or changed nothing, was called ready"; idle
      [ ! -e "$q/try" ] || fail "a failed try stays"
      ! ctl $id try fresh || fail "tried a run nobody filled in"
      echo "$uuid, 1, 18000" > apps; echo inactive > unit; ! ctl $id try good || fail "took the card from another program"; : > apps
      # Paused training stays paused. The next run waits while one is tried.
      run next 'echo ran > ran'; ctl $id pause || true; mkdir -p "$q/queue"; echo "$t/runs/next" > "$q/queue/9-next"; : > "$q/paused"
      ctl $id try good && ctl $id untry && idle || fail "could not try beside a paused queue"
      [ ! -e runs/next/ran ] && [ -e "$q/paused" ] || fail "trying a run started a paused one"
      # After a run that can be tried, the next one is held back.
      rm "$q/paused"; echo "$t/runs/good" > "$q/queue/8-good"; fake sleep "exec $real/sleep 0.2"
      bash ./seatctl $id train "$t/runs/first" > out 2>&1; until_true grep -qsx state=held "$now"
      [ ! -e runs/next/ran ] || fail "the next run did not wait"
      ctl $id try good || fail "could not try what just finished"; [ ! -e runs/next/ran ] || fail "trained and tried at once"
      ctl $id untry; idle; [ -e runs/next/ran ] || fail "the queue did not go on after the try"
      fake sleep "exec $real/sleep 0.05"
      fake systemctl 'echo "$*" >> '"$t"'/calls; case "$1" in show) cat '"$t"'/unit ;; restart) echo active > '"$t"'/unit; bash '"$t"'/launcher ;; stop) echo inactive > '"$t"'/unit ;; esac'

      # Someone else's job has the card: wait, and leave the model alone.
      begin active; run late 'echo ran > ran'; exec 9>>locks/gpu.lock; flock -n 9 || fail "setup"
      ctl $id train "$t/runs/late" 9>&-; : > calls; queue_up 9>&-; until_true grep -qs '^state=waiting$' "$now"; $real/sleep 0.3
      [ ! -e runs/late/ran ] && ! grep -q '^stop' calls || fail "did not wait for the job"
      kill -TERM $qpid; wait $qpid || fail "could not stop a waiting queue"; exec 9>&-
      ctl $id pause && ctl $id drop late || fail "could not drop a paused run"
      [ ! -e "$q/paused" ] && [ -e runs/late/run.sh ] || fail "drop left a pause behind, or touched the folder"

      # Something that is not a compute program, such as a game, holds memory.
      begin active; run big 'echo ran > ran'; ctl $id train "$t/runs/big"; echo 6000 > used
      queue_up; $real/sleep 0.5; [ ! -e runs/big/ran ] || fail "trained on top of a game"
      echo 700 > used; wait $qpid; [ -e runs/big/ran ] || fail "did not start once the memory was free"

      # nardol: another module's model server, and a gate that games close.
      sed -e '/^export PATH=/d' -e "s|/var/lib/gpu-seats|$t/state|g" -e "s|/run/\$tunit|$t/run/\$tunit|g" \
        -e "s|$nardolSmi|$t/bin/nvidia-smi|g" -e "s|/run/current-system/sw/bin/nardol-model|$t/bin/nardol-model|g" -e "s|^\( *\)gate=(.*|\1gate=($t/bin/gate)|" "$nardolScriptPath" > nardolctl
      for l in $nardolLocks; do sed -i "s|$l|$t/locks/none|g" nardolctl; done
      sed -i "s|/run/nardol-inference|$t/run/nardol-inference|" nardolctl
      grep -q "gate=($t/bin/gate)" nardolctl || fail "nardol's queue has no gate"
      n=nardol-4090; mkdir -p "$t/run/gpu-train-$n"; nctl() { bash ./nardolctl "$@" > out 2>&1; }
      begin inactive; run game 'echo "$SEAT_DEVICE" > ran'; fake gate 'exit 1'
      nctl $n train "$t/runs/game" || fail "nardol does not queue"
      [ "$(nctl $n who-trains; cat out)" = game ] && ! nctl $n may-load || fail "a model could load over a queued run"
      : > calls; bash ./nardolctl $n run-queue > queue.log 2>&1 & qpid=$!
      until_true grep -qs '^state=waiting$' "$t/run/gpu-train-$n/current"; $real/sleep 0.3
      [ ! -e runs/game/ran ] && [ ! -s calls ] || fail "did not wait for the game"
      nctl $n training-now; [ ! -s out ] || fail "a waiting run was called training"
      fake gate 'exit 0'; wait $qpid; [ -e runs/game/ran ] || fail "did not train after the game"
      grep -qx nvidia.com/gpu=all runs/game/ran || fail "nardol's containers know its card only as all"
      grep -q '^stop docker-ikllama$' calls || fail "trained beside nardol's model"
      nctl $n may-load || fail "nardol's model cannot come back"
      : > calls; fake gate 'exit 1'; nctl $n after-train; ! grep -q '^start' calls || fail "asked for the model back during a game"
      fake gate 'exit 0'; nctl $n after-train; grep -q '^start --no-block docker-ikllama$' calls || fail "nardol's model does not come back"
      # Its models are switched by its own command; `free` is seatctl's.
      fake nardol-model 'case "$1" in current) echo muse ;; *) echo "nardol-model $*" >> '"$t"'/calls ;; esac'
      fake systemctl 'echo "$*" >> '"$t"'/calls; case "$1" in show) cat '"$t"'/unit ;; start | restart) echo active > '"$t"'/unit ;; stop) echo inactive > '"$t"'/unit ;; esac'
      rm -rf state/*; echo active > unit; : > calls
      nctl $n free && grep -qx 'stop docker-ikllama' calls || fail "could not free nardol's card"
      ! nctl $n may-load && [ "$(nctl $n choice; cat out)" = free ] || fail "nardol's model would load on a card set to free"
      [ "$(cat state/$n.before)" = muse ] && nctl $n keep 2h && grep -q ' muse$' "state/$n.until" || fail "nardol does not go back to its model"
      echo inactive > unit; : > calls; nctl $n end-timed muse && grep -qx 'nardol-model switch muse' calls || fail "nardol's own command does not bring its model back"
      grep -qx 'start docker-ikllama' calls || fail "serve must start a stopped server"
      fake gate 'exit 1'; echo inactive > unit; : > calls; nctl $n end-timed muse; ! grep -qE '^(re)?start' calls || fail "a timer loaded a model during a game"; fake gate 'exit 0'
      nctl $n chose muse && nctl $n may-load && [ ! -e "state/$n.until" ] || fail "a model chosen on nardol must end free"
      ! nctl $n serve 'x; y' || fail "accepted a bad name for nardol"
      fake gate 'exit 1'; echo "$(sed -n "s|^ *uuid=||p" nardolctl | head -1), 1, 9000" > apps
      : > calls; nctl $n serve muse && grep -qx 'nardol-model switch muse' calls || fail "a choice during a game is recorded by nardol's command"
      fake gate 'exit 0'; : > calls; ! nctl $n serve muse && ! grep -q nardol-model calls || fail "took nardol's card from another program"
      : > apps

      # edoras: a card that starts empty, and one whose model is another module's unit.
      sed -e '/^export PATH=/d' -e "s|/var/lib/gpu-seats|$t/state|g" -e "s|/run/\$unit|$t/run/\$unit|g" \
        -e "s|/run/\$tunit|$t/run/\$tunit|g" -e "s|$edorasSmi|$t/bin/nvidia-smi|g" \
        -e "s|/home/[^ )]*\.lock|$t/locks/none|g" "$edorasScriptPath" > edorasctl
      ectl() { bash ./edorasctl "$@" > out 2>&1; }
      fake systemctl 'echo "$*" >> '"$t"'/calls; case "$1" in show) cat '"$t"'/unit ;; restart) echo active > '"$t"'/unit ;; stop) echo inactive > '"$t"'/unit ;; esac'
      begin inactive; ! ectl edoras-3090 may-start || fail "a card that starts empty loaded a model"
      echo gone > state/edoras-3090; ! ectl edoras-3090 may-start || fail "a model that left the list was loaded"
      echo qwen3.5-9b > state/edoras-3090; ectl edoras-3090 may-start || fail "the chosen model would not start"
      ectl edoras-3090 restore && grep -qx free state/edoras-3090 || fail "restore must empty a card whose default is free"
      begin active; ectl edoras-a4000 may-start || fail "Pin Collector's model would not start"
      ectl edoras-a4000 restore; ! grep -q '^restart' calls || fail "restarted Pin Collector's model while it was serving"
      ectl edoras-a4000 free && grep -q '^stop docker-vllm$' calls || fail "could not free the A4000"
      ! ectl edoras-a4000 may-start || fail "the freed A4000 would load its model at boot"
      ectl edoras-a4000 restore && grep -q '^restart docker-vllm$' calls && ectl edoras-a4000 may-start || fail "could not bring Pin Collector's model back"
      ! ectl edoras-a4000 train first || fail "the A4000 took a training run"

      # A server that dies must be reported, not waited for.
      fake sleep 'exit 0'
      begin inactive; fake systemctl 'case "$1" in show) echo failed ;; esac'
      ! ctl $id serve $other || fail "a dead server was called serving"
      grep -q 'did not start' out || fail "a dead server was not reported"
      touch $out
    ''
