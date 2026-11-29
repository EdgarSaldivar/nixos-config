{
  # Dungeon Scriber: tailnet HTTPS through Serve, and the public origin through minas'
  # Traefik once `public.enable` is set. See
  # docs/runbooks/minas-tirith/dungeon-scriber.md for what each gate does and the order
  # in which they are raised and lowered. With every gate false the frozen manifest
  # declares no Pod and no Secret: workloads are at zero replicas, the migration Job is
  # suspended, and pelargir reads no Dungeon Scriber SOPS keys. The runbook lists the
  # exact set of objects and host rules that merging this file still creates.
  #
  # The release is pinned and its secrets exist (secrets/dungeon-scriber.yaml), but it is
  # Enabled and served over tailnet HTTPS (tailscale serve on minas).
  #
  # Image published from reviewed Dungeon Scriber commit 87ec2336f3d2f57b79ddb076026aab93f90e7122:
  # 3068197b plus #200 to #217. Server changes: voice retention (migration 0058:
  # voice_profiles.last_used_at; the API's maintenance run deletes voice data on the privacy
  # policy's schedule, switched by api.voiceRetention below, "count" in this release, so it only
  # logs what would go), the premium beta API (migration 0059: grants, the allowance, premium
  # runs, members' notes and recaps, withdrawal triggers; premium comes only from a campaign's
  # grant, every PREMIUM_* setting stays unset, so no premium job is enqueued or leased and Beta
  # premium isn't offered; DEFAULT_ENTITLEMENTS stays beta-all, which never expands to a premium
  # capability), the training consent wording each answer was given to (migration 0060, two
  # nullable columns), and two license-registry entries, q2-ev9-multi5-pn3-coreml (the multi-slot
  # card reader with the phone notes slot filled) and its slot patch, already in the model
  # dataset: this image lists eight phone models; the previous image skips the two new ones. The
  # migration Job (renamed with the digest) applies 0058 to 0060; all three are additive and the
  # previous image runs on them. No SRD pack changed, so stored characters are unaffected.
  # GitHub Actions was unavailable, so the image was built from a clean `git archive` of that
  # commit with `docker buildx` (linux/amd64, min provenance) on the owner's build host and pushed
  # to the same package. Its org.opencontainers.image.revision label matches the commit (User
  # node, WorkingDir /app, Cmd node apps/api/dist/server.js). The package is private, so pulls
  # need the dungeon-scriber-registry Secret, and the runbook proves a pull of this digest with it
  # on the API's node before the switch. The previous image (3068197b, sha256:bb4d8efe…) is the
  # way back with no SQL step before it serves, while no app build pins the new reader; training
  # choices made while it serves keep the new wording column's earlier value, so a roll forward
  # afterwards resets the wording of those answers first (the release runbook's
  # rollforward-wording.sql). The earlier releases' rollback notes (d7922ecb, ab54d537, de9dcc66,
  # 0053 to 0056, and never below a96d244b once an offline hold exists) still apply below that. No
  # production worker runs, and nardol's worker pin is unchanged.
  staged = true;
  enabled = true;
  # Set only after secrets/dungeon-scriber.yaml exists with every key the runbook
  # lists. Until then pelargir's sops-nix has nothing to decrypt and must not try.
  runtimeSecretReady = true;
  registryPullSecretReady = true;
  # Turns the api-tailnet Service into a NodePort. minas' raw-table gate for this port
  # is installed unconditionally, so it is already in place before this is raised.
  tailnetExposure = true;
  gitRevision = "87ec2336f3d2f57b79ddb076026aab93f90e7122";
  apiImage = "ghcr.io/edgarsaldivar/dungeon-scriber-api@sha256:30d5ed64aeea56fc3cdd7322b0d299c1331e09928e8e89589e9da5d0a195bb26";
  apiImageRevision = "87ec2336f3d2f57b79ddb076026aab93f90e7122";

  # ADR 0010 §6: placement, storage and endpoints are configuration, not literals
  # scattered through the manifest. The template, the minas firewall gate, the
  # backup program and the contract checks all read these values.
  placement = {
    nodeName = "minas-tirith";
  };
  storage = {
    postgresStorageClass = "local-path-retain";
    postgresSize = "20Gi";
    # A dedicated ZFS dataset on the `storage` pool, created by hand (disko may
    # never touch these pools) and backed up, age-encrypted, to storage2. ADR 0006
    # needs local POSIX rename/fsync, so this is a static `local` PersistentVolume,
    # never a network filesystem. local-path-retain would put it on the root NVMe,
    # which is ext4 rather than ZFS.
    # The volume is only a directory path to kubelet: an unmounted dataset leaves an
    # empty mountpoint directory that would mount fine. The API's require-blob-dataset
    # init container and the backup program both refuse a path that lacks the
    # hand-written `.dungeon-scriber-blob-root` sentinel, and the backup also requires
    # blobDataset to be mounted exactly at blobHostPath.
    blobDataset = "storage/dungeon-scriber/blobs";
    blobHostPath = "/storage/dungeon-scriber/blobs";
    blobCapacity = "500Gi";
    # The phone model files the API hosts (MODEL_ARTIFACT_DIR; manifest.json plus
    # files/<sha256>). A second hand-created dataset on the same pool, also a static
    # `local` PersistentVolume, and mounted read-only: the API only reads it, and the
    # owner places files by hand. The API refuses a directory whose files do not hash to
    # the registry's pins, and its require-model-dataset init container refuses a path
    # without the hand-written `.dungeon-scriber-model-root` sentinel, so an unmounted
    # dataset never serves an empty or stale manifest. The files are reproducible from
    # the owner's staging copy, so the dataset is not backed up (the backup never reads
    # /storage).
    modelDataset = "storage/dungeon-scriber/models";
    modelHostPath = "/storage/dungeon-scriber/models";
    modelCapacity = "10Gi";
  };
  tailnet = {
    # A static NodePort, chosen in the low band of 30000-32767 that Kubernetes prefers
    # to leave for explicit assignment. That makes a collision unlikely, not
    # impossible: random allocation falls back to this band when the upper one is
    # full, and another Service can request the same port explicitly. The runbook
    # checks the port is free before tailnetExposure is raised.
    port = 30080;
    interface = "tailscale0";
    # Tailnet client addresses. The direct NodePort preserves them
    # (externalTrafficPolicy: Local), and the API NetworkPolicy admits them only while
    # the plain-HTTP path is the intended one.
    clientCidr = "100.64.0.0/10";
    # Option 2: HTTPS through `tailscale serve` on minas (minas-tirith/dungeon-scriber.nix).
    # One value drives both hosts: minas starts Serve and closes the direct NodePort,
    # and pelargir's api-ingress admits no direct tailnet client. Trusting Serve's hop
    # (api.trustProxyHops = 1) is a separate, later commit. The runbook gives the
    # order in each direction.
    https = true;
  };
  # ADR 0010 §4: the public origin, through minas' Traefik. Turning it on publishes the
  # route (minas, traefik-routes/catalog.nix) and admits the Traefik Pods to the API
  # on 3001 (pelargir, api-ingress). The DNS record is changed by hand in Cloudflare
  # and is not in this repository. Traefik is one proxy hop, like Serve.
  public = {
    enable = true;
    hostname = "dungeon.saldivar.io";
    # The Traefik Pods that api-ingress admits: namespace and `app` label of
    # manifests/traefik.yaml.
    ingressNamespace = "traefik";
    ingressApp = "traefik";
  };
  api = {
    # 0 while clients connect directly over the tailnet; 1 behind Serve or Traefik,
    # both of which are exactly one hop. 1 needs Serve or the public route, and is
    # refused while direct tailnet clients are admitted. Never change this and
    # tailnet.https in the same commit: see the runbook's Serve procedure.
    trustProxyHops = 1;
    logLevel = "info";
    defaultEntitlements = "beta-all";
    # Per-address auth limits (per 15 minutes). Public clients arrive through the
    # upstream edge host's TCP passthrough, so the API sees one address for all of them
    # and these act as a shared ceiling rather than a per-client one. They are raised
    # above the API's defaults (5 and 30) so one noisy client cannot lock out the table;
    # the per-account login throttle and the password-hash concurrency cap still apply.
    # Restore per-client limits once real client addresses reach Traefik (ROADMAP).
    loginRateLimitMax = 60;
    rotationRateLimitMax = 600;
    # SERVER_SPEAKER_NAMING_ENABLED: whether processing workers may read a campaign's
    # allowed enrolled voices to name diarized speakers. false is the off switch: the
    # API lists no voices to workers, refuses voice sample downloads and ignores names
    # a worker submits. Recordings and transcripts are unaffected either way.
    serverSpeakerNaming = true;
    # Whether the API serves the phone models in storage.modelHostPath. true mounts the
    # model volume read-only, adds the require-model-dataset init container and sets
    # MODEL_ARTIFACT_DIR. Raise it only after the dataset, its sentinel and the files
    # exist on minas (runbook). false is the off switch: the API serves an empty
    # model manifest and nothing else changes.
    modelArtifacts = true;
    # VOICE_RETENTION: the API's maintenance run deletes voice data on the privacy policy's
    # schedule (Dungeon Scriber ADR 0015 amendment 2026-11-27): a revoked profile after 30
    # days, a member who left or a retired guest after 12 months, any profile unused for 24
    # months. "off" leaves voice data alone (the API's default), "count" only logs how many
    # profiles each rule would delete, "on" deletes. The first deleting run is a production
    # data deletion: raise it to "on" only in a commit of its own, with the owner's go, after
    # a "count" run (see the runbook).
    voiceRetention = "count";
  };
}
