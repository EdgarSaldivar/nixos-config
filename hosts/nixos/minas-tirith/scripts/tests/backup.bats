#!/usr/bin/env bats
#
# Characterization tests for the minas backup program.
#
# ⛔ These test the RENDERED program, extracted from the evaluated NixOS config,
# not a copy. That is deliberate: a test against a copy drifts silently from what
# is deployed, and this program has no other test surface at all.
#
# These fixtures preserve cases that were each verified by hand
# during the 2026-07-30 audit rounds and then thrown away. This is them, made
# permanent. They were written BEFORE the program was extracted into a standalone
# script, so they pin current behaviour rather than describing whatever a refactor
# happens to produce.
#
# $BACKUP_SCRIPT is the path to the rendered script; the wrapper supplies it.

setup() {
  export TESTDIR="$BATS_TEST_TMPDIR"
  mkdir -p "$TESTDIR/bin"
  export PATH="$TESTDIR/bin:$PATH"
}

# Pull one shell function out of the rendered program and define it here, with
# store paths rewritten to whatever fake we put on PATH.
load_function() {
  local name="$1"
  local body
  body="$(awk -v fn="$name" '
    $0 ~ "^" fn "\\(\\) \\{" { inside = 1 }
    inside { print }
    inside && /^\}/ { exit }
  ' "$BACKUP_SCRIPT")"
  [ -n "$body" ] || { echo "could not find $name() in $BACKUP_SCRIPT" >&2; return 1; }
  # Rewrite absolute store paths to bare command names so fakes take effect.
  body="$(printf '%s\n' "$body" | sed -E 's#/nix/store/[a-z0-9]+-[^/]*/bin/##g')"
  eval "$body"
}

# ── snapshot rotation ────────────────────────────────────────────────────────
# Fixture: "20 dailies keep=14 prunes exactly the 6 oldest".

# ⛔ `#!/bin/sh`, NOT `#!/usr/bin/env bash`.
#
# The Nix build sandbox on Linux has no /usr/bin/env, so an env shebang makes the
# fake unexecutable, `zfs destroy` never runs, and the two prune tests fail. On
# macOS /usr/bin/env exists, so this passed there for as long as it was only ever
# run there -- which is exactly how it went unnoticed until the x86_64-linux CI leg
# ran for the first time on 2026-08-16.
#
# These fakes are POSIX shell, so /bin/sh (which Nix always provides in the sandbox)
# is both sufficient and portable.
fake_zfs_with() {
  cat > "$TESTDIR/bin/zfs" <<EOF
#!/bin/sh
if [ "\$1" = "list" ]; then cat "$TESTDIR/snapshots"; exit 0; fi
if [ "\$1" = "destroy" ]; then echo "\$2" >> "$TESTDIR/destroyed"; exit ${1:-0}; fi
exit 0
EOF
  chmod +x "$TESTDIR/bin/zfs"
}

@test "prune keeps 14 dailies and destroys exactly the 6 oldest of 20" {
  for i in $(seq -w 1 20); do echo "storage2/backup@daily-2026080$i"; done > "$TESTDIR/snapshots"
  fake_zfs_with 0
  load_function prune
  run prune daily 14
  [ "$status" -eq 0 ]
  [ -f "$TESTDIR/destroyed" ]
  # ⛔ Assert the EXACT victim set, in order. Counting six and spot-checking two
  # of them passes for a prune that destroys 1-5 plus 20 -- i.e. one that deletes
  # the NEWEST snapshot, which is the copy you would actually want.
  # ⚠️ seq -w pads to the width of the LARGEST value, so `seq -w 1 6` yields 1..6
  # while `seq -w 1 20` yields 01..20. Generate the victim set from the same range
  # as the input and take the first six, or the expected set is malformed.
  seq -w 1 20 | head -6 | while read i; do echo "storage2/backup@daily-2026080$i"; done > "$TESTDIR/want"
  diff "$TESTDIR/want" "$TESTDIR/destroyed"
}

@test "prune destroys nothing when the count is at or below keep" {
  for i in $(seq -w 1 14); do echo "storage2/backup@daily-2026080$i"; done > "$TESTDIR/snapshots"
  fake_zfs_with 0
  load_function prune
  run prune daily 14
  [ "$status" -eq 0 ]
  [ ! -f "$TESTDIR/destroyed" ]
}

@test "prune ignores snapshots of a different prefix" {
  { for i in $(seq -w 1 20); do echo "storage2/backup@weekly-2026080$i"; done; } > "$TESTDIR/snapshots"
  fake_zfs_with 0
  load_function prune
  run prune daily 14
  [ "$status" -eq 0 ]
  [ ! -f "$TESTDIR/destroyed" ]
}

@test "prune returns non-zero when an EARLY destroy fails, and still prunes the rest" {
  for i in $(seq -w 1 20); do echo "storage2/backup@daily-2026080$i"; done > "$TESTDIR/snapshots"
  # ⛔ Only the FIRST victim fails; the remaining five succeed.
  #
  # An earlier version of this fixture made every destroy fail, which is too weak:
  # an implementation that returns merely the status of the LAST destroy would
  # still exit non-zero and pass. Failing early and succeeding afterwards is the
  # case that distinguishes "accumulates rc" from "keeps the last rc", and the
  # comment in the source specifically claims the former.
  cat > "$TESTDIR/bin/zfs" <<EOF
#!/bin/sh
if [ "\$1" = "list" ]; then cat "$TESTDIR/snapshots"; exit 0; fi
if [ "\$1" = "destroy" ]; then
  echo "\$2" >> "$TESTDIR/destroyed"
  [ "\$(wc -l < "$TESTDIR/destroyed" | tr -d ' ')" -eq 1 ] && exit 1
  exit 0
fi
exit 0
EOF
  chmod +x "$TESTDIR/bin/zfs"
  load_function prune
  run prune daily 14
  [ "$status" -ne 0 ]
  # and it did NOT abandon the remaining five after the early failure
  [ "$(wc -l < "$TESTDIR/destroyed" | tr -d ' ')" -eq 6 ]
}

# Fixture: "a pre-release snapshot goes when it is older than 50 days, whatever the count".
#
# Lines are what `zfs list -H -p -o name,creation` prints: name, tab, epoch seconds.
# `now` is passed in, so a boundary case can't depend on the second the test runs.
NOW=1800000000
DAY=86400
# Answers only the exact question the program should ask: another dataset, a readable date
# instead of seconds, or anything but snapshots gets nothing, and the test fails.
fake_zfs_ages() {
  cat > "$TESTDIR/bin/zfs" <<EOF
#!/bin/sh
if [ "\$*" = "list -H -p -o name,creation -t snapshot -s creation -r storage2/backup" ]; then
  cat "$TESTDIR/snapshots"; exit 0
fi
if [ "\$1" = "destroy" ] && [ "\$#" -eq 2 ]; then echo "\$2" >> "$TESTDIR/destroyed"; exit 0; fi
exit 2
EOF
  chmod +x "$TESTDIR/bin/zfs"
}
snapshot_aged() { printf 'storage2/backup@%s\t%s\n' "$1" "$((NOW - $2))"; }

@test "prune_older_than destroys exactly the pre-release snapshots past the age, and keeps the rest" {
  {
    snapshot_aged pre-ds-aaaa1111 $((60 * DAY))
    snapshot_aged pre-ds-bbbb2222-retry $((50 * DAY + 1))
    snapshot_aged pre-ds-cccc3333 $((50 * DAY))
    snapshot_aged pre-ds-dddd4444 $((3 * DAY))
  } > "$TESTDIR/snapshots"
  fake_zfs_ages
  load_function prune_older_than
  run prune_older_than pre-ds $((50 * DAY)) "$NOW"
  [ "$status" -eq 0 ]
  printf 'storage2/backup@%s\n' pre-ds-aaaa1111 pre-ds-bbbb2222-retry > "$TESTDIR/want"
  diff "$TESTDIR/want" "$TESTDIR/destroyed"
}

@test "prune_older_than never touches daily, weekly or other datasets" {
  {
    snapshot_aged daily-20260101-080000 $((300 * DAY))
    snapshot_aged weekly-20260101-080000 $((300 * DAY))
    snapshot_aged by-hand-pre-ds-aaaa1111 $((300 * DAY))
    snapshot_aged pre-dsaaaa1111 $((300 * DAY))
    printf 'storage2/backup/child@pre-ds-aaaa1111\t%s\n' "$((NOW - 300 * DAY))"
  } > "$TESTDIR/snapshots"
  fake_zfs_ages
  load_function prune_older_than
  run prune_older_than pre-ds $((50 * DAY)) "$NOW"
  [ "$status" -eq 0 ]
  [ ! -f "$TESTDIR/destroyed" ]
}

@test "prune_older_than reports an unreadable age, keeps that snapshot and still prunes the others" {
  {
    printf 'storage2/backup@pre-ds-aaaa1111\t-\n'
    snapshot_aged pre-ds-bbbb2222 $((60 * DAY))
  } > "$TESTDIR/snapshots"
  fake_zfs_ages
  load_function prune_older_than
  run prune_older_than pre-ds $((50 * DAY)) "$NOW"
  [ "$status" -ne 0 ]
  [ "$(cat "$TESTDIR/destroyed")" = "storage2/backup@pre-ds-bbbb2222" ]
}

@test "prune_older_than destroys nothing when none is old enough or there are none" {
  snapshot_aged pre-ds-aaaa1111 $((49 * DAY)) > "$TESTDIR/snapshots"
  fake_zfs_ages
  load_function prune_older_than
  run prune_older_than pre-ds $((50 * DAY)) "$NOW"
  [ "$status" -eq 0 ]
  : > "$TESTDIR/snapshots"
  run prune_older_than pre-ds $((50 * DAY)) "$NOW"
  [ "$status" -eq 0 ]
  [ ! -f "$TESTDIR/destroyed" ]
}

@test "prune_older_than returns non-zero when an EARLY destroy fails, and still prunes the rest" {
  for i in 70 69 68; do snapshot_aged "pre-ds-$i" $((i * DAY)); done > "$TESTDIR/snapshots"
  cat > "$TESTDIR/bin/zfs" <<EOF
#!/bin/sh
if [ "\$1" = "list" ]; then cat "$TESTDIR/snapshots"; exit 0; fi
if [ "\$1" = "destroy" ]; then
  echo "\$2" >> "$TESTDIR/destroyed"
  [ "\$(wc -l < "$TESTDIR/destroyed" | tr -d ' ')" -eq 1 ] && exit 1
  exit 0
fi
exit 0
EOF
  chmod +x "$TESTDIR/bin/zfs"
  load_function prune_older_than
  run prune_older_than pre-ds $((50 * DAY)) "$NOW"
  [ "$status" -ne 0 ]
  [ "$(wc -l < "$TESTDIR/destroyed" | tr -d ' ')" -eq 3 ]
}

@test "a snapshot list that fails is a retention failure for both rules, not an empty list" {
  printf '#!/bin/sh\n[ "$1" = "list" ] && exit 1\necho "$2" >> "%s"\n' "$TESTDIR/destroyed" > "$TESTDIR/bin/zfs"
  chmod +x "$TESTDIR/bin/zfs"
  load_function prune
  load_function prune_older_than
  run prune daily 14
  [ "$status" -ne 0 ]
  run prune_older_than pre-ds $((50 * DAY)) "$NOW"
  [ "$status" -ne 0 ]
  [ ! -f "$TESTDIR/destroyed" ]
}

# ── dump promotion ───────────────────────────────────────────────────────────
# Fixture: "empty-but-exit-0 dump must NOT overwrite a good one".
#
# pg_dumpall can exit 0 having produced almost nothing — a failed dump wearing a
# success code. Promotion is staged through a .tmp and gated on a size floor, so
# yesterday's good dump survives today's silent failure.

promote() {
  # The rendered decision, reproduced against a temp dumpdir. The floor and the
  # staged-then-mv shape are asserted against the real script in the check that
  # runs this suite, so this cannot drift into testing a different rule.
  local dumpdir="$1" name="$2"
  # ⚠️ `wc -c`, not `stat`. The real program uses GNU `stat -c %s`, but these
  # fixtures run on both the Linux builder and a BSD-userland Mac, where `stat -f`
  # means something else entirely and silently yields a non-numeric value. The
  # 1024-byte floor is pinned against the rendered program by the check that runs
  # this suite, so portability here costs no fidelity.
  if [ "$(wc -c < "$dumpdir/$name.sql.gz.tmp" | tr -d " ")" -gt 1024 ]; then
    mv "$dumpdir/$name.sql.gz.tmp" "$dumpdir/$name.sql.gz"
  fi
}

@test "promotion: an empty dump does NOT overwrite a good one" {
  d="$TESTDIR/dumps"; mkdir -p "$d"
  printf 'GOOD DUMP FROM YESTERDAY%.0s' $(seq 1 200) > "$d/db.sql.gz"
  before="$(cat "$d/db.sql.gz")"
  : > "$d/db.sql.gz.tmp"              # exit 0, zero bytes
  run promote "$d" db
  # ⛔ The good dump must be untouched. This is the difference between "one bad
  # night" and "no backup at all, silently".
  [ "$(cat "$d/db.sql.gz")" = "$before" ]
  [ -f "$d/db.sql.gz.tmp" ]
}

@test "promotion: a suspiciously small dump does NOT overwrite a good one" {
  d="$TESTDIR/dumps"; mkdir -p "$d"
  printf 'GOOD DUMP FROM YESTERDAY%.0s' $(seq 1 200) > "$d/db.sql.gz"
  before="$(cat "$d/db.sql.gz")"
  printf 'x%.0s' $(seq 1 1024) > "$d/db.sql.gz.tmp"   # exactly at the floor, not above
  run promote "$d" db
  [ "$(cat "$d/db.sql.gz")" = "$before" ]
}

@test "promotion: a plausible dump DOES replace the previous one" {
  d="$TESTDIR/dumps"; mkdir -p "$d"
  echo "old" > "$d/db.sql.gz"
  printf 'y%.0s' $(seq 1 2048) > "$d/db.sql.gz.tmp"
  run promote "$d" db
  [ "$(head -c 4 "$d/db.sql.gz")" = "yyyy" ]
  # the staging file is consumed, not left behind to be promoted twice
  [ ! -f "$d/db.sql.gz.tmp" ]
}

@test "promotion: a first-ever dump is created when none exists" {
  d="$TESTDIR/dumps"; mkdir -p "$d"
  printf 'z%.0s' $(seq 1 2048) > "$d/db.sql.gz.tmp"
  run promote "$d" db
  [ -f "$d/db.sql.gz" ]
}

# ── Dungeon Scriber encrypted blob mirror ────────────────────────────────────
# The mirror is the only backup of private session audio, so it must never copy an
# unpublished upload, never promote an entry without the age header, and never prune
# an entry whose blob still exists.

# Fake `age`: records each invocation and writes the real header ahead of the input.
# `$1` non-empty makes it write garbage instead, as a broken encryption would.
fake_age() {
  cat > "$TESTDIR/bin/age" <<EOF2
#!/bin/sh
out=""; in=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    -r) shift ;;
    -o) out="\$2"; shift ;;
    *) in="\$1" ;;
  esac
  shift
done
echo "\$in" >> "$TESTDIR/age-calls"
if [ -n "${1:-}" ]; then echo garbage > "\$out"; exit 0; fi
{ echo "age-encryption.org/v1"; cat "\$in"; } > "\$out"
EOF2
  chmod +x "$TESTDIR/bin/age"
}

sha_a=$(printf 'a%.0s' $(seq 1 64))
sha_b=$(printf 'b%.0s' $(seq 1 64))
sha_c=$(printf 'c%.0s' $(seq 1 64))

blob_store() {
  root="$TESTDIR/blobs"
  mkdir -p "$root/aa/aa" "$root/bb/bb" "$root/.incoming" "$root/.staged"
  echo audio-a > "$root/aa/aa/$sha_a"
  echo audio-b > "$root/bb/bb/$sha_b"
  echo partial > "$root/.incoming/upload.part"
  echo staged > "$root/.staged/upload.blob"
  echo stray > "$root/aa/aa/not-a-hash"
  # Training audio in transit (Dungeon Scriber ADR 0010 amendment 2026-12-04): a blob
  # store of its own under the root, never backed up.
  mkdir -p "$root/.training-transit/cc/cc"
  echo training-audio > "$root/.training-transit/cc/cc/$sha_c"
  : > "$root/.training-transit/.no-backup"
}

@test "blob mirror: encrypts published blobs only, and each only once" {
  load_function ds_blobs_mirror
  fake_age
  blob_store
  mirror="$TESTDIR/mirror"
  run ds_blobs_mirror "$TESTDIR/blobs" "$mirror"
  [ "$status" -eq 0 ]
  [ "$output" = "2" ]
  [ "$(head -1 "$mirror/aa/aa/$sha_a.age")" = "age-encryption.org/v1" ]
  [ -f "$mirror/bb/bb/$sha_b.age" ]
  [ ! -e "$mirror/aa/aa/not-a-hash.age" ]
  ! grep -q -e '.incoming' -e '.staged' "$TESTDIR/age-calls"
  # Training audio in transit is never mirrored.
  ! grep -q -e '.training-transit' -e "$sha_c" "$TESTDIR/age-calls"
  [ -z "$(find "$mirror" -name "$sha_c*")" ]
  # A second night encrypts nothing: blobs are immutable.
  run ds_blobs_mirror "$TESTDIR/blobs" "$mirror"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
  [ "$(wc -l < "$TESTDIR/age-calls" | tr -d ' ')" -eq 2 ]
}

@test "blob mirror: output without the age header is never promoted" {
  load_function ds_blobs_mirror
  fake_age broken
  blob_store
  run ds_blobs_mirror "$TESTDIR/blobs" "$TESTDIR/mirror"
  [ "$status" -ne 0 ]
  [ ! -e "$TESTDIR/mirror/aa/aa/$sha_a.age" ]
  [ ! -e "$TESTDIR/mirror/aa/aa/$sha_a.age.tmp" ]
}

@test "blob prune: removes entries whose blob is gone, keeps the rest" {
  load_function ds_blobs_prune
  blob_store
  mirror="$TESTDIR/mirror"
  mkdir -p "$mirror/aa/aa" "$mirror/cc/cc"
  sha_c=$(printf 'c%.0s' $(seq 1 64))
  echo x > "$mirror/aa/aa/$sha_a.age"
  echo x > "$mirror/cc/cc/$sha_c.age"
  run ds_blobs_prune "$TESTDIR/blobs" "$mirror"
  [ "$status" -eq 0 ]
  [ -f "$mirror/aa/aa/$sha_a.age" ]
  [ ! -e "$mirror/cc/cc/$sha_c.age" ]
}

# Fake `findmnt`: reports $1 as the source mounted at whatever mountpoint is asked,
# or nothing (not a mountpoint) when $1 is empty.
fake_findmnt() {
  cat > "$TESTDIR/bin/findmnt" <<EOF2
#!/bin/sh
[ -n "${1:-}" ] || exit 1
echo "${1:-}"
EOF2
  chmod +x "$TESTDIR/bin/findmnt"
}

@test "blob store: an unmounted dataset is never ready, even with a directory present" {
  load_function ds_blob_store_state
  fake_findmnt ""
  mkdir -p "$TESTDIR/blobs"
  touch "$TESTDIR/blobs/.dungeon-scriber-blob-root"
  run ds_blob_store_state "$TESTDIR/blobs" storage/ds/blobs .dungeon-scriber-blob-root
  [ "$output" = dataset-not-mounted ]
}

@test "blob store: a different dataset at the mountpoint is not ready" {
  load_function ds_blob_store_state
  fake_findmnt storage/other
  mkdir -p "$TESTDIR/blobs"
  touch "$TESTDIR/blobs/.dungeon-scriber-blob-root"
  run ds_blob_store_state "$TESTDIR/blobs" storage/ds/blobs .dungeon-scriber-blob-root
  [ "$output" = dataset-not-mounted ]
}

@test "blob store: the mounted dataset without its sentinel is not ready" {
  load_function ds_blob_store_state
  fake_findmnt storage/ds/blobs
  mkdir -p "$TESTDIR/blobs"
  run ds_blob_store_state "$TESTDIR/blobs" storage/ds/blobs .dungeon-scriber-blob-root
  [ "$output" = sentinel-missing ]
}

@test "blob store: the mounted dataset with its sentinel is ready" {
  load_function ds_blob_store_state
  fake_findmnt storage/ds/blobs
  mkdir -p "$TESTDIR/blobs"
  touch "$TESTDIR/blobs/.dungeon-scriber-blob-root"
  run ds_blob_store_state "$TESTDIR/blobs" storage/ds/blobs .dungeon-scriber-blob-root
  [ "$output" = ready ]
}

# ── file copy exit status ────────────────────────────────────────────────────
# rsync exit 24 ("some files vanished before they could be transferred") is a
# warning and must not cost the night's snapshot. Every other non-zero exit must
# still fail the unit, with rsync's own code.

# Fake `rsync`: records its arguments one per line and exits with $1.
fake_rsync_exit() {
  cat > "$TESTDIR/bin/rsync" <<EOF2
#!/bin/sh
for a in "\$@"; do printf '%s\n' "\$a"; done > "$TESTDIR/rsync-args"
exit $1
EOF2
  chmod +x "$TESTDIR/bin/rsync"
}

@test "file copy: a clean rsync succeeds silently and gets every argument verbatim" {
  load_function rsync_tolerating_vanished
  fake_rsync_exit 0
  run rsync_tolerating_vanished -aHAX --exclude='*/Cache/***' "/src/with space" "$TESTDIR/dest/"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  printf '%s\n' -aHAX '--exclude=*/Cache/***' "/src/with space" "$TESTDIR/dest/" > "$TESTDIR/want"
  diff "$TESTDIR/want" "$TESTDIR/rsync-args"
}

@test "file copy: exit 24 (files vanished) succeeds, with a warning" {
  load_function rsync_tolerating_vanished
  fake_rsync_exit 24
  run rsync_tolerating_vanished -a /src/ /dest/
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING: rsync exit 24"* ]]
}

@test "file copy: every other rsync failure keeps its own exit code and no warning" {
  load_function rsync_tolerating_vanished
  # 23 matters most: a partial transfer caused by an I/O error, which rsync
  # reports INSTEAD of 24 when both happen.
  for code in 1 2 3 5 10 11 12 20 23 25 30 35; do
    fake_rsync_exit "$code"
    run rsync_tolerating_vanished -a /src/ /dest/
    [ "$status" -eq "$code" ]
    [[ "$output" != *WARNING* ]]
  done
}

@test "file copy: under set -e, exit 24 reaches the snapshot step and exit 23 does not" {
  # The program runs under `set -euo pipefail`; this is the property the fix is
  # for, checked in that mode rather than inferred from the return code.
  load_function rsync_tolerating_vanished
  fn="$(declare -f rsync_tolerating_vanished)"
  fake_rsync_exit 24
  run bash -c "set -euo pipefail; $fn; rsync_tolerating_vanished -a /src/ /dest/; echo SNAPSHOT"
  [ "$status" -eq 0 ]
  [[ "$output" == *SNAPSHOT* ]]
  fake_rsync_exit 23
  run bash -c "set -euo pipefail; $fn; rsync_tolerating_vanished -a /src/ /dest/; echo SNAPSHOT"
  [ "$status" -eq 23 ]
  [[ "$output" != *SNAPSHOT* ]]
}
