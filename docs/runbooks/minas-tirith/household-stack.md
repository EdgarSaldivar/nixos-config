# Household media cutover

Use one intake path per medium. Move film and TV requests to SeerrAI and
ebook and audiobook requests directly to BookOrbit. Keep AI Backfill off,
including scheduled and event-triggered searches. Keep Plex login available
without a mandatory identity proxy. Preserve Audiobookshelf and Prologue
listening progress. Keep Kavita, Komga and Calibre available.

## Before changing a route

1. Compare [the route catalog](../../../hosts/nixos/minas-tirith/traefik-routes/catalog.nix)
   with the actual clients, DNS records and certificates. Include saved links,
   mobile clients, webhooks and applications using cluster DNS. Record the
   active owner, last accepted request and uncompleted work privately.
2. Check ZFS health, free space on the root volume hosting local-path claims,
   and the last successful application backups. Restore the affected database,
   media references and application keys into isolated storage. Stop if data
   is missing or the restore cannot be read. Never initialize a replacement
   with a live writer's database or credentials copied from a trial.
3. Follow the [repository deploy rules](../../../AGENTS.md) for every change.
   Stage namespaces before runtime secrets and workloads. Deploy each changed
   manifest through Pelargir. Keep object identities and AddOn filenames
   stable. Check the rendered Traefik diff for unintended template changes.
4. Freeze intake on the outgoing owner before enabling it on the replacement.
   Disable scheduled submissions and watchlist imports. Reconcile pending,
   approved, rejected and in-flight items with the download clients. Preserve
   active transfers and seeding. Never submit a backlog a second time.

## Switch one owner at a time

| Public addresses | Outgoing intake | Required checks |
| --- | --- | --- |
| requests.saldivar.io and overseer.saldivar.io | Seerr | Keep both hosts and the overseerr and overseer Services. Test an existing non-admin Plex account, permissions, quotas, request history and Maintainerr connectivity. Confirm one notification and one destination per request. |
| requestbooks.saldivar.io | Shelfmark | Reconcile the ebook queue, paths and [hardlinks](books-hardlinks.md). Check a single edition and a second ISBN of the same work. |
| bookrequests.saldivar.io | ReadMeABook | Reconcile audiobook requests separately, including narrator and format. Verify listening progress and existing library paths before moving intake. |

Use individual BookOrbit accounts with request access only. Choose a writable
destination outside Library Dock. Verify one approval per format, denial of
cross-user changes and duplicate handling for both pending and owned titles.
Check the selected ISBN against actual file metadata. Confirm file availability
independently from the approval state. Do not relax content filters to resolve
duplicate requests. Keep acquisition off until its own release is authorized.

Do not repurpose books.saldivar.io or listen.saldivar.io. Keep the old route
handlers intact until the replacement's exact hostname, redirects and login
flow have been validated. Preserve the existing Authentik gates. Use
`https://id.saldivar.io` for Pocket ID and keep `auth.saldivar.io` with
Authentik. Verify trusted TLS and the exact issuer before enrolling passkeys. Establish independent
administrators, recovery and a verified restore before adding relying parties.
Test denied groups, logout and account continuity. Never link on email alone.

## Add optional Pocket ID login to a reader

Keep Plex and SeerrAI on native Plex login. Do not put an interactive gateway
in front of reader APIs. Test one reader at a time with a separate confidential
client, a single exact callback and a dedicated group. Start with no members.
Keep local login enabled. Disable automatic account creation, permission sync
and forced redirects. Verify the issuer and TLS from the reader container.

| Reader | Web callback | Existing account check |
| --- | --- | --- |
| [Audiobookshelf](https://audiobookshelf.org/docs/documentation/server-management/oidc-authentication/) | `https://listen.saldivar.io/auth/openid/callback` | Check the local account and its listening progress. Stop if its username and email do not match the intended identity. Never rename the root account or create another profile to force a match. |
| [Kavita](https://wiki.kavitareader.com/guides/admin-settings/open-id-connect/) | `https://books.saldivar.io/signin-oidc` | Require verified emails. Keep provisioning, role sync and auto-login off. Verify local sign-in and existing library grants. |
| [Komga](https://komga.org/docs/installation/oauth2/) | `https://komga.saldivar.io/login/oauth2/code/pocketid` | Confirm the registration ID is `pocketid`. Keep account creation off and verify the retained local account and OPDS access. |

Before granting group membership, confirm ownership independently through the
existing reader login and the Pocket ID passkey. Verify the subject and the
verified email claim for that client. An email match alone is insufficient.
If these checks fail, leave the client closed. Preserve an authenticated local
session during testing and use another browser session for OIDC.

For Komga, provision the `media/komga-oidc` Secret through the fleet secret
delivery path before deploying the registration. Confirm both `client-id` and
`client-secret` keys are present without printing values. Verify discovery
before restarting the single writer because Spring may fetch it at startup.
Keep the direct reader port and Recreate strategy intact.

Confirm the same local user ID, permissions, library and progress after login.
Test an excluded user, logout, local recovery and the existing mobile or OPDS
client. Verify Prologue progress and ReadMeABook API access separately.
On failure close the affected client's group access, disable native OIDC in
the reader and verify local access again. Revert any manifest changes through
the reviewed master deployment path before retiring the associated Secret.

## Retire isolated resources

Inventory deployments, claims, network policies, port forwards and shared
dependencies in the four manually managed namespaces. Confirm no production
consumer uses any of their Services or addresses. Close only trial tunnels.
Stop request frontends first, then the private proxy and identity provider,
then the BookOrbit database and shared SNI proxy. Check for zero running pods
and unchanged bound volumes. Keep claims, secrets and namespaces until explicit
disposal approval. Never use this procedure on a catalog-managed workload.

## Roll back a transfer

Pause the new owner, capture its final queue and stop its writers. Reconcile
changes since the snapshot, particularly actions already accepted downstream.
Restore the original image, its own untouched state and both route aliases
where applicable. Never run an older binary on the migrated database. Verify
login, history, quota and client connectivity before reopening intake.
Reconcile the declared configuration through the repository rollback procedure.
