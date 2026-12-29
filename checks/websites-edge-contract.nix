{
  lib,
  pkgs,
  ...
}:

# The front pages share their names with the apps' APIs, so this proves on a real Traefik,
# with the production catalog and renderer, that each request reaches the right one: the
# page's files reach the static server, everything else still reaches the app (or nothing),
# and nothing matches two routes.
let
  dungeonScriber = import ../hosts/nixos/minas-tirith/dungeon-scriber-release.nix;
  catalog = import ../hosts/nixos/minas-tirith/traefik-routes/catalog.nix {
    pinCollectorRelease = import ../hosts/nixos/minas-tirith/pin-collector-release.nix // {
      enabled = true;
    };
    dungeonScriberRelease = dungeonScriber // {
      public = dungeonScriber.public // {
        enable = true;
      };
    };
  };
  rendering = import ../hosts/nixos/minas-tirith/traefik-routes/render.nix {
    inherit lib pkgs;
    inherit (catalog) authentikRollout legacyBasicAuthFallbackRoutes routes;
  };
  names = [
    "pin-collector"
    "pin-collector-website"
    "dungeon-scriber"
    "dungeon-scriber-website"
  ];
  files = map (name: lib.findFirst (e: e.name == name) null rendering.rendered) names;
  backend = pkgs.writeText "backend.py" ''
    import http.server, sys
    class H(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.end_headers()
            # /echo says which address header reached it.
            told = self.headers.get("CF-Connecting-IP") if self.path == "/echo" else None
            self.wfile.write((sys.argv[2] + (" " + told if told else "")).encode())
        def log_message(self, *a):
            pass
    http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
  '';
in
pkgs.runCommand "websites-edge-contract"
  {
    nativeBuildInputs = [
      pkgs.traefik
      pkgs.python3
      pkgs.curl
      pkgs.gnused
      pkgs.gnugrep
      pkgs.coreutils
    ];
  }
  ''
    set -euo pipefail
    fail() { echo "websites-edge-contract: $*" >&2; cat traefik.log >&2 || true; exit 1; }
    eport=18453
    mkdir dyn
    ${lib.concatMapStringsSep "\n" (e: ''
      sed -e 's#http://websites.websites.svc.cluster.local:8080#http://127.0.0.1:18311#' \
          -e 's#http://\(api\|server\).pin-collector.svc.cluster.local:8000#http://127.0.0.1:18312#' \
          -e 's#http://api.dungeon-scriber.svc.cluster.local:3001#http://127.0.0.1:18313#' \
          ${e.file} > dyn/${e.name}.yml
      grep -q 'http://127.0.0.1:' dyn/${e.name}.yml || fail "could not point ${e.name} at a stub"
    '') files}
    python3 ${backend} 18311 page & b1=$!
    python3 ${backend} 18312 pin-api & b2=$!
    python3 ${backend} 18313 ds-api & b3=$!
    traefik --entrypoints.https.address=127.0.0.1:$eport --entrypoints.https.http.tls=true \
      --providers.file.directory="$PWD/dyn" --log.level=INFO > traefik.log 2>&1 & t=$!
    trap 'kill $t $b1 $b2 $b3 2>/dev/null || true' EXIT

    # Who answers: page, pin-api, ds-api, or 404 from Traefik itself.
    who() {
      curl -sk --path-as-is --max-time 10 --resolve "$1:$eport:127.0.0.1" "https://$1:$eport$2" \
        | sed 's/^404 page not found$/none/'
    }
    expect() {
      local host=$1 want=$2 p got; shift 2
      for p in "$@"; do
        got=$(who "$host" "$p")
        [ "$got" = "$want" ] || fail "$host$p reached '$got', not '$want'"
      done
    }
    for i in $(seq 1 50); do
      [ "$(who pin.saldivar.io /health)" = pin-api ] && [ "$(who dungeon.saldivar.io /health)" = ds-api ] && break
      sleep 0.2
    done

    expect pin.saldivar.io page / '/?utm=x' /style.css /film.js /get.js /sky.js /img/kevin.webp /img/p/49.webp /f/inter.woff2
    expect pin.saldivar.io pin-api /health /admin /admin/ /admin/login /support /legal/privacy /legal/terms \
      /p/1 /p/1/picture /c/token /static/public.css /static/app-icon-180.png /auth/login /feedback /images/1 \
      /catalog/pins /me /.well-known/apple-app-site-association /favicon.ico /imgx /fx /style.css.map
    expect pin.saldivar.io none /ready /ready/ /img/../ready /img/..%2fready
    # Nobody makes up the address their sign-in tries are counted by.
    got=$(curl -sk --max-time 10 --resolve "pin.saldivar.io:$eport:127.0.0.1" -H 'CF-Connecting-IP: 203.0.113.9' "https://pin.saldivar.io:$eport/echo")
    [ "$got" = pin-api ] || fail "a made-up CF-Connecting-IP reached the app: '$got'"
    # Climbing out of the page's folders never ends at the static server.
    for p in /f/../admin /f/%2e%2e/admin /img/..%2fadmin /img/%252e%252e/x; do
      [ "$(who pin.saldivar.io "$p")" != page ] || fail "pin.saldivar.io$p reached the page"
    done

    expect dungeon.saldivar.io page / /style.css /app.js /films.js /light.js /img/icon.svg /l/hero-wide.webp /fonts/Alegreya-Medium.woff2
    expect dungeon.saldivar.io ds-api /health /v1/campaigns
    expect dungeon.saldivar.io none /ready /internal /internal/v1/jobs /img/../internal/v1/jobs /l/..%2finternal /admin /static/x

    # No request matches both of a name's routes: with one route's file gone, the other
    # must not pick up what it served.
    rm dyn/pin-collector-website.yml dyn/dungeon-scriber-website.yml
    for i in $(seq 1 50); do [ "$(who pin.saldivar.io /)" = none ] && break; sleep 0.2; done
    expect pin.saldivar.io none / /style.css /film.js /get.js /sky.js /img/kevin.webp /f/inter.woff2
    expect dungeon.saldivar.io none / /style.css /app.js /films.js /light.js /img/icon.svg /l/x /fonts/x

    echo "Front pages: every path reaches the page or the app, never both."
    touch $out
  ''
