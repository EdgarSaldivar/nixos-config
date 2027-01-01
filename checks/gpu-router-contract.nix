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
  fw = host.networking.firewall;
  local = map (a: a.loopback) (lib.filter (a: a ? loopback) data.apps);
  open = port: i: lib.elem port (fw.interfaces.${i}.allowedTCPPorts or [ ]);
  interfaces = lib.attrNames fw.interfaces;

  fakeCurl = pkgs.writeShellScriptBin "curl" ''
    case "''${!#}" in
      */apps) [ -s apps ] && cat apps || exit 28 ;;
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
then
  throw "gpu-router: it forwards requests, and may do nothing else to a card"

else if settings.cards.nardol-4090.mac != (import ../lib/gpu-seats.nix).hosts.nardol.mac then
  throw "gpu-router: it cannot wake nardol"

else
  pkgs.runCommand "gpu-router-contract-ok"
    {
      nativeBuildInputs = [
        din.amon-din-seats
        din.amon-din-menubar
        din.amon-din-scene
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
      grep -q '^--Home Assistant · erelas 3090, Video: Qwen4 35B | bash=[^ ]*/amon-din-copy param1=http://pelargir:8005/home/v1 terminal=false' out || fail "where Home Assistant would go"
      grep -q '^--OpenCode · no card has a model for it | ' out || fail "an app without a card"
      ! grep -q 'bash=/evil' out || fail "took an action from the network"
      echo '<html>' > apps; amon-din-seats --json | jq -e '.apps == null and .seats == {}' > /dev/null || fail "a broken answer breaks the reading"
      amon-din-seats --catalog | jq -e '.apps[0] == {id: "home", title: "Home Assistant", address: "http://pelargir:8005/home/v1"}' > /dev/null || fail "the catalog lacks the apps"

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
