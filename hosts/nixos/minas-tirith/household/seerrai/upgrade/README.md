# Offline synthetic upgrade smoke test

`run.py` tests the exact `OLD_IMAGE` and `NEW_IMAGE` digest references imported
from sibling `build.py`. It creates only synthetic data in a private temporary
directory. It does not read production configuration, mount host service paths,
publish a port, pull an image, or give a container network access. Both
containers run as UID:GID 1000:1000 with all capabilities dropped. Logs use disposable tmpfs so rotation links stay outside the database copy. The only HTTP
probe is `127.0.0.1:5055/api/v1/status` from inside each container.

On a machine with a **local Unix Docker socket** and both pinned images already
cached, run:

```sh
python3 -B hosts/nixos/minas-tirith/household/seerrai/upgrade/run.py
```

Use `--docker-socket /path/to/local/docker.sock` if needed. The script requires
that path to be a Unix socket and explicitly passes it to Docker. It rejects
missing images rather than pulling them. `--ready-seconds` bounds each startup
wait (default 120, maximum 600). Docker commands also have timeouts. No host
ports or external network are available to either application. Run this only
where a local Docker daemon and disposable bind mounts are appropriate.
On native Linux, run as UID 1000 so the stopped SQLite files created by the
container remain writable to the harness for synthetic seeding.

The script starts old Seerr with synthetic `main.mediaServerType=4` and explicit
disabled Backfill settings, waits for internal status, then stops it. It inserts
a synthetic user, movie and TV media, and owned movie and TV requests into the
stopped SQLite database. It clones that stopped tree, starts SeerrAI only on the
clone, and checks status, disabled Backfill settings, request IDs and owners,
the TV season association, SQLite integrity, and the original tree's byte digest. Both containers and the
temporary tree are removed on exit. A schema mismatch is a blocker requiring
review of the pinned images; do not substitute a real database or settings file.

Offline unit tests (no Docker invocation):

```sh
python3 -B -m unittest discover -s hosts/nixos/minas-tirith/household/seerrai/upgrade -p 'test_*.py'
```

This is a synthetic migration smoke test. It does not validate real Plex login,
real integrations, image signatures, or a production cutover.
