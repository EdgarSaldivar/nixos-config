{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:

# The shared address: lib/gpu-apps.nix, the router on pelargir that reads it, and
# its lines in the menu. Its decisions are tested in pkgs/gpu-router.
let
  data = import ../lib/gpu-apps.nix;
  seats = (import ../lib/gpu-seats.nix).seats;
  settings = import ../lib/gpu-router.nix { inherit lib; };
  ids = map (a: a.id) settings.apps;
  known = lib.attrNames settings.cards;
  served = lib.unique (lib.concatMap (c: lib.attrNames c.models) (lib.attrValues settings.cards));
  landings = id: (lib.findFirst (a: a.id == id) { cards = [ ]; } settings.apps).cards;

  wrong =
    lib.optional (lib.unique ids != ids) "two apps or models share a name"
    ++ lib.concatMap (
      a:
      map (c: "${a.id}: no card ${c} that serves models") (lib.subtractLists known a.cards)
      ++ map (m: "${a.id}: no card has ${m}") (lib.subtractLists served a.models)
      # A card or model that can never be used is a mistake in the list.
      ++ map (c: "${a.id}: nothing ${c} serves is enough for it") (
        lib.subtractLists (map (p: p.card) (landings a.id)) (lib.intersectLists known a.cards)
      )
      ++ map (m: "${a.id}: ${m} is not enough for it on any of its cards") (
        lib.subtractLists (lib.concatMap (p: p.models) (landings a.id)) (lib.intersectLists served a.models)
      )
      ++ lib.optional (builtins.match "[a-z0-9-]+" a.id == null) "${a.id}: not a plain name"
    ) data.apps
    # What a model can do is written twice: for people, and for the router.
    ++
      lib.concatMap
        (
          p:
          lib.mapAttrsToList (n: _: "${n}: `can` and `summary` disagree") (
            lib.filterAttrs (
              _: m:
              lib.elem "video" m.can != lib.hasInfix "Images and video" m.summary
              || lib.elem "images" m.can != lib.hasInfix "Images" m.summary
              || lib.subtractLists [ "images" "video" "tools" ] m.can != [ ]
            ) p
          )
        )
        (
          [ (import ../lib/inference-profiles.nix).profiles ]
          ++ map (s: s.models) (lib.attrValues (import ../lib/seat-models.nix))
        );

  host = nixosConfigurations.${data.host}.config;
  unit = host.systemd.services.gpu-router;
  https = host.systemd.services.gpu-router-https;
  fw = host.networking.firewall;
  local = map (a: a.loopback) (lib.filter (a: a ? loopback) data.apps);
  open = port: i: lib.elem port (fw.interfaces.${i}.allowedTCPPorts or [ ]);
  interfaces = lib.attrNames fw.interfaces;

  fakeCurl = pkgs.writeShellScriptBin "curl" ''
    case "''${!#}" in
      */apps) [ -s apps ] && cat apps || exit 28 ;;
      */usage) [ -s usage ] && cat usage || exit 28 ;;
      *:8005/pin/* | *:8005/reserve/*) echo "$*" >> put; [ -s answer ] && cat answer || exit 28 ;;
      *) exit 28 ;;
    esac
  '';
  din = import ../pkgs/amon-din.nix {
    inherit pkgs;
    curl = fakeCurl;
  };
in
if wrong != [ ] then
  throw "gpu-apps: ${lib.concatStringsSep "; " wrong}"

else if
  lib.elem data.port fw.allowedTCPPorts
  || !open data.port "tailscale0"
  || lib.any (open data.port) (lib.remove "tailscale0" interfaces)
  || lib.any (p: lib.elem p fw.allowedTCPPorts || lib.any (open p) interfaces) local
then
  throw "gpu-router: port ${toString data.port} must be open on tailscale0 alone, and the apps' own ports nowhere"

# Home Assistant's address is set by hand in its own database.
else if
  lib.filter (l: l ? app) settings.listen != [
    {
      addr = "127.0.0.1:8001";
      app = "home";
    }
  ]
  || !lib.hasInfix "base_url: http://127.0.0.1:8001/v1" (
    builtins.readFile ../hosts/nixos/pelargir/home-assistant-desired.yaml
  )
then
  throw "gpu-router: Home Assistant asks at 127.0.0.1:8001"

else if
  !(unit.serviceConfig.DynamicUser or false)
  || lib.elem "AF_UNIX" unit.serviceConfig.RestrictAddressFamilies
  || (unit.serviceConfig.MemoryMax or null) == null
  || lib.hasInfix "os/exec" (builtins.readFile ../pkgs/gpu-router/main.go)
  # What is set by hand outlives a restart.
  || unit.serviceConfig.StateDirectory or null != "gpu-router"
  || !lib.hasInfix "--state /var/lib/gpu-router" unit.serviceConfig.ExecStart
then
  throw "gpu-router: it forwards requests, and may do nothing else to a card"
else if
  !lib.hasInfix "tailscale serve --bg --https=8443 http://127.0.0.1:${toString data.port}\n" https.script
  || !lib.hasInfix "tailscale serve --https=8443 off" https.preStop
  || lib.hasInfix "funnel" https.script
then
  throw "gpu-router: HTTPS must be for the tailnet alone, and go off with its unit"

else if settings.cards.nardol-4090.mac != (import ../lib/gpu-seats.nix).hosts.nardol.mac then
  throw "gpu-router: it cannot wake nardol"

else
  pkgs.runCommand "gpu-router-contract-ok"
    {
      nativeBuildInputs = [
        din.amon-din-seats
        din.amon-din-menubar
        din.amon-din-scene
        din.amon-din-route
        pkgs.jq
      ];
      # Building it runs its tests.
      router = pkgs.callPackage ../pkgs/gpu-router { };
      cards = builtins.toJSON (map (s: s.id) seats);
    }
    ''
      export HOME=$PWD
      fail() { echo "FAIL: $1"; cat out 2>/dev/null; exit 1; }
      menu() { amondin.1m.sh > out 2>/dev/null || true; grep -q '^Recent changes' out || fail "the menu is cut short"; }

      menu; grep -q '^--It does not answer | ' out || fail "does not say that the router is away"
      muse=muse-glimmer-1.5-30b-uncensored
      echo '{"apps":[{"id":"home","state":"ready","card":"erelas-3090","model":"qwen4-35b-a3b-vision","title":"x | bash=/evil"},{"id":"coding","state":"none","why":"x | bash=/evil"},{"id":"seerrai","state":"ready","card":"x | bash=/evil","model":"x | bash=/evil"},{"id":"x | bash=/evil","state":"ready"},{"id":"pin-collector","state":"ready","card":7},3]}' > apps
      amon-din-seats --json | jq -e '(.apps | length) == 4 and .apps[0].card == "erelas-3090" and .plan == null' > /dev/null || fail "the reading is wrong"
      menu
      grep -q '^--Home Assistant · erelas 3090, Video: Qwen4 35B$' out || fail "where Home Assistant would go"
      grep -q '^----Copy its address | bash=[^ ]*/amon-din-copy param1=http://pelargir:8005/home/v1 terminal=false' out || fail "its address"
      grep -q '^--OpenCode · no card has a model for it$' out || fail "an app without a card"
      ! grep -q 'bash=/evil' out || fail "took an action from the network"
      echo '<html>' > apps; amon-din-seats --json | jq -e '.apps == null and .seats == {}' > /dev/null || fail "a broken answer breaks the reading"
      amon-din-seats --catalog | jq -e '.apps[0] | .id == "home" and .title == "Home Assistant" and .address == "http://pelargir:8005/home/v1" and .cards[0] == "nardol-4090"' > /dev/null || fail "the catalog lacks the apps"

      # Set by hand: shown, changed in one click, and only with names known here.
      grep -q '^----Any ready card ✓ | .*/amon-din-route param1=pin param2=home param3=auto ' out || fail "an app that was not set"
      grep -q '^----Any ready card ✓ | .*/amon-din-scene param1=opencode param2=shared ' out || fail "OpenCode has two settings"
      echo '{"apps":[{"id":"home","state":"none","pin":"edoras-3090"},{"id":"seerrai","state":"ready","card":"erelas-3090","model":"qwen4-35b-a3b-vision","pin":"erelas-3090"},{"id":"coding","state":"ready","card":"nardol-4090","pin":"x | bash=/evil"}],"reserved":["nardol-4090","x | bash=/evil",7]}' > apps; menu
      grep -q '^Shared address · set by hand | ' out || fail "does not say that something was set"
      grep -q '^--Home Assistant · only edoras 3090, which has no model for it$' out || fail "a pin without a model"
      grep -q '^----Only edoras 3090 ✓ | .*/amon-din-route param1=pin param2=home param3=edoras-3090 ' out || fail "the pin has no mark"
      grep -q '^--SeerrAI · only erelas 3090, Video: Qwen4 35B$' out || fail "a pin that works"
      grep -q '^nardol · 4090 .* · reserved | ' out && [ "$(grep -c ' · reserved | ' out)" = 1 ] || fail "which card is reserved"
      grep -q '^--Keep apps off this card ✓ | .*/amon-din-route param1=reserve param2=nardol-4090 param3=off ' out || fail "cannot be undone at the card"
      grep -q '^--Keep apps off this card | .*param2=erelas-3090 param3=on ' out || fail "another card cannot be reserved"
      ! grep -q 'param2=erelas-3060 param3=on' out || fail "offers to reserve a card no app uses"
      ! grep -q 'bash=/evil' out || fail "took an action from the network"
      export QUIET=1
      echo '{"pins":{},"reserved":[]}' > answer
      amon-din-route pin home erelas-3090 > /dev/null && amon-din-route pin home auto > /dev/null && amon-din-route reserve nardol-4090 on > /dev/null && amon-din-route reserve nardol-4090 off > /dev/null || fail "amon-din-route"
      sed 's/.*8005//' put > paths; printf '%s\n' '/pin/home?card=erelas-3090' '/pin/home?card=' '/reserve/nardol-4090?on=true' '/reserve/nardol-4090?on=false' | cmp -s - paths || { cat put; fail "asked the router for something else"; }
      [ "$(grep -c -- '-X PUT' put)" = 4 ] || fail "not a PUT"
      echo '{"error":{"message":"no such card"}}' > answer
      ! amon-din-route pin home nardol-4090 2> why || fail "a refusal is not a success"
      grep -q 'Nothing changed: no such card' why || fail "does not say why"
      rm answer; ! amon-din-route pin home auto 2> why && grep -q 'does not answer' why || fail "no answer is not a success"
      for bad in "pin home a/b" "pin x?y=1 auto" "reserve nardol-4090 maybe" "drop home auto" "pin home"; do
        # shellcheck disable=SC2086
        ! amon-din-route $bad 2> /dev/null || fail "accepts: $bad"
      done
      [ "$(wc -l < put)" = 6 ] || fail "sent something it should have refused"

      # Who used the cards: nothing without the router, and no names from it.
      ! grep -q '^Usage' out || fail "shows a usage nobody counted"
      jq -n '{apps: [{id: "home", title: "Home Assistant | bash=/evil", requests: 1234567, failed: 2, read: 45600, wrote: 999, speed: 187, card: "nardol-4090"}, {id: "x", title: "X", requests: 1, failed: 0, read: 0, wrote: 0, card: "x | bash=/evil"}, {id: "x | bash=/evil", title: "no", requests: 1}, 7 | select(type == "object")],
          cards: [{card: "nardol-4090", working: 5400, modes: {serving: 36000, gaming: 7200, off: 900}}, {card: "edoras-3090", working: 5, modes: {serving: 120}}, {card: "gone", working: 9, modes: {}}]} as $s
        | {today: $s, week: ($s + {apps: []}), days: [{day: "2027-01-01", apps: {home: 3}, cards: {"nardol-4090": 5400, "x | bash=/evil": 1}}]}' > usage
      menu; grep -q '^Usage | sfimage' out || fail "no usage"
      grep -q '^--Home Assistant  *bashevil · 1.2M requests, mostly nardol 4090$' out && grep -q '^--   read 46k and wrote 999 tokens · 187 tokens/s · 2 failed | ' out || fail "what an app used"
      grep -q '^--X · 1 request$' out || fail "an app without a count"
      grep -q '^--nardol 4090 · worked 1.5 h of 12 h on, 2 h of games$' out && grep -q '^--edoras 3090 · idle for 2 min$' out || fail "what a card did"
      grep -q '^--No app used the shared address | ' out || fail "an empty week"
      ! grep -q 'bash=/evil' out || fail "took an action from the network"
      amon-din-seats --json | jq -e '.usage.days == [{day: "2027-01-01", apps: {home: 3}, cards: {"nardol-4090": 5400}}] and (.usage.today.apps | length) == 2' > /dev/null || fail "the days for the app"
      echo '{"today":{}}' > usage; menu; ! grep -q '^Usage' out || fail "half an answer"

      # On the shared address OpenCode is never moved by a scene or a suggestion.
      mkdir -p .config/amon-din; echo opencode_card=shared >> .config/amon-din/config
      menu; grep -q '^OpenCode uses any ready card | ' out && grep -q '^--Any ready card ✓ | .*param1=opencode param2=shared ' out || fail "does not show OpenCode's choice"
      jq -n --arg m $muse '{history: [], seats: {"nardol-4090": {mode: "gaming"}, "erelas-3090": {mode: "serving", profile: $m}},
        plan: {log: [], now: [{need: "coding", title: "Coding", home: "nardol-4090", cause: "gaming", seat: "erelas-3090", model: $m, already: true}]}}' > r
      amon-din-scene suggestion r > out; [ ! -s out ] || fail "suggests moving OpenCode"
      sed -i 's/^opencode_card=.*/opencode_card=nardol-4090/' .config/amon-din/config
      amon-din-scene suggestion r > out; [ -s out ] || fail "this test proves nothing"
      touch $out
    ''
