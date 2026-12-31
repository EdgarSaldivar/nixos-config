# Offline BookOrbit handoff candidate

This directory is not connected to the household catalog or k3s delivery.
`render.py` emits a **suspended** one-shot Job, an immutable script ConfigMap,
and a deny-all NetworkPolicy for review. It creates no PVC, namespace, service,
credentials, download-client integration, or recurring automation. Rendering and
tests use only local files and Python's standard library. Expected host closure
delta: none, because no imported configuration or delivery file changes.

The intended input is one operator-selected completed file at the root of the
dedicated qBittorrent directory `/downloads/bookorbit-complete`, corresponding to
host `/storage/Media/Torrents/bookorbit-complete`. The Job mounts only that host
subtree at `/source`, read-only, via the dedicated claim in [source-candidate.json](source-candidate.json). This candidate does not configure qBittorrent or establish
that the directory exists or that this mapping is deployed. Do not substitute a
general downloads directory. The existing `bookorbit-dock` PVC is the only
writable mounted volume; neither app state nor the managed library is mounted.

## Select and render locally

Confirm independently that qBittorrent reports the selected file complete and
is no longer downloading or moving it. Obtain its expected byte count and SHA-256
from that completed file through an authorized local path. Presence in a
directory, a plausible extension, and a checksum alone do not prove torrent
completion. `--completed` is an operator acknowledgement, not an API check.
No credentials or qBittorrent network access are used.

Run from this directory, supplying real values in the shell variables below:

```sh
python3 render.py --name bookorbit-handoff-review-001 \
  --image "$REVIEWED_PRELOADED_PYTHON_IMAGE_WITH_DIGEST" \
  --file="$COMPLETED_BASENAME" --size "$EXPECTED_BYTES" \
  --sha256 "$EXPECTED_SHA256" --completed > candidate.json
```

This only writes a local review artifact. Use a reviewed Linux image with Python
3.9+ and its standard library, pinned as `repository@sha256:<64 lowercase hex>`.
No image is chosen, fetched, or certified by the renderer. `imagePullPolicy:
Never` requires that exact image to have been preloaded on the scheduled node.
The command bypasses image entrypoints and invokes `python3 -I -B` directly.
No apply, unsuspend, or delivery step is part of this offline candidate. A future
execution needs separate review and authorization under the repository rules.

Only a single non-hidden basename is accepted. Nested torrent layouts, bulk
selection, globs, archives and recursive copying are intentionally unsupported.
Absolute paths, separators, dot paths, control characters and common unfinished
suffixes are rejected. Zero-byte input is rejected. Names are passed as argument
array values; there is no shell expansion. No source rename, deletion, chmod,
chown or hard-link operation is performed, so the original remains for seeding.
Reads may affect access-time accounting; content, inode and modification time
are preserved by the copy operation.

## Publication and failure behavior

The helper opens the selected source relative to its directory descriptor with
`O_NOFOLLOW`, verifies a regular file with exactly one hard link, and rejects
symlinks, hard links, FIFOs and directories. It compares size and SHA-256 against
the explicit selection and checks inode, size, link count, mtime and ctime again
before publication, including the name's current identity. This detects ordinary
source modification or replacement. It cannot freeze an external writer or prove
the torrent's state; completion and a quiescent source remain prerequisites.

Copying uses Linux `O_TMPFILE` on the dock filesystem: the incomplete inode has
**no directory entry**, including no hidden staging name that a dock scanner
could discover. The copy is flushed, read back and checked, set to mode `0640`,
and published with one no-clobber `linkat` operation via `/proc/self/fd`. The
source and dock inodes are independent. Existing destination files, directories,
symlinks (including dangling ones), and a concurrent winner at the same basename
cause failure; nothing is overwritten. There is no fallback to named staging,
copy-to-final, or replacing rename. The complete destination is visible only
after verification. Copy errors, disk-full errors or process death before linking
release the anonymous inode when descriptors close. Abrupt node loss still
depends on filesystem recovery and durability semantics.

Linux, procfs, Python `dir_fd` support, filesystem `O_TMPFILE`, hard links, and file
and directory fsync are required. Unsupported storage fails closed. A failure
after linking (for example directory fsync or process termination) can leave a
complete file even when the Job reports failure; inspect the dock before any
retry. A successful copy does **not** mean BookOrbit imported the book. No import
API is called or automatic import behavior assumed. Inspect BookOrbit's dock and
use its supported import workflow separately; errors there are not copy errors.

## Scheduling, ownership and isolation limits

- Review the static local PV and PVC separately before the Job. The claim
  keeps the Pod compatible with baseline admission. Verify the directory exists
  on the intended pool, the prebound claim resolves to that exact PV, and the
  mount is read-only inside the container. The 20 GiB capacity is a binding
  value, not a quota. ReadOnlyMany alone does not enforce write protection.
  Retain the source when retiring the claim.
- The Job selects `minas-tirith` because the source is host-local. The existing
  dock is configured as a `ReadWriteOnce`, `local-path-retain` PVC. Its bound PV
  affinity must permit that same node. RWO can allow multiple Pods on one node;
  it does not promise single-Pod exclusion. RWOP, incompatible PV affinity,
  attachment restrictions, insufficient capacity or admission denial may prevent
  scheduling. Do not work around these by widening host mounts or creating a
  second dock claim. Free space and backend semantics require separate validation.
- The Job runs UID/GID 1000, matching the configured BookOrbit account, without
  privilege escalation or capabilities and with a read-only root filesystem and
  RuntimeDefault seccomp. Existing source permissions must allow that account
  to traverse and read, and the existing dock must permit writes. Files are
  owned by the worker's UID with mode `0640`; a parent setgid bit may determine
  their group. There is no root init container, recursive ownership change,
  fsGroup mutation, or permission repair. Resolve mismatches separately before
  execution; do not relax the Job to root.
- The source host directory and its host ancestors must already be trusted real
  directories with no unexpected bind mounts. A local volume does not
  certify host-path provenance. The helper rejects symlink mount roots and file
  entries, but cannot audit the host mount namespace from inside the container.
- The Job has no token, secrets, service links, ports or application networking.
  Its distinct `app=bookorbit-handoff` label avoids the configured app's allow
  policies. Deny-all requires an enforcing CNI, and Kubernetes policies are
  additive: a separate matching allow policy can grant traffic. Establish policy
  before any future unsuspend; a Kubernetes List is not an atomic transaction.
  This is application network isolation, not a claim that Kubernetes itself
  operates without a control-plane network.
- The dock is shared writable storage with BookOrbit under the same UID, not a
  security boundary against a malicious consumer. Use trusted consumers and
  coordinate imports. No automatic retries are configured (`backoffLimit: 0`,
  `restartPolicy: Never`); the deadline is 30 minutes. Kubernetes may still
  duplicate execution in exceptional conditions. Atomic name creation prevents
  concurrent overwrites while the name exists, but after a consumer moves/removes
  it a repeated Job can publish again. There is no exactly-once import ledger.
  Review any retry manually. Job/ConfigMap/policy cleanup is also separate.

## Synthetic checks

From the repository root:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 hosts/nixos/minas-tirith/household/bookorbit/transfer/test_transfer.py
```

All fixtures are synthetic temporary files; tests never access the configured
host source, a cluster, registry, or BookOrbit. Tests cover successful copying and
source preservation, selection rejection, file types and links, overwrite races,
source changes, short writes, interruptions, disk-full and fsync failures, and
the rendered mount/security/scheduling contract. On Linux the transfer tests use
the actual unnamed-inode publication path. On other systems they explicitly use
a test-only staging adapter outside the fixture dock and skip the Linux inode
test. That portable run proves copy and refusal behavior, **not** Linux
O_TMPFILE/linkat support. Before execution, run these tests as non-root on Linux
with a temporary directory on a representative filesystem and validate the
reviewed image, admission, CNI, PVC permissions and binding separately. No live
validation is implied by passing synthetic tests.

If a sandbox allows fixture creation but forbids directory removal, set
`BOOKORBIT_TEST_KEEP_FIXTURES=1` and `TMPDIR` to an allowed scratch directory for
the test command. This explicitly retains the synthetic `bookorbit-test-*`
directories for later cleanup by the controller; cleanup is enabled by default.
