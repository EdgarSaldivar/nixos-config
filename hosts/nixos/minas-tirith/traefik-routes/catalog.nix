{
  pinCollectorRelease,
  dungeonScriberRelease,
  pinCollectorServerRelease ? import ../pin-collector-server-release.nix,
}:
let
  # What the PinStellation front page (manifests/websites.yaml) takes over on the app's own
  # origin: `/` and the page's files, nothing else. One list, used by both routes below:
  # the page's route allows exactly these and the app's route excludes exactly these, so
  # the two rules can never both match a request (every router has priority 1, and a tie
  # would be settled arbitrarily).
  pinWebsite = {
    paths = [
      "/"
      "/style.css"
      "/film.js"
      "/get.js"
      "/sky.js"
    ];
    prefixes = [
      "/f/"
      "/img/"
    ];
  };

  # Authentik has deliberately separate publication and protection switches.
  # Publishing its login route does not protect an application; attaching
  # ForwardAuth does. Each accepted protection wave stays explicit so rollback
  # can detach only the affected applications.
  authentikRollout = {
    publish = true;
    # Maintainerr was the browser-tested canary before the ARR administration
    # wave. Native ARR authentication remains enabled behind this edge gate.
    protectedRoutes = [
      "maintainerr"
      "sonarr"
      "radarr"
      "lidarr"
      "animearr"
      "prowlarr"
      "deluge-vpn"
      "deluge-books"
      "gluetun"
      # Fleet operator dashboards. Neither has a usable native login in front of
      # it: Scrutiny has none, and Beszel trusts Authentik's email header.
      "scrutiny"
      "beszel"
      # A shell-capable agent server on dol-amroth; opencode's own password
      # stays on behind this gate (manifests/tailnet-services.yaml).
      "opencode"
      # Bigcapital's SPA and API. Not an administrator tool, but it holds the
      # owner's books, so the owner put it behind the gate as well as its own
      # login. Its attachment bucket (`bigcapital-files`) is deliberately absent:
      # see that route.
      "bigcapital"
      "bigcapital-api"
    ];
    protectDashboard = true;
  };
in
{
  inherit authentikRollout;

  # Only administrator-facing applications belong here. Native/user-facing
  # identity services deliberately retain their own login flows.
  # Bigcapital is the one exception, by the owner's decision: financial records
  # get the gate in addition to the app's own login. Its Authentik application
  # admits `Accounting users` as well as `authentik Admins`, so a bookkeeper can
  # be let in without becoming an Authentik administrator.
  authentikCandidateRoutes = [
    "maintainerr"
    "sonarr"
    "radarr"
    "lidarr"
    "animearr"
    "prowlarr"
    "deluge-vpn"
    "deluge-books"
    "gluetun"
    "scrutiny"
    "beszel"
    "opencode"
    "bigcapital"
    "bigcapital-api"
  ];

  # These have no acceptable native fallback. BasicAuth is attached only when an
  # operator explicitly detaches Authentik, never in the steady-state path.
  legacyBasicAuthFallbackRoutes = [
    "maintainerr"
    "lidarr"
    # Scrutiny has no authentication of its own, and Beszel's header login is
    # meaningless without Authentik in front of it.
    "scrutiny"
    "beszel"
    # Detaching Authentik must never leave a shell-capable agent one password away.
    "opencode"
  ];

  # Migrated services. Add a row here in the SAME commit as the k8s manifest.
  #
  # hosts       — public hostnames. A LIST: several services answer on more than
  #               one, and a single-host field would silently drop the second.
  # namespace   — k8s namespace.
  # port        — the Service port (not the container port).
  # middlewares — optional route-specific middlewares. Administrator authentication
  #               is derived centrally by the renderer so a route cannot silently
  #               omit the active Authentik gate or its rollback fallback.
  routes = {
    # Always render this filename. When disabled it overwrites the live router
    # with `http: {}` rather than leaving stale configuration served.
    authentik = {
      hosts = [ "auth.saldivar.io" ];
      namespace = "authentik";
      serviceName = "authentik-server";
      port = 9000;
      enabled = authentikRollout.publish;
    };
    # Household passkey sign-in uses Pocket ID's own login.
    pocket-id = {
      hosts = [ "id.saldivar.io" ];
      namespace = "pocket-id";
      port = 1411;
      middlewares = [
        "pocket-operator-limit@file"
      ];
      dynamic.middlewares = {
        pocket-operator-limit.rateLimit = {
          average = 15;
          burst = 80;
        };
      };
    };
    # BookOrbit uses its own login. Keep its limit independent of Pocket ID's.
    bookorbit = {
      hosts = [ "library.saldivar.io" ];
      namespace = "bookorbit";
      port = 3000;
      middlewares = [ "bookorbit-login-limit@file" ];
      dynamic.middlewares.bookorbit-login-limit.rateLimit = {
        average = 15;
        burst = 80;
      };
    };
    audiobookshelf = {
      hosts = [ "listen.saldivar.io" ];
      namespace = "books";
      port = 80;
    };
    kavita = {
      hosts = [ "books.saldivar.io" ];
      namespace = "books";
      port = 5000;
    };
    komga = {
      hosts = [ "komga.saldivar.io" ];
      namespace = "media";
      port = 25600;
    };
    # Atomic media wave. These land together because their saved application
    # configuration uses bare names that only resolve within the shared namespace.
    tautulli = {
      hosts = [ "tautulli.saldivar.io" ];
      namespace = "media";
      port = 8181;
    };
    overseerr = {
      # Both names resolve publicly; dropping either produces a silent 404.
      hosts = [
        "requests.saldivar.io"
        "overseer.saldivar.io"
      ];
      namespace = "media";
      port = 5055;
    };
    # deluge-books and deluge-vpn are staged early on purpose. At priority 1 these
    # routes cannot outrank their docker routers, so they remain inert until docker
    # stops and then take over without putting a host activation in the downtime
    # window.
    #
    # books-dl targets the netns trio's qBittorrent WebUI. The Service is named
    # `gluetun` (readmeabook's configured download-client host), and backend DNS is
    # derived from the route key, so that key and its books namespace are load-bearing.
    #
    # nextcloud is staged early for the same priority-based handoff. Port 80 is
    # intentional: the container serves HTTP and OVERWRITEPROTOCOL=https makes it
    # emit HTTPS URLs behind Traefik.
    nextcloud = {
      hosts = [ "drive.saldivar.io" ];
      namespace = "nextcloud";
      port = 80;
    };
    immich = {
      # Staged at priority 1. Its measured ingress baseline is 200 and the former
      # docker route also sent HTTPS ingress to the application's port 8080.
      hosts = [ "immich.saldivar.io" ];
      namespace = "immich";
      port = 8080;
    };
    gluetun = {
      hosts = [ "books-dl.saldivar.io" ];
      namespace = "books";
      port = 8080;
    };
    deluge-vpn = {
      hosts = [ "bt.saldivar.io" ];
      namespace = "media";
      port = 8112;
    };
    deluge-books = {
      hosts = [ "btbooks.saldivar.io" ];
      namespace = "media";
      port = 8112;
    };
    prowlarr = {
      hosts = [ "prowlarr.saldivar.io" ];
      namespace = "media";
      port = 9696;
    };
    sonarr = {
      hosts = [ "sonarr.saldivar.io" ];
      namespace = "media";
      port = 8989;
    };
    radarr = {
      hosts = [ "radarr.saldivar.io" ];
      namespace = "media";
      port = 7878;
    };
    lidarr = {
      hosts = [ "lidarr.saldivar.io" ];
      namespace = "media";
      port = 8686;
    };
    animearr = {
      hosts = [ "anime.saldivar.io" ];
      namespace = "media";
      port = 8989;
    };
    maintainerr = {
      hosts = [ "maintainerr.saldivar.io" ];
      namespace = "media";
      port = 6246;
    };
    wrapperr = {
      hosts = [
        "stats.saldivar.io"
        "wrapperr.saldivar.io"
      ];
      namespace = "media";
      port = 8282;
    };
    shelfmark = {
      hosts = [ "requestbooks.saldivar.io" ];
      namespace = "media";
      port = 8084;
    };
    # The docker label set carries no middlewares, so neither does this. Its
    # `loadbalancer.server.port` is 8096 — the HTTP port; 8920 is jellyfin's own
    # HTTPS listener and is reached on the host port, not through traefik.
    jellyfin = {
      hosts = [ "jellyfin.saldivar.io" ];
      namespace = "media";
      port = 8096;
    };
    # Baseline is 401, NOT 200 — plex answers unauthenticated requests at `/` with
    # 401 and that is healthy. A 200 would mean something else is answering.
    plex = {
      hosts = [ "plex.saldivar.io" ];
      namespace = "media";
      port = 32400;
    };
    # `books`, not `media` — it lands beside audiobookshelf, its configured backend
    # and the only one of its three peers it can resolve natively. Baseline 200.
    readmeabook = {
      hosts = [ "bookrequests.saldivar.io" ];
      namespace = "books";
      port = 3030;
    };
    # `media`, because its bare-name edge is `http://tautulli:8181`. The route key is
    # intentionally `tracearr`, unlike the old docker router `trace`, so generated
    # `k8s-tracearr` cannot collide with `trace@docker`.
    tracearr = {
      hosts = [ "trace.saldivar.io" ];
      namespace = "media";
      port = 3000;
    };
    # Host-native NixOS services on minas, reached through selector-less Services
    # in `monitoring` (manifests/node-services.yaml). Scrutiny stays reachable on
    # the tailnet for the fleet's collectors; this route is the browser path.
    scrutiny = {
      hosts = [ "scrutiny.saldivar.io" ];
      namespace = "monitoring";
      port = 9080;
    };
    # Fleet metrics hub (minas-tirith/beszel-hub.nix).
    beszel = {
      hosts = [ "status.saldivar.io" ];
      namespace = "monitoring";
      port = 8090;
      # Mutual TLS to the host-side gate: Traefik presents the client certificate
      # only it holds and verifies the gate's server certificate. Defined in
      # beszel-gate.yml, written on minas by beszel-hub.nix.
      scheme = "https";
      serversTransport = "beszel-gate@file";
    };
    # opencode on dol-amroth, reached over the tailnet through a selector-less
    # Service in `tailnet` (manifests/tailnet-services.yaml).
    opencode = {
      hosts = [ "opencode.saldivar.io" ];
      namespace = "tailnet";
      port = 4096;
    };
    pin-collector = {
      hosts = [ "pin.saldivar.io" ];
      namespace = "pin-collector";
      # Python's Service or the Rust server's (pin-collector-server-release.nix, `visitors`).
      serviceName = if pinCollectorServerRelease.visitors == "rust" then "server" else "api";
      port = 8000;
      # Both count sign-in tries and the like by CF-Connecting-IP when a request has one. This name is DNS only, so
      # whoever sends that header made it up; without it they count by the address Traefik saw. Should the name ever go
      # behind Cloudflare, this has to go, or all collectors share the limits of a few Cloudflare addresses.
      middlewares = [ "pin-collector-address@file" ];
      dynamic.middlewares.pin-collector-address.headers.customRequestHeaders.CF-Connecting-IP = "";
      # Readiness performs dependency I/O for kubelet; keep it off the public
      # router even though in-process checks are separately bounded.
      # The front page and its files belong to `pin-collector-website`.
      excludedPaths = [ "/ready" ] ++ pinWebsite.paths;
      excludedPathPrefixes = pinWebsite.prefixes;
      enabled = pinCollectorRelease.enabled;
    };
    pin-collector-website = {
      hosts = [ "pin.saldivar.io" ];
      namespace = "websites";
      serviceName = "websites";
      port = 8080;
      allowedPaths = pinWebsite.paths;
      allowedPathPrefixes = pinWebsite.prefixes;
      rejectedPathPatterns = [ "(\\.\\.|//|%)" ];
    };
    # ADR 0010 §4. The app authenticates its own users, so no Authentik gate.
    #
    # ALLOWLIST: only the public API (/v1/...) and /health are routed. /internal/v1
    # (the worker protocol, tailnet Serve only) and /ready (dependency I/O for kubelet,
    # which probes the Pod IP directly) match no router and get Traefik's 404.
    # Traefik does NOT reliably resolve dot segments before routing: with nixpkgs'
    # Traefik 3.3.3 `/v1/../internal/...` and `/v1/%2e%2e/internal/...`, and with
    # 3.7.8 `/v1/..%2finternal/...`, matched /v1/ and reached the backend verbatim. So any decoded path containing `..`, `//` or a
    # literal `%` (double encoding) is refused at the edge too; no API path uses one.
    #
    # Request bodies stream: no buffering middleware is attached, so chunked audio is
    # never held in memory at the edge, and the API enforces its own per-route body
    # limits. Time is bounded twice. The https entrypoint (static args in
    # manifests/traefik.yaml) limits reading a whole request to 30 min, raised from
    # the 60 s default for large Immich uploads, and keep-alive idle to the 180 s
    # default. This route's serversTransport bounds the backend:
    # 5 s to connect, 60 s from the end of the request to the response headers (SSE
    # live streams send headers at once), and 90 s idle for pooled connections.
    #
    # X-Forwarded-For: the https entrypoint trusts forwarded headers only from
    # Cloudflare's ranges (forwardedHeaders.trustedIPs), and this name is DNS only.
    # For every other peer Traefik discards incoming X-Forwarded-* and sets the peer
    # address, so the rightmost entry is always the real client and the API's one
    # trusted hop (TRUST_PROXY_HOPS=1) reads it. Other headers, X-Request-Id
    # included, pass unchanged.
    dungeon-scriber = {
      hosts = [ dungeonScriberRelease.public.hostname ];
      namespace = "dungeon-scriber";
      serviceName = "api";
      port = 3001;
      allowedPathPrefixes = [ "/v1/" ];
      allowedPaths = [ "/health" ];
      rejectedPathPatterns = [ "(\\.\\.|//|%)" ];
      # Explicit denials on top of the allowlist, so widening it later (say, to "/")
      # can never expose the worker protocol or readiness.
      excludedPaths = [ "/ready" ];
      excludedPathPrefixes = [ "/internal" ];
      middlewares = [ "k8s-dungeon-scriber-headers@file" ];
      serversTransport = "k8s-dungeon-scriber@file";
      dynamic = {
        middlewares.k8s-dungeon-scriber-headers.headers = {
          # One year, this host only, no preload list.
          stsSeconds = 31536000;
          stsIncludeSubdomains = false;
          stsPreload = false;
          forceSTSHeader = true;
          contentTypeNosniff = true;
        };
        serversTransports.k8s-dungeon-scriber.forwardingTimeouts = {
          dialTimeout = "5s";
          responseHeaderTimeout = "60s";
          idleConnTimeout = "90s";
        };
      };
      enabled = dungeonScriberRelease.public.enable;
    };
    # The front page (manifests/websites.yaml) on the API's name. Disjoint from the route
    # above, which matches only /v1/ and /health.
    dungeon-scriber-website = {
      hosts = [ dungeonScriberRelease.public.hostname ];
      namespace = "websites";
      serviceName = "websites";
      port = 8080;
      allowedPaths = [
        "/"
        "/style.css"
        "/app.js"
        "/films.js"
        "/light.js"
      ];
      allowedPathPrefixes = [
        "/fonts/"
        "/img/"
        "/l/"
      ];
      rejectedPathPatterns = [ "(\\.\\.|//|%)" ];
      middlewares = [ "k8s-dungeon-scriber-headers@file" ];
      enabled = dungeonScriberRelease.public.enable;
    };
    # Bigcapital at accounting.saldivar.io (manifests/bigcapital.yaml). Three routes on
    # one host, with DISJOINT rules: every router here has priority 1, so two rules
    # that could both match one request would tie and Traefik would pick arbitrarily.
    #   /api...              -> server   (Authentik + Bigcapital's own login)
    #   /bigcapital-files/... -> Garage  (S3 signature only; see below)
    #   everything else      -> webapp   (Authentik)
    # This is the split upstream's envoy.yaml makes, plus the bucket.
    bigcapital = {
      hosts = [ "accounting.saldivar.io" ];
      namespace = "bigcapital";
      serviceName = "webapp";
      port = 80;
      excludedPathPrefixes = [
        "/api"
        "/bigcapital-files/"
      ];
    };
    bigcapital-api = {
      hosts = [ "accounting.saldivar.io" ];
      namespace = "bigcapital";
      serviceName = "server";
      port = 3000;
      allowedPathPrefixes = [ "/api" ];
    };
    # ⛔ NOT Authentik-gated, deliberately, and it cannot be. Bigcapital has one S3
    # client: the server uploads through it AND it signs the presigned download URLs the
    # browser opens. Both must use an address the browser can reach, so S3_ENDPOINT is
    # this origin, and the server's own uploads cannot carry an Authentik session.
    # What protects it instead: every request needs a SigV4 signature from a Garage key
    # only the server holds, a download URL expires after 300 s, and this router matches
    # only the one bucket's path (never `/`, never the admin API on 3903). Object keys
    # are `<organizationId>/<uuid>`, so `..`, `//` and `%` in a decoded path are refused
    # at the edge: Traefik forwards dot segments unresolved (see dungeon-scriber above).
    bigcapital-files = {
      hosts = [ "accounting.saldivar.io" ];
      namespace = "bigcapital";
      serviceName = "garage";
      port = 3900;
      allowedPathPrefixes = [ "/bigcapital-files/" ];
      rejectedPathPatterns = [ "(\\.\\.|//|%)" ];
    };
  };
}
