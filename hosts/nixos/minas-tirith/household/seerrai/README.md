# Stopped Seerr → SeerrAI migration candidate

This directory is **not** in the k3s delivery catalog. `overseerr-candidate.yaml`
is an offline candidate for the existing `minas-overseerr.yaml` AddOn, not a new
resource. No activation is authorized by these files. Never enable AI Backfill.

## Pinned contract

- Input: `5c4426584abc9fd3435f2c90133094af3b8b506d`'s
  `hosts/nixos/minas-tirith/manifests/overseerr.yaml`, SHA256
  `7a928e22c8d04ae0c9530ddc054afb3128bac63d32ec3c8380d784b249657d18`.
  The checkout's source matches it. `build.py` refuses any different input.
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
Use `python3 hosts/nixos/minas-tirith/household/seerrai/build.py --check hosts/nixos/minas-tirith/household/seerrai/overseerr-candidate.yaml`
to confirm deterministic rendering. The candidate changes only the image and
host config path in the three existing objects. The installed filename, names,
namespace, selector, Services, hostPort, route and maintainerr's `overseer`
alias must remain as they are. Plex login data is carried by a whole-tree copy;
the manifest does not create a new login.

## Stopped migration, for a separately approved change

1. Review and merge the intended manifest change first. Before a Minas switch,
   use the repository's master-only deployment gates and check its closure diff.
   Check that Seerr is stopped and that no Pod can write its SQLite tree. A
   temporary scale is insufficient: k3s can restore declared replicas.
2. Take a protected, timestamped backup of the **entire**
   `/usr/local/etc/docker-overseer` tree while stopped, including `settings.json`,
   `db/`, WAL files and encryption material. Keep it outside the new config path.
   Confirm the backup can be listed and restored. These files contain secrets;
   do not commit or print them. Record a digest of the old DB files for later
   comparison.
3. Require `/usr/local/etc/seerrai` to be absent, then copy the entire stopped
   tree to that path with ownership and permissions preserved. It must be a real
   directory writable by UID/GID 1000, with no symlinks or hardlinked files
   shared with the old tree. Run
   `python3 settings.py harden` and `python3 settings.py check` from this
   directory. Both commands address only `/usr/local/etc/seerrai/settings.json`;
   the first writes an atomic replacement preserving mode and ownership.
   Inspect its disabled Backfill settings without displaying secrets. Confirm
   the copied DB and backup are consistent and the old DB digests are unchanged.
4. Before activation, verify the digest and cosign signature for the pinned
   image, node architecture, config ownership, copied DB integrity, safe
   settings, and the candidate's exact object diff. Arrange a stopped, single
   writer cutover. After startup, verify Plex login, existing requests, both
   Services, traefik and maintainerr's `http://overseer:5055` consumer; verify
   Backfill remains disabled **in application state** before reconnecting any
   download authority. Never enable AI Backfill.

**Current activation blockers:** no stopped production copy or backup exists in
this offline work; image signature, node pull/startup, database migration and
integrity, live settings, consumer behavior and the required master-only Nix
gates have not been verified. The candidate and unit tests do not discharge
these blockers. If any check is unavailable or fails, do not activate.

## Rollback

Stop SeerrAI and ensure no writer can restart. Restore the prior master
manifest/image and original `/usr/local/etc/docker-overseer` tree from the
stopped backup; leave `/usr/local/etc/seerrai` untouched for diagnosis. Do not
point old Seerr at the migrated copy: upstream does not support that downgrade.
Recheck the original DB digest, Plex login and maintainerr consumer after
restoring through the normal reviewed master-only deployment sequence.
