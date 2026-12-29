# Public/private torrent and stalled-download policy

This policy complements `docs/runbooks/minas-tirith/media-hardlinks.md`. It applies to future media downloads;
it does not relink existing files or change tracker obligations retroactively.

## Client boundary

- `deluge-books` is the private-tracker client. MyAnonamouse is books/audiobooks only.
  It keeps `stop_seed_at_ratio=false`, unlimited upload, 80 active seeds, and 80 upload
  slots. Neither Cleanuparr nor the media `*arr` applications may remove its torrents.
- `deluge-vpn` is the general media client and may contain private torrents.
  Its sidecar disables global ratio stopping and automatic removal. Public
  indexers supply a ratio of 2 through Prowlarr to the owning application.
  Private indexers supply no such ratio. Verify the individual torrent and
  tracker obligations before any intervention. Never infer a completed
  seeding obligation from the client name or a paused state.

Do not add MAM or another private tracker to Lidarr, Sonarr, Radarr, or Animearr without
first revisiting this boundary. Lidarr's Prowlarr application sync is disabled while Lidarr
has no root folder or managed artists; its stale MAM indexer was removed. When Lidarr is
enabled, create an explicit music-only Prowlarr routing policy before re-enabling sync.

## Pre-download file checks on the general client

Pelargir renders the Deluge installer and policy into the existing
`deluge-vpn-scripts` ConfigMap. Use the rendered manifest for diffs. The
source template contains placeholders. A script change updates the startup
command and recreates the single general client, interrupting its transfers.
Preserve the previous image, state and manifest for rollback. Leave
`deluge-books` alone.

The startup installer verifies the pinned Deluge source before modifying the
container's writable layer. On an image change, test both source files in an
isolated copy and review the add paths before updating digests. A mismatch
prevents startup. Run the offline tests from the repository root:

```sh
python3 -B -m unittest discover -s scripts/tests -p 'test_payload*.py'
```

The daemon checks new additions before labels arrive. This includes manual
and optimizer submissions on this client. A single disallowed filename
rejects the whole torrent, including skipped files and sample directories.
For magnets, the daemon uses a temporary metadata-only handle for up to
25 seconds. Missing metadata, an identity mismatch or a requested magnet
file remap prevents admission. A timeout alone is not evidence of malware.
Do not add a fallback that submits the magnet without checking its files.

Before rollout, use an isolated client to test ordinary and mixed-content
torrents, metadata acquisition, tracker preservation, client timeouts and
restoration across restart. Check that an existing seed retains its state.
Verify that a rejection reaches the caller without starting a payload or
triggering a repeat-grab loop. Review application history separately. This
guard neither blocklists releases nor requests replacements.

On restart the general daemon separately holds incomplete, nonprivate
torrents with 1–512 files ending exclusively in .exe or .scr when the saved
tracker list is nonempty and all known endpoints match the public allowlist.
This check runs before labels load and applies across labels. Resume requests
keep these entries paused. Check the daemon log for Payload restore and
Payload resume reasons before diagnosing a stuck download.

Finished entries, missing metadata, mixed payloads and unknown trackers
remain outside this hold. Keep the periodic sidecar checks for eligible
downloads. Neither check inspects file bytes, archive contents or subsequent
renames. Do not infer safety from an allowed name.

## Stalled downloads

Cleanuparr is initially report-only. It connects only to Sonarr, Radarr, Animearr, Lidarr,
and `deluge-vpn`; do not configure `deluge-books`, Readarr, Shelfmark, or the books namespace.

Before enabling destructive Queue Cleaner actions:

1. Exclude private torrents by privacy/tracker as a second safety boundary even though the
   configured client is public-only.
2. Apply a 12-hour grace/no-progress window to incomplete public torrents. Use multiple
   strikes, then remove from the public download client, blocklist the exact release in the
   owning `*arr`, and request a replacement search.
3. Never classify an idle completed seed as stalled merely because it has no peers.
4. Keep orphan/download cleaner, seed cleanup, and proactive upgrade search disabled for
   the initial rollout. They are separate deletion/search policies, not prerequisites for
   clearing a stuck queue.
5. Review at least seven days of report-only events, including a deliberately paused public
   canary, before authorizing destructive mode.

For a quality upgrade, the `*arr` imports the better release first. The old library name is
unlinked, but any still-seeding old torrent keeps its inode until the public ratio goal is
met and the owning `*arr` removes it. Never deduplicate different releases by title.

## Acceptance and rollback

After a Deluge rollout, read back the nine enforced core settings through Deluge RPC and
require the exact values above. Confirm the surviving general-client torrents use public
tracker hosts. Confirm MAM is absent from Lidarr and the Prowlarr Lidarr application is
disabled.

Before changing application state, run built-in backups for Prowlarr and all four media
`*arr` applications. To roll back, restore those application backups and revert the Deluge
manifest; do not roll back the media ZFS dataset.
