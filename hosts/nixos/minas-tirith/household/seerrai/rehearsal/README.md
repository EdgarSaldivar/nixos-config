# Synthetic SeerrAI rehearsal argv

This tool only prints a JSON argument vector. It never invokes Docker, pulls an
image, contacts a host, creates a container, or modifies a fixture. It reads the
literal `NEW_IMAGE` digest pin from the sibling `../build.py` without importing
or executing that module. There is no image override or execution option.

From the repository root, render for inspection:

```sh
python3 -B hosts/nixos/minas-tirith/household/seerrai/rehearsal/render.py \
  --fixture-dir hosts/nixos/minas-tirith/household/seerrai/rehearsal/fixtures/synthetic
```

Run synthetic tests (including the sibling offline candidate tests):

```sh
python3 -B -m unittest discover -s hosts/nixos/minas-tirith/household/seerrai -p 'test_*.py'
```

The fixture argument is mandatory. Only direct children of this directory's
`fixtures/` directory are accepted, with exactly the checked-in marker and
secret-free `settings.json` bytes. Extra files, databases, changed settings,
symlinks (including ancestors), hardlinked files, special files, path traversal,
and mount separators are rejected. Production paths such as
`/usr/local/etc/docker-overseer` and `/usr/local/etc/seerrai` are rejected before
inspection. Never copy real configuration, databases, login data, or credentials
here. The seed has empty Plex settings, no Sonarr/Radarr servers, and explicitly
disabled Backfill automatic actions. The pinned release uses
`main.mediaServerType = 4` for an unconfigured server. Omitting it can trigger
legacy Overseerr migration logic against an empty database.

The rendered command requests UID/GID 1000, no capabilities, no privilege
escalation, a read-only root, no network, no published ports, no image pulls,
no restart, and automatic removal on exit. The only host mount is the read-only
synthetic seed. A fixed shell command copies its settings into the private
64 MiB `/app/config` tmpfs, then replaces the shell with `node dist/index.js`.
`/tmp` is another 64 MiB tmpfs; both are restricted to UID/GID 1000 and use
`noexec,nosuid,nodev`. Docker's private shared memory is limited to 16 MiB.
CPU, memory (including swap), PID, open-file and core-file limits are explicit;
healthchecks and persistent Docker logging are disabled. No environment, socket,
device, extra mount, command, port or resource overrides are accepted.

## Limitations

These are argv checks, not evidence that the image starts or that Docker enforces
the requested isolation on a particular machine. Any separately authorized trial
would require the exact image already present in a disposable local Docker
environment and an engine supporting these flags and limits. This work does not
fetch, inspect or verify the image or its signature. It assumes the image has
`/bin/sh`, `cp`, Node and `/app/dist/index.js`; a read-only root, non-root UID,
small tmpfs or absent integrations may prevent startup. Do not relax the flags
to make it start. `--rm` removes the container after exit; it is not a wall-clock
timeout, and CPU/memory limits do not bound elapsed runtime.

The renderer validates a filesystem snapshot, not a locked mount. Keep the
fixture and its ancestors under trusted control; do not change them, add mounts,
or reuse a rendered argv after a fixture change. The JSON array is not a shell
command: do not join it into shell text or feed it to `eval`. The seed is mounted
read-only and container config writes are disposable, but this is not a sandbox
for hostile code or a replacement for Docker/kernel security.

No host port is reachable and no Plex, provider, indexer or download connection
is available. This cannot validate migration of real state, authentication,
database integrity, external APIs, routing, application-level Backfill state or
production readiness. It grants no authority for live operations or deployment.
