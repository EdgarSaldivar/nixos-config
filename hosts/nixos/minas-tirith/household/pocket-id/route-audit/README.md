# Offline Authentik router inventory

Run this audit before designing any gateway migration. It reads declared routing
inputs, emits JSON to stdout, and changes no delivery configuration. Expected
host-closure delta: **none on every host**; nothing imports this audit at runtime.

`inventory.nix` imports the existing catalog, release inputs and production
renderer. Its only package adapter captures `writeText` arguments as strings:
there is no copied route renderer, derivation build or delivery activation.
`audit.rb` parses those rendered YAML/JSON documents and inventories every
application router, the separately rendered dashboard, and the callback bypass.
Rows include host aliases, complete rules, middleware chains, priorities,
services, API hazard classes and migration guidance. Disabled routes are explicit.

`policy.rb` is a review boundary, independent of the rollout switches. It expects
14 application gates plus the dashboard. It intentionally fails when a route is
added/removed, a reviewed gate disappears, or an edge authentication middleware
is attached to a native-login route. Review a policy change against the routing
source; do not regenerate the policy from the rollout list to make a failure pass.

## Reproduce without network access

The controller must run Nix; managed workers cannot. Use the **already cached,
repository-lock-matching nixpkgs source's absolute `lib` path** for `NIXPKGS_LIB`.
If that source is unavailable, stop and report the missing offline prerequisite.
No registry lookup, flake resolution, package installation or remote builder is
needed. `--impure` permits the explicit local paths; it does not fetch inputs.
Retain the source revision/diff and the library store path with review evidence.

From the repository root, with `NIXPKGS_LIB` set:

```sh
AUDIT=hosts/nixos/minas-tirith/household/pocket-id/route-audit
nix eval --offline --impure --json --expr "import ./$AUDIT/inventory.nix { libPath = $NIXPKGS_LIB; }" > "$AUDIT/inventory.json"
ruby "$AUDIT/audit.rb" "$AUDIT/inventory.json" > "$AUDIT/report.json"
ruby "$AUDIT/test_audit.rb" "$AUDIT/inventory.json"
```

Check each command's exit status before using its output; a failed command may
leave an empty output file. Repeating evaluation and audit with identical inputs
must produce byte-identical JSON. Reports contain source SHA-256 hashes, checker
hashes and the library path, with no timestamp. `inventory.json` and `report.json`
are disposable review artifacts, not checked-in snapshots or delivery inputs.

The worker-safe checker test uses only Ruby standard libraries:

```sh
ruby hosts/nixos/minas-tirith/household/pocket-id/route-audit/test_audit.rb
```

Without a JSON argument this uses synthetic route documents and the repository's
static ingress manifest. It proves the checker rejects mutations, **not** that
Nix evaluated successfully. With the controller's JSON argument the same tests
mutate actual renderer output. Checks cover every required gate and native-login
exception, dashboard omission, callback host coverage and narrowing, missing and
extra routers, duplicate files, indirect middleware chains, unresolved references,
new providers and the Beszel identity header.

## Migration acceptance, under later separate authorization

Pocket ID supplies OIDC identity; it does not itself replace Traefik ForwardAuth.
Any gateway needs its own reviewed integration, per-application authorization and
recovery plan. Keep native application authentication and existing Authentik
clients/data intact while testing. Do not blanket-exempt `/api` to fix a client.

1. Save the baseline inventory and compare the candidate by router, host alias,
   rule, priority, middleware and service. Explain every difference. A future
   gateway changes this Authentik-specific contract deliberately; retain the
   independent protected/native route sets. Compare the actual provider inputs
   separately before deployment: offline output cannot discover stale files.
2. In an authorized isolated test environment, use fresh anonymous, allowed and
   denied-user sessions on **every gated host**. Test deep links, callback return,
   logout/expiry and recovery. An anonymous HTML page returning 200 is not proof
   of access; verify protected content/API denial. Verify application roles,
   including Bigcapital's Accounting users versus administrator access.
3. Exercise dashboard `/dashboard/` **and `/api`**, ARR API-key clients, download
   RPC, opencode streams/CLI, and Scrutiny collectors on their configured private
   path. Check status, content type and response body: HTML login redirects must
   not masquerade as JSON success. Native/API authentication stays enabled;
   client compatibility is a migration blocker, not permission to weaken access.
4. Beszel needs trusted email-header identity and its mTLS backend boundary.
   Verify spoofed identity headers cannot sign in, an allowed identity works,
   denied users fail, and streaming connections survive. Do not merely rename
   the old header or trust arbitrary client-supplied email.
5. Preserve Plex's native login/token/device and playback paths (anonymous `/`
   is expected to return 401). Verify reader/request apps' native or configured
   OIDC login, OPDS, mobile clients, downloads and audio playback where supported.
   Check both Overseerr aliases and existing media logins. No extra edge login
   should appear. Also exercise Nextcloud DAV/sync and Immich uploads.
6. For Bigcapital, test SPA and API access together. Keep `/bigcapital-files/`
   outside the browser gate: test an authorized server upload, valid download,
   rejected unsigned/expired access and preserved bucket/path restrictions using
   disposable test data. Keep the callback bypass limited to its exact host set
   and outpost prefix; confirm it cannot expose unrelated backend paths.
7. Rehearse rollback to the reviewed previous router/gateway configuration and
   verify anonymous denial and native logins again. Preserve identity storage,
   passkeys and application accounts. Follow repository review, local validation
   and master-only deployment rules for any later delivery change.

## Boundaries

The inventory covers the repository's catalog and generated gate file, bounded
by the static Traefik manifest's file-only provider configuration. It rejects
new providers, external static config and entrypoint-wide middleware until the
audit is extended. Runtime files (including any old hand-maintained dashboard
fallback), stale provider entries and host drift are not repository evidence.
Rule strings are recorded, not evaluated by a Traefik engine. This audit cannot
prove rule overlap, application settings, DNS/TLS, live authentication, client
compatibility or authorization-group correctness. Controller-owned Nix evaluation,
formatting, full flake checks on both required platforms, all-host evaluation and
closure comparison remain separate repository gates.
