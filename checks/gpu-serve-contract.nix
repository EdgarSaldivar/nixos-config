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
  models = import ../lib/seat-models.nix;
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

  unknownCards = lib.filter (id: !lib.any (s: s.id == id) seats) (lib.attrNames models);
  badDefaults = lib.filter (id: !(models.${id}.models ? ${models.${id}.default})) (
    lib.attrNames models
  );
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
      ports = lib.mapAttrsToList (_: s: s.port) (lib.filterAttrs (id: _: hostOf id == host) models);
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

  erelas = nixosConfigurations.erelas.config;
  id = "erelas-3090";
  mine = models.${id};
  other = lib.head (lib.remove mine.default (lib.attrNames mine.models));
  text = builtins.unsafeDiscardStringContext;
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
else if portClash then
  throw "gpu-serve: two cards of one host share a port"
else if exposed != [ ] then
  throw "gpu-serve: a server on ${toString exposed} must use its own card by UUID and publish on loopback only"
else
  pkgs.runCommand "gpu-serve-contract-ok"
    {
      nativeBuildInputs = with pkgs; [
        coreutils
        flock
        gawk
        gnugrep
        gnused
      ];
      script = text seatctl.text;
      launcher = text erelas.systemd.services."gpu-seat-${id}".script;
      condition = text erelas.systemd.services."gpu-seat-${id}".serviceConfig.ExecCondition;
      smi = text "${erelas.hardware.nvidia.package.bin}/bin/nvidia-smi";
      lock = lib.head (lib.findFirst (s: s.id == id) null seats).locks;
      uuid = (lib.findFirst (s: s.id == id) null seats).uuid;
      inherit id other;
      default = mine.default;
      defaultImage = mine.models.${mine.default}.image;
      otherImage = mine.models.${other}.image;
      passAsFile = [
        "script"
        "launcher"
      ];
    }
    ''
      fail() { echo "gpu-serve: $*" >&2; cat out calls >&2 2>/dev/null; exit 1; }
      t=$PWD; mkdir -p bin state run/gpu-seat-$id locks; : > "$t/locks/gpu.lock"
      # Without its PATH line too: it names the host's own Linux programs.
      local_paths() {
        sed -e '/^export PATH=/d' -e "s|/var/lib/gpu-seats|$t/state|g" -e "s|/run/\$unit|$t/run/\$unit|g" \
          -e "s|$smi|$t/bin/nvidia-smi|g" -e "s|$lock|$t/locks/gpu.lock|g" "$1"
      }
      local_paths "$scriptPath" > seatctl; local_paths "$launcherPath" > launcher
      ! grep -qF -e /var/lib/gpu-seats -e "$lock" -e "$smi" seatctl launcher || fail "a host path survived"
      case "$condition" in */seatctl\ $id\ may-start) ;; *) fail "the unit starts without asking whether the card is taken" ;; esac

      fake() { printf '#!${pkgs.runtimeShell}\n%s\n' "$2" > "bin/$1"; chmod +x "bin/$1"; }
      fake systemctl 'echo "$*" >> '"$t"'/calls; case "$1" in show) cat '"$t"'/unit ;; restart) echo active > '"$t"'/unit; bash '"$t"'/launcher ;; stop) echo inactive > '"$t"'/unit ;; esac'
      fake docker 'echo "docker $*" >> '"$t"'/calls'
      fake curl 'exit 0'
      fake sleep 'exit 0'
      fake nvidia-smi 'cat '"$t"'/apps'
      export PATH="$t/bin:$PATH" RUNTIME_DIRECTORY="$t/run/gpu-seat-$id"
      begin() { echo "$1" > unit; : > apps; : > calls; rm -f state/* run/gpu-seat-$id/serving; }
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

      # A job's lock.
      begin active; exec 9>>locks/gpu.lock; flock -n 9 || fail "setup"
      ! ctl $id serve $other 9>&- || fail "took the card from a job"; untouched "a job"
      grep -q 'a job holds' out || fail "did not say a job has the card"
      ! ctl $id may-start 9>&- || fail "the unit would start under a job"
      exec 9>&-; ctl $id may-start || fail "a released lock still blocks"

      # A server that dies must be reported, not waited for.
      begin inactive; fake systemctl 'case "$1" in show) echo failed ;; esac'
      ! ctl $id serve $other || fail "a dead server was called serving"
      grep -q 'did not start' out || fail "a dead server was not reported"
      touch $out
    ''
