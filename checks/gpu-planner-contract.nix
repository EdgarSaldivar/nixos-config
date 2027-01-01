{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:

# What Auto would do: lib/gpu-needs.nix, the planner on pelargir that reads it,
# and the one line in the menu. Its decisions are tested in pkgs/gpu-planner.
let
  data = import ../lib/gpu-needs.nix;
  seats = (import ../lib/gpu-seats.nix).seats;
  profiles = (import ../lib/inference-profiles.nix).profiles;
  seatModels = import ../lib/seat-models.nix;
  offers =
    seat:
    lib.attrNames (
      if seat == "nardol-4090" then profiles else (seatModels.${seat} or { }).models or { }
    );
  # A card whose model is another module's unit is that module's to run.
  foreign = seat: seat != "nardol-4090" && !((seatModels.${seat} or { }) ? port);

  wrong = lib.concatMap (
    n:
    lib.concatMap (
      c:
      lib.optional (!lib.any (s: s.id == c.seat) seats) "${n.id}: no card ${c.seat}"
      ++ lib.optional (!lib.elem c.model (offers c.seat)) "${n.id}: ${c.seat} does not offer ${c.model}"
      ++ lib.optional (!lib.elem c.model n.metBy) "${n.id}: ${c.model} would not meet it"
      ++ lib.optional (foreign c.seat) "${n.id}: ${c.seat} is not ours to switch"
    ) n.cards
  ) data.needs;

  host = nixosConfigurations.${data.host}.config;
  unit = host.systemd.services.gpu-planner;
  fw = host.networking.firewall;
  open = i: lib.elem data.port (fw.interfaces.${i}.allowedTCPPorts or [ ]);

  # nardol has a game on, erelas serves video, edoras's 3090 is free.
  reading = builtins.toJSON {
    seats = {
      nardol-4090.mode = "gaming";
      erelas-3090 = {
        mode = "serving";
        profile = "qwen4-35b-a3b-vision";
      };
      edoras-3090.mode = "free";
    };
    history = [ ];
  };
  suggest = {
    need = "coding";
    title = "Coding | bash=/bin/evil";
    home = "nardol-4090";
    cause = "gaming";
    seat = "edoras-3090";
    model = "muse-glimmer-1.5-30b-uncensored";
    at = 1798800000;
  };
  fakeCurl = pkgs.writeShellScriptBin "curl" ''
    case "''${!#}" in
      */plan) [ -s plan ] && cat plan || exit 28 ;;
      *) exit 28 ;;
    esac
  '';
  din = import ../pkgs/amon-din.nix {
    inherit pkgs;
    curl = fakeCurl;
  };
in
if wrong != [ ] then
  throw "gpu-needs: ${lib.concatStringsSep "; " wrong}"

else if
  lib.elem data.port fw.allowedTCPPorts
  || !open "tailscale0"
  || lib.any open (lib.remove "tailscale0" (lib.attrNames fw.interfaces))
then
  throw "gpu-planner: port ${toString data.port} must be open on tailscale0 and on nothing else"

# It watches; it must have no means to act.
else if
  !(unit.serviceConfig.DynamicUser or false)
  || (unit.serviceConfig.LoadCredential or null) != null
  || lib.elem "AF_UNIX" unit.serviceConfig.RestrictAddressFamilies
  || lib.any (w: lib.hasInfix w (builtins.readFile ../pkgs/gpu-planner/main.go)) [
    "os/exec"
    "\"POST"
    "http.Post"
  ]
then
  throw "gpu-planner: the planner may read and answer, and nothing else"

else
  pkgs.runCommand "gpu-planner-contract-ok"
    {
      nativeBuildInputs = [
        din.amon-din-seats
        din.amon-din-scene
        pkgs.jq
      ];
      # Building it runs its tests.
      planner = pkgs.callPackage ../pkgs/gpu-planner { };
      inherit reading;
      suggestion = builtins.toJSON suggest;
      passAsFile = [ "reading" ];
    }
    ''
      export HOME=$PWD
      fail() { echo "FAIL: $1"; cat out 2>/dev/null; exit 1; }
      with() { jq --argjson s "$suggestion" ".plan = {log: [], now: [\$s | $1]} | ''${2:-.}" "$readingPath" > r; amon-din-scene suggestion r > out 2>&1 || fail "stopped on a reading"; }

      # The planner's answer travels with the reading, and its absence costs nothing.
      echo '{"now":[],"log":[{"need":"coding","title":"Coding","home":"nardol-4090","cause":"gaming","at":1798800000,"end":1798803600}]}' > plan
      amon-din-seats --json | jq -e '.plan.log[0].need == "coding" and .seats == {}' > /dev/null || fail "the plan is not in the reading"
      echo '<html>' > plan; amon-din-seats --json | jq -e '.plan == null and .seats == {}' > /dev/null || fail "a broken answer breaks the reading"
      # Another version's entries are left out one by one.
      jq -n --argjson s "$suggestion" '{now: ["x", 7, {seat: "edoras-3090"}, ($s | .model = 3), $s], log: [{need: "coding"}, ($s | .end = "x")]}' > plan
      amon-din-seats --json | jq -e '(.plan.now | length) == 1 and .plan.log == []' > /dev/null || fail "kept an entry it cannot read"
      rm plan; amon-din-seats --json | jq -e '.plan == null' > /dev/null || fail "the reading needs the planner"

      with .; [ "$(cat out)" = "Suggested: Coding on edoras 3090" ] || fail "wrong line"
      # Muse is there already: only OpenCode has to move, and then nothing has.
      with '.seat = "erelas-3090" | .already = true'; grep -qx "Suggested: Coding on erelas 3090" out || fail "does not offer OpenCode's move"
      mkdir -p .config/amon-din; echo opencode_card=erelas-3090 > .config/amon-din/config
      with '.seat = "erelas-3090" | .already = true'; [ ! -s out ] || fail "suggests what is already so"
      rm .config/amon-din/config
      # OpenCode stays where the work is done already, whatever comes first in the list.
      echo opencode_card=edoras-3090 > .config/amon-din/config
      with '.seat = "erelas-3090" | .already = true' '.seats."edoras-3090" = {mode: "serving", profile: "muse-glimmer-1.5-30b-uncensored"}'
      [ ! -s out ] || fail "moves OpenCode off a card that works"
      # After the game: that card empty again, and OpenCode home.
      with '.back = true | .model = "free"' '.seats."nardol-4090" = {mode: "serving", profile: "muse-glimmer-1.5-30b-uncensored"} | .seats."edoras-3090" = {mode: "serving", profile: "muse-glimmer-1.5-30b-uncensored"}'
      [ "$(cat out)" = "Suggested: Coding back on nardol 4090" ] || fail "no way back"
      rm .config/amon-din/config

      # Agreed too late, or without a planner: say so, and keep the other scenes.
      rm -f plan; amon-din-scene preview suggested > out 2>&1 && grep -qx 'There is nothing to suggest any more.' out || fail "no answer for a suggestion that ended"
      amon-din-scene preview everything-serving > out 2>&1 || fail "no planner, no scenes"

      # Nothing to offer, and names this Mac does not know.
      with 'del(.seat, .model)'; [ ! -s out ] || fail "a line without a card"
      with '.seat = "x | bash=/bin/evil"'; [ ! -s out ] || fail "took a card it does not know"
      with '.model = "x | bash=/bin/evil"'; ! grep -q evil out || fail "passed on a hostile name"
      jq 'del(.plan)' "$readingPath" > r; amon-din-scene suggestion r > out; [ ! -s out ] || fail "a line without a planner"
      touch $out
    ''
