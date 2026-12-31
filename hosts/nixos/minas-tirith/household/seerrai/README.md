# Staged, stopped Seerr → SeerrAI migration candidates

This directory is **not** in the k3s delivery catalog. Its three generated files
are offline candidates for successive versions of the **existing**
`minas-overseerr.yaml` AddOn. They are not new resources or live manifests. No
activation is authorized by these files. Never enable AI Backfill.

## Pinned contract

- Input: `overseerr-source.yaml` is an exact offline copy of
  `5c4426584abc9fd3435f2c90133094af3b8b506d`'s
  `hosts/nixos/minas-tirith/manifests/overseerr.yaml`, SHA256
  `7a928e22c8d04ae0c9530ddc054afb3128bac63d32ec3c8380d784b249657d18`.
  The checkout's live source initially matches it. `build.py` refuses any
  different input. The local copy keeps regeneration possible after each
  separate master stage changes the live source.
- Trial: `b8511de8b396704cd17f27250ddb5bd469f18a42`'s
  `experiments/minas-option-a/ai/sandbox.json` pins the same image,
  `ghcr.io/corruptmods/seerr-ai:2026.12.27.1@sha256:00ad55d3862352f44c077525e4c6a9c67f1d9860198e5f4beb4f520448c45033`.
  The [tagged release](https://github.com/corruptmods/SeerrAI/releases/tag/ai-v2026.12.27.1)
  names built commit `80338fe7874534dbc1ac6111746f5dc96822ad69` and that digest. The
  [tagged Dockerfile](https://github.com/corruptmods/SeerrAI/blob/ai-v2026.12.27.1/Dockerfile)
  declares UID/GID 1000, `/app/config`, port 5055, and `node dist/index.js`.
- The [tagged settings source](https://github.com/corruptmods/SeerrAI/blob/ai-v2026.12.27.1/server/lib/settings/index.ts)
  stores `settings.json` in the config directory. `BACKFILL_DEFAULTS.enabled`
  and `autoApprove.enabled` are false, while `agent.autoRun` and
  `replaceFailed` default true. `settings.py` writes explicit disabled values
  on the **copy**, preserving Plex, Sonarr, Radarr and maintainerr settings.
  The [tagged install guide](https://github.com/corruptmods/SeerrAI/blob/ai-v2026.12.27.1/docs/seerr-ai/install.md)
  says the database migration is one-way.

Run offline: `python3 -B -m unittest discover -s hosts/nixos/minas-tirith/household/seerrai -p 'test_*.py'`.
For each row, run `python3 -B hosts/nixos/minas-tirith/household/seerrai/build.py
--stage STAGE --check hosts/nixos/minas-tirith/household/seerrai/FILE` (on one
shell line) to confirm deterministic rendering. The default stage is `start`,
so the original `--check` invocation still works.

| STAGE | FILE | Declared Deployment state |
| --- | --- | --- |
| `freeze` | `overseerr-freeze.yaml` | Original Seerr image and config, `replicas: 0` |
| `staging` | `overseerr-staging.yaml` | Pinned SeerrAI image and copied config, `replicas: 0` |
| `start` | `overseerr-candidate.yaml` | Same SeerrAI template, `replicas: 1` |

The freeze's manifest body is the pinned source with only `replicas` changed.
Staging's manifest body differs from the existing start candidate only in
`replicas`. The SeerrAI candidates
change the image and host config path relative to the source. The installed
filename, Deployment and Service names, namespace, selector, Services,
hostPort, route and maintainerr's `overseer` alias must remain as they are.
Plex login data is carried by a whole-tree copy; the manifest does not create
a new login.

## Stopped migration, for separate reviewed master changes

Each numbered manifest stage requires its **own** reviewed PR, local gates,
merge to master, and Pelargir delivery from `origin/master`. Replace the
contents of the existing `hosts/nixos/minas-tirith/manifests/overseerr.yaml`
source at each stage; keep the catalog mapping and installed
`minas-overseerr.yaml` basename. On Pelargir, build the archived
`origin/master` tree and inspect `nix store diff-closures` before switching,
as required by the repository deploy rules. Do not use `nixos-rebuild test`
there: it delivers manifests. A Minas switch alone does not deliver this
manifest. Do not proceed to the next stage if a gate or observation fails.

Before each replacement, compare the manifest on the latest master with the
expected predecessor using `cmp`. Expect `overseerr-source.yaml` before freeze,
`overseerr-freeze.yaml` before staging and `overseerr-staging.yaml` before
start. Stop on any difference. The generator checks its offline snapshot by
default, so rendering alone cannot detect intervening master changes.

1. **Freeze Seerr**. Review and merge `overseerr-freeze.yaml` as the existing
   manifest, then deliver it from master on **Pelargir**. Verify the Deployment
   declares zero replicas, its Pod is gone, and no writer can restart. A
   temporary `kubectl scale` is insufficient because k3s can reapply git state.
2. While stopped, take a protected, timestamped backup of the **entire**
   `/usr/local/etc/docker-overseer` tree, including `settings.json`,
   `db/`, WAL files and encryption material. Keep it outside the new config path.
   Confirm the backup can be listed and restored. These files contain secrets;
   do not commit or print them. Record a digest of the old DB files for later
   comparison.
3. Require `/usr/local/etc/seerrai` to be absent, then copy the entire stopped
   tree to that path with ownership and permissions preserved. Omit only the
   [source log rotation aliases](copycheck/README.md) from this clone. It must be a real
   directory writable by UID/GID 1000, with no symlinks or hardlinked files
   shared with the old tree. Before hardening, run the [stopped copy check](copycheck/README.md)
   and stop on any failure. Then run
   `python3 settings.py harden` and `python3 settings.py check` from this
   directory. Both commands address only `/usr/local/etc/seerrai/settings.json`;
   the first writes an atomic replacement preserving mode and ownership.
   Inspect its disabled Backfill settings without displaying secrets. Confirm
   the copied DB and backup are consistent and the old DB digests are unchanged.
4. **Stage SeerrAI stopped:** review and merge `overseerr-staging.yaml` as the
   existing manifest in a second PR, then deliver from master on **Pelargir**.
   Confirm the new image and hostPath are declared, replicas remain zero, and
   there is still no Pod or SQLite writer. This separate durable stage must
   precede any one-replica SeerrAI manifest.
5. Before activation, verify the digest and cosign signature for the pinned
   image, node architecture, config ownership, copied DB integrity, safe
   settings, and the exact object diff. **Start SeerrAI:** review and merge the
   existing `overseerr-candidate.yaml` as a third PR, then deliver it from
   master on **Pelargir**. Verify the stopped, single-writer cutover. After
   startup, verify Plex login, existing requests, both Services, traefik and
   maintainerr's `http://overseer:5055` consumer; verify Backfill remains
   disabled **in application state** before reconnecting any download
   authority. Never enable AI Backfill.

**Current activation blockers:** no stopped production copy or backup exists in
this offline work; image signature, node pull/startup, database migration and
integrity, live settings, consumer behavior and the required master-only Nix
gates have not been verified. The candidate and unit tests do not discharge
these blockers. If any check is unavailable or fails, do not activate.

## Rollback

If staging fails before start, return to the zero-replica Seerr freeze through
a separate reviewed, master-only Pelargir delivery. If SeerrAI has started,
first deliver the zero-replica SeerrAI staging manifest through master on
Pelargir and verify its Pod is gone and no writer can restart. Then restore
the zero-replica Seerr freeze in another master stage. Verify the original
`/usr/local/etc/docker-overseer` DB digest against the stopped record; restore
that **old** tree from its protected backup if needed. Leave
`/usr/local/etc/seerrai` untouched for diagnosis. Do not point old Seerr at
the migrated copy: upstream does not support that downgrade. Only then
review, merge and deliver the original pinned one-replica Seerr manifest as
a further master stage. Recheck Plex login and the maintainerr consumer.
