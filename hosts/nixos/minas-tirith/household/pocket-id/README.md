# Pocket ID household sign-in

This directory declares a separate `pocket-id` namespace, a dedicated 5 GiB
`pocket-id-data` claim using `local-path-retain`, one SQLite writer on Minas,
and a ClusterIP Service. The image is pinned by version and digest. The runtime
Secret `pocket-id-runtime` must supply `encryption-key`; no Secret is generated.
Signup, email login codes, SMTP, LDAP, telemetry and external metadata fetches
are disabled. Egress is denied. Ingress on TCP 1411 is limited to Traefik in its own namespace and the
dedicated BookOrbit issuer proxy in this namespace. The proxy accepts only
BookOrbit on TCP 8443. It terminates TLS for `id.saldivar.io` using a dedicated
cert-manager certificate and forwards only discovery, JWKS, userinfo and token
requests. The browser continues to use public Traefik. Verify the
[private connection](../bookorbit/README.md) before adding a client.

The household catalog installs the namespace and deny policy first.
Enable `pocketIdEnabled` only after both are present. The public HTTPS route at
`id.saldivar.io` presents Pocket ID's own passkey login with the existing
`pocket-operator-limit` rate limit, without edge BasicAuth.
Authentik's namespace, storage, clients, routes and passkeys stay intact.
Verify network policy enforcement before enrolling users.

## Render and check offline

Use Ruby with its standard libraries; no gems or network access are needed:

```sh
ruby hosts/nixos/minas-tirith/household/pocket-id/test_contract.rb
ruby hosts/nixos/minas-tirith/household/pocket-id/render.rb --issuer "$POCKET_ID_ISSUER"
```

Set `POCKET_ID_ISSUER=https://id.saldivar.io` to match the production catalog. The renderer writes YAML to stdout only
after validation; do not pipe it directly to an apply command. Review the output.
The `.yaml.in` file is a template, not an applyable manifest.

The accepted format is `https://` plus a lowercase, fully qualified DNS hostname,
with no trailing slash, explicit port (even `:443`), path, query, fragment,
userinfo, IP literal, or whitespace. Reserved example/local names, the archived
experiment origin and `auth.saldivar.io` are rejected. Validation does not establish
DNS ownership or approval: record the final choice in the later delivery change.
The test hostname is synthetic input only. Rendering never creates a route.

## Operator setup, under a later approved deployment

1. Confirm the final origin, its ownership, certificate and private bootstrap path
   **before enrolling anyone**. Follow the repository [deployment rules](../../../../../AGENTS.md):
   review and merge delivery changes, run controller-owned local checks, then
   build and compare closures from `origin/master` before any approved switch.
   Secret delivery and catalog integration are separate work. Pick a permanent
   auto-deploy basename once; never rename an existing AddOn file.
2. Verify the Minas node label and the configured `local-path-retain` class
   (`Retain`, `WaitForFirstConsumer`). Confirm the new claim binds to a distinct
   Minas volume and is writable by UID/GID 65532; do not reuse Authentik or
   experiment data. The namespace and claim carry k3s `prune: "false"` labels.
   Retention does not protect against explicit deletion, disk failure or a lost
   encryption key. ReadWriteOnce is not a single-process lock: allow no second
   workload to mount this data.
3. Deliver the namespace and runtime Secret through the approved secret system.
   Use a newly generated encryption key (for example, 32 random bytes encoded as
   hex, without a trailing newline). Store it outside git, the Nix store, command
   arguments and logs, and retain a protected independent recovery copy. Project
   exactly `encryption-key` in `pocket-id-runtime` into namespace `pocket-id`.
   The file mount is read-only, mode 0440, readable through fsGroup 65532. The
   missing Secret/key must block startup. Preserve the key across upgrades and
   restores; replacing it is not routine rotation. Changes require a separately
   approved process and a Pod restart to ensure the application loads the value.
4. Arrange trusted TLS for private bootstrap at the **same final origin**, with a
   reviewed access path and explicit, narrow NetworkPolicy changes if a proxy is
   needed. Check both ingress policies and route rate limit before enrollment.
   Do not expose an unclaimed instance publicly. Verify
   denied ingress/egress from unrelated pods and confirm any API port-forward
   bypass is limited by operator RBAC. A ClusterIP alone is not an access control.
   Keep `TRUST_PROXY=false` until exact trusted proxy ranges and header handling
   are reviewed; never replace it with blanket trust.
5. During that controlled window, claim the first admin immediately and verify
   its identity. The first visitor can establish the initial admin; signup being
   disabled does not replace this gate. If someone else claimed it, isolate and
   investigate. Register two passkeys on separate authenticators, then sign out
   and verify each. Verify effective signup remains disabled after restart.
   Preserve Authentik as the existing services' login and recovery path.
6. Before publishing the public route, verify the returned discovery
   `issuer` equals `APP_URL` exactly, health probes pass, signup is closed, and
   backup/restore and admin recovery work. Create any future OIDC clients with
   individual secrets, exact HTTPS callback allowlists and explicit group access.
   Test denied users as well as allowed users. This is not authority to migrate
   clients, change ForwardAuth or place a gateway in front of existing apps.

## Passkeys and recovery

The browser must see the chosen origin with a trusted certificate. For private
bootstrap, private DNS or a local host mapping can resolve that same hostname;
neither changes the origin. Plain HTTP to a forwarded port, a temporary hostname,
or HTTPS on `:8443` is not the intended origin. Do not bypass TLS validation.
Changing the issuer later affects both OIDC configuration and WebAuthn origin/RP
identity; do not assume enrolled passkeys will migrate. Confirm the origin first.

Keep a second administrator with an independently tested passkey. For a lost
passkey, use that administrator's one-time login flow and enroll a replacement,
then revoke the lost credential. Rehearse sole-admin recovery on an isolated
restore with the pinned binary's `one-time-access-token` command and the same
configuration/key. Its output is sensitive; never record it in tickets or logs.
Verify replacement login after signing out. Do not weaken signup or enable public
email-code access to work around recovery.

## Backup, restore and rollback

- Take regular protected exports with the pinned `/app/pocket-id export --path -`
  command using the application's configuration and runtime key. Secure the
  resulting unencrypted ZIP immediately in encrypted backup storage; do not stream
  it into terminal logs. It includes users, passkeys, clients, settings and uploads,
  **but not the encryption key**. Retain that key separately, plus the image digest,
  rendered issuer and backup timestamp. Schedule and verify independent off-host
  copies in later backup integration; this directory adds no backup automation.
- Rehearse restoration into isolated, dedicated storage with no public route or
  production client traffic. Stop the target application, mount the target data
  and the same key, and run the pinned `/app/pocket-id import --yes --path -` with
  the protected archive on stdin. **Import replaces the target database and
  uploads**; positively identify the target namespace/claim first. Never import
  into Authentik or the active source claim. Start one writer and verify users,
  groups, uploads, client access/denial and both passkeys. Test passkeys through
  private resolution of the exact final origin, without sending real client
  callbacks to the restored instance.
- If using filesystem backups instead, quiesce the writer and copy the entire
  `/app/data` directory, including all database and journal/WAL files and uploads.
  A copy of one open SQLite file is not a consistent backup. Preserve ownership
  and the separately stored encryption key. Never attach production data to a
  second writer for a restore test.
- To roll back an upgrade, close the newly introduced access path, stop the
  writer through a reviewed source change, and preserve a recovery export of
  current state. Restore the matching pre-upgrade backup and original key with
  the previous pinned image; do not assume an older binary accepts a migrated
  database. Start one writer, verify login/discovery, then reopen approved access.
  A database restore can discard accounts or passkeys created since the backup.
- To suspend public sign-in, restore the edge BasicAuth definition and route
  attachment through a reviewed source change and approved deployment. Confirm
  anonymous requests are challenged and operator access still works. Keep the
  Pocket ID data and key intact; the gate also blocks household passkey login
  and OIDC clients until public access is restored.
- To retire Pocket ID, disable only its workload and access through reviewed
  source changes. Retain its namespace, claim, volume, key and backups. Do not
  delete a namespace, PVC or AddOn as a rollback shortcut;
  do not rely on removing an auto-deploy file to remove its objects. Leave
  Authentik and existing gateway routes unchanged.

## Source contract and verification limits

Production conventions were read from a `git archive` of
`5c4426584abc9fd3435f2c90133094af3b8b506d`: `AGENTS.md`, Pelargir's explicit
manifest catalog, retained storage class, and the Authentik and Garage manifests.
The pinned image, runtime configuration, probes and recovery/export commands are
carried from `experiments/minas-option-a/identity` at archived commit
`b8511de8b396704cd17f27250ddb5bd469f18a42`; its `private-tls` reference informs
the same-origin guidance. No experiment resources are included or referenced at
runtime. These immutable sources are the basis, not the dispatch checkout revision.

Offline tests parse the rendered YAML and check the exact resource scope,
retention, secret reference, isolation, hardening, image, probes and single-writer
contract, including unsafe mutation rejection and issuer/CLI failure cases.
They do not prove image availability, Kubernetes admission, storage permissions,
CNI behavior, live passkeys, export/import success or current upstream support.
Those checks, the full flake suites on both required platforms, host evaluations,
formatting and closure comparison belong to the controller before delivery.

## Public HTTPS sign-in verification

At `https://id.saldivar.io`, verify the root and discovery paths have no edge
BasicAuth challenge, and discovery returns the exact configured issuer. Sign out
and sign in with each enrolled passkey; confirm signup remains disabled. Test a
lost-passkey recovery with the second administrator, then verify the replacement
passkey after signing out. Keep one-time codes out of URL paths and access logs.
Before onboarding OIDC clients, recheck allowed and denied users, callbacks and
the recovery path.
