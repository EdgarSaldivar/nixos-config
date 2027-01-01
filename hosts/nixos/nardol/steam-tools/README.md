# Nardol Steam tools image

This is a thin, game-agnostic maintenance layer on the exact Games-on-Whales
Steam image selected by `modules/nixos/games/wolf/image-config-policy.nix`. It adds tools that would otherwise vanish
when Wolf deletes a child container. It does not contain games, mods, Steam or
Nexus credentials, Wine/Proton builds, or NVIDIA drivers.

Wolf selects the published image only through the immutable digest recorded in
`modules/nixos/games/wolf/image-config-policy.nix`; the full-commit tag is retained solely as its reviewable build
identity. Never deploy a mutable custom tag.

## Included capabilities

- Protontricks 1.14.1 and Winetricks 20260125, with immutable downloads checked
  before installation.
- YAD for Protontricks dialogs. The upstream `/usr/bin/zenity -> /usr/bin/true`
  Steam-startup workaround remains unchanged.
- Ludusavi 0.31.0 for targeted save backups.
- Current 7-Zip 26.02 plus installer, archive, and diagnostic utilities; the
  inherited Kitty terminal and Nano editor remain available for maintenance.
- `nardol-modctl`, whose app IDs are runtime arguments rather than image policy.
- Gale 1.23.1, a native Linux Thunderstore mod manager. The build checks the
  [official AppImage](https://github.com/Kesomannen/gale/releases/tag/1.23.1)
  against SHA256 `4d05ed2fad4408b315c3d70fc2f7341798189012183aa7915bf86fc826bd3274`
  before extracting it. It runs without FUSE or Proton, and no Gale installer or
  updater modifies the runtime image. Its older bundled systemd and udev
  libraries are removed so it uses the pinned base image's versions.

Run `nardol-modctl help` inside the Wolf Steam session. Steam's "Add a Non-Steam
Game" dialog can also discover the included **Nardol Mod Tools** desktop entry.
The same dialog discovers **Gale Mod Manager**. Add that entry once per Steam
profile, then use Gale's GUI to choose a game, profile, and mods. The image does
not edit Steam's shortcuts database. Do not change an installed game's mods
while that game is running.
Use `nardol-modctl gui APPID` for a game-specific Winetricks GUI; requiring the
app ID lets the wrapper refuse prefix access while that game is running.

## Persistence

In the two-profile target, Wolf mounts each profile's full app home at
`/home/retro`, that player's Steam library at
`/home/retro/.steam/steam/steamapps`, and that player's mod tree at
`/home/retro/Mods`. Tool configuration, Proton prefixes, Workshop content,
downloads, manifests, and backups therefore survive child-container deletion.
The `gale` wrapper sets `XDG_DATA_HOME` only for Gale, placing its database,
profiles, and mod downloads under
`/home/retro/.steam/steam/steamapps/.nardol-mod-staging/com.kesomannen.gale`.
That folder shares a filesystem with the player's Steam games so Gale's
hardlink-based deployment works. Gale's preferences use the same player's
persistent home. Each profile gets its own Gale state through Wolf's separate
home and Steam library mounts.

The coordinated Nardol two-profile target has this profile-to-host-path map;
it does not change this toolbox image, its digest pins, or its staging
contract:

| Player | Profile ID | Display name | Steam library | Non-Steam games | Mods | Steam app home |
| --- | --- | --- | --- | --- | --- | --- |
| Edgar | `user` | `Edgar` | `/srv/games/steamapps` | `/srv/games/nonsteam` | `/srv/mods` | `/srv/wolf/data/profile-data/user/WolfSteam` |
| Guest | `guest` | `Guest` | `/srv/games/guest-steamapps` | `/srv/games/guest-nonsteam` | `/srv/mods-guest` | `/srv/wolf/data/profile-data/guest/WolfSteam` |

The existing `user` ID deliberately displays as `Edgar`. Do not rename that
ID: doing so would orphan the 4.9G live Steam home. The two profiles share no
writable mount; the only shared mount is the reviewed read-only NVIDIA
allocator bind. Isolation is enforced by mounts, not by naming convention.
Edgar's existing paths remain untouched, with no data migration.

Gale uses `steamapps/.nardol-mod-staging` inside each player's own library.
Keeping its data and game target within that same per-player bind mount avoids
cross-mount hardlink failures. In Gale's settings, leave the data folder at its
default path set by the wrapper.
`/home/retro/Mods/downloads` remains the generic archive and installer inbox.

The extracted AppImage has no `APPIMAGE` updater target and is owned by the
immutable container image. Gale may still display an upstream update notice;
its in-app installer cannot replace this pinned copy. Update Gale by changing
the version, asset hash, and extraction offset in `Containerfile`, then build,
test, review, and publish a new image digest through the normal release process.

## Local build and test

From the repository root:

```console
docker buildx build \
  --platform linux/amd64 \
  --load \
  --file hosts/nixos/nardol/steam-tools/Containerfile \
  --tag nardol-steam-tools:test \
  hosts/nixos/nardol/steam-tools

docker run --rm --platform linux/amd64 \
  --user 1000:1000 \
  --network none \
  --read-only \
  --tmpfs /tmp:rw,nosuid,nodev,exec,mode=1777,size=16m \
  --entrypoint /usr/local/libexec/nardol-steam-tools-smoke-test \
  nardol-steam-tools:test
```

The build itself runs the same smoke test. CI repeats it as Wolf's UID/GID 1000
with no network and a read-only root filesystem. It checks tool versions,
preserves the Zenity shim, resolves a fixture Steam manifest, checks wrapper
argument construction, validates Gale's desktop entry, checks its bundled
native libraries and per-player data wrapper, verifies the full Debian
package-version manifest, and
verifies that prefix mutation is rejected while a process carries the matching
`SteamAppId`.

## Inherited base risk

The reviewed upstream GoW digest currently reports Ubuntu 25.04, which reached
[end of life on January 15, 2026](https://wiki.ubuntu.com/Releases). This thin
layer cannot repair unsupported base userspace without replacing and
revalidating the GoW Steam stack. The release workflow scans both images with
the same Grype database and refuses any medium-or-higher match introduced by
the toolbox, but inherited findings remain inherited risk. Move to a maintained
GoW base as soon as one is available and repeat the full Moonlight/GPU test.

## Published deployment

The Gale release is built from commit
`7748332dbd21b6dcb3ec1aa553f2b3a9cca8e17e` and is deployed only as:

```text
ghcr.io/edgarsaldivar/nardol-steam-tools@sha256:f503d58ab280159ae086cd966bfbb415053657f5808f1b0b51106949e53d69dc
```

The `Nardol Steam tools image` workflow is manual-only. Its read-only job builds,
tests, scans, and records the image ID, rootfs layers, size, and SBOM without
registry credentials. A separate publish job rehydrates the same commit from a
run-scoped cache and refuses any identity drift before authenticating to GHCR.
It then refuses to replace an existing full-commit tag, checks that the registry
manifest points at the tested config digest, attaches signed SBOM/provenance
attestations, and reports the immutable digest. All packages added to the pinned
base, including transitive dependencies, are version-pinned and the complete
installed Debian package manifest has a checked hash. Running that workflow is
a package release and requires explicit production authority.

For a future update:

1. Run the manual release workflow from a reviewed commit.
2. Copy its reported `ghcr.io/edgarsaldivar/nardol-steam-tools@sha256:...`
   reference; do not deploy the `git-...` tag.
3. Update the full-commit tag, digest, and explicit prior-digest migration in
   `modules/nixos/games/wolf/image-config-policy.nix`, then update the Steam template key in
   `modules/nixos/games/wolf-config.template.toml`.
4. Run `nix flake check`, deploy, and repeat the Moonlight, game,
   Protontricks-GUI, prefix-persistence, and child-recreation smoke tests.

Updating any upstream tool means bumping its version and checksum, rebuilding,
reviewing the SBOM, publishing a new commit tag, and recording a new final
digest. No credentials belong in build arguments, layers, or this directory.

### Native Valheim through Gale

Nardol mounts `/etc/nardol/valheim-launch` into Steam sessions. Set Valheim's
Steam launch options to `/etc/nardol/valheim-launch %command%`, and use Gale's
normal Steam launch mode. The wrapper inserts the Linux BepInEx startup script
inside Steam's runtime only when Gale supplies the modded launch arguments. It
preserves the selected profile's absolute preloader path; vanilla launches pass
through unchanged. Install BepInExPack in the Gale profile before launching.

If Steam discovery reports a missing `libraryfolders.vdf`, set Gale's Valheim
**Settings → Locations → Override location** to
`/home/retro/.steam/steam/steamapps/common/Valheim`. The image's SteamCMD directory
at `~/.local/share/Steam` can otherwise mask the actual Steam installation.

Gale has an explicit Sway floating rule so opening or restoring its window does
not split Steam's tiled layout. Native games retain their fullscreen rule.
