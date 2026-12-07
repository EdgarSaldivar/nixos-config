{ lib }:
let
  isFullGitRevision = value: builtins.isString value && builtins.match "[0-9a-f]{40}" value != null;
  zeroDigest = lib.concatStrings (lib.replicate 64 "0");

  # An all-zero digest is the inert renderer's own placeholder; accepting it here
  # would let a copied example pass as a release.
  isPinnedApiImage =
    value:
    builtins.isString value
    && builtins.match "ghcr\\.io/edgarsaldivar/dungeon-scriber-api@sha256:[0-9a-f]{64}" value != null
    && !lib.hasSuffix zeroDigest value;

  revisionContractSatisfied =
    release:
    let
      gitRevision = release.gitRevision or null;
      apiImageRevision = release.apiImageRevision or null;
    in
    (gitRevision == null && apiImageRevision == null)
    || (
      isFullGitRevision gitRevision
      && isFullGitRevision apiImageRevision
      && apiImageRevision == gitRevision
    );

  # The static-allocation band of the default 30000-32767 range: min(max(16, 2768/32), 128)
  # = 86 ports. Random NodePort allocation prefers the upper band, which makes a
  # collision here unlikely but not impossible: it falls back to this band when the upper
  # one is full, and another explicit assignment can pick the same port. The runbook
  # checks the port is free before raising exposure.
  isStaticNodePort = value: builtins.isInt value && value >= 30000 && value < 30086;
in
{
  inherit isFullGitRevision isPinnedApiImage revisionContractSatisfied;

  assertValid =
    release:
    assert lib.assertMsg (
      !release.staged || isFullGitRevision (release.gitRevision or null)
    ) "A staged Dungeon Scriber release must declare its reviewed full lowercase Git revision";
    assert lib.assertMsg (revisionContractSatisfied release)
      "The Dungeon Scriber API OCI revision must be a full Git SHA matching the reviewed revision";
    assert lib.assertMsg (
      !release.staged || isPinnedApiImage (release.apiImage or null)
    ) "A staged Dungeon Scriber release must use an immutable, non-placeholder GHCR sha256 reference";
    assert lib.assertMsg (
      !release.staged || (release.runtimeSecretReady && release.registryPullSecretReady)
    ) "Dungeon Scriber cannot be staged before its SOPS runtime and GHCR pull Secrets exist";
    assert lib.assertMsg (!release.registryPullSecretReady || release.runtimeSecretReady)
      "The Dungeon Scriber registry Secret is applied after the runtime Secret's namespace wait; raise runtimeSecretReady first";
    assert lib.assertMsg (
      !release.enabled || release.staged
    ) "Dungeon Scriber cannot be enabled before it is staged";
    assert lib.assertMsg (
      !release.tailnetExposure || release.enabled
    ) "Dungeon Scriber cannot expose an API that is not enabled";
    assert lib.assertMsg (
      builtins.isString release.placement.nodeName && release.placement.nodeName != ""
    ) "Dungeon Scriber placement must name a node";
    assert lib.assertMsg (
      !release.tailnet.https || release.tailnetExposure
    ) "Tailnet HTTPS proxies to the NodePort; it needs tailnetExposure";
    assert lib.assertMsg (
      !release.public.enable || release.enabled
    ) "Dungeon Scriber cannot publish an API that is not enabled";
    assert lib.assertMsg (
      builtins.isString release.public.hostname && lib.hasSuffix ".saldivar.io" release.public.hostname
    ) "The Dungeon Scriber public hostname must be a saldivar.io name (the wildcard certificate)";
    # Every path that may reach the API is either direct (no proxy) or exactly one
    # proxy hop (Serve on minas, or Traefik). Trusting a hop is safe only while no
    # direct client can reach the API, because a direct client could otherwise forge
    # the forwarded header the API would believe:
    #   * direct tailnet clients admitted (exposure without Serve): 0 hops;
    #   * otherwise, behind Serve and/or the public route: 0 or 1. Serve or Traefik
    #     with 0 hops is the transitional state the API rolls through before a
    #     direct path opens (and after it closes); the runbook gives the order;
    #   * with neither proxy in front: 0.
    assert lib.assertMsg
      (
        let
          directTailnet = release.tailnetExposure && !release.tailnet.https;
          proxied = (release.tailnetExposure && release.tailnet.https) || release.public.enable;
        in
        if directTailnet then
          release.api.trustProxyHops == 0
        else if proxied then
          lib.elem release.api.trustProxyHops [
            0
            1
          ]
        else
          release.api.trustProxyHops == 0
      )
      "The API trusts no hop while direct tailnet clients are admitted, and at most one hop behind Serve or Traefik";
    # The API accepts only true or false; a string or a missing key must not reach the
    # ConfigMap, where the API would refuse to start or silently take its default.
    assert lib.assertMsg (builtins.isBool (
      release.api.serverSpeakerNaming or null
    )) "Dungeon Scriber api.serverSpeakerNaming must be a boolean";
    # The API refuses to start on any other value, and a missing key would silently take
    # the API's default ("off"), so both are refused here.
    assert lib.assertMsg (lib.elem (release.api.voiceRetention or null) [
      "off"
      "count"
      "on"
    ]) "Dungeon Scriber api.voiceRetention must be \"off\", \"count\" or \"on\"";
    # Night audio kept for training ships inert. With intake on the API needs a transit
    # directory outside the blob store, the nightly mirror's exclusion and its sentinel, none of
    # which this release declares, so "off" is the only value until a later commit adds them.
    # A missing key would silently take the API's default, so it is refused too.
    assert lib.assertMsg (
      (release.api.trainingAudioIntake or null) == "off"
    ) "Dungeon Scriber api.trainingAudioIntake must be \"off\" (nothing declares a transit directory yet)";
    # Retention runs the deletions the policy promises for kept audio: "off" serves no due
    # list, "count" only logs, "on" serves deletions and empties transit.
    assert lib.assertMsg (lib.elem (release.api.trainingAudioRetention or null) [
      "off"
      "count"
      "on"
    ]) "Dungeon Scriber api.trainingAudioRetention must be \"off\", \"count\" or \"on\"";
    # The API refuses to start on a malformed Key ID or on only some of Apple's values, so the
    # one switch is either null or a whole Key ID, and it needs the runtime Secret.
    assert lib.assertMsg (
      (release.api.appleKeyId or null) == null
      || (
        builtins.isString release.api.appleKeyId
        && builtins.match "[A-Z0-9]{10}" release.api.appleKeyId != null
      )
    ) "Dungeon Scriber api.appleKeyId must be null or Apple's ten-character Key ID";
    assert lib.assertMsg (
      (release.api.appleKeyId or null) == null || release.runtimeSecretReady
    ) "Dungeon Scriber Sign in with Apple needs the SOPS runtime Secret";
    assert lib.assertMsg (isStaticNodePort release.tailnet.port)
      "The Dungeon Scriber tailnet port must be a static-band NodePort (30000-30085)";
    assert lib.assertMsg (
      release.storage.postgresStorageClass == "local-path-retain"
    ) "Dungeon Scriber PostgreSQL must use the Retain storage class";
    assert lib.assertMsg (lib.hasPrefix "/storage/" release.storage.blobHostPath)
      "The Dungeon Scriber blob store must live on a ZFS dataset under /storage";
    assert lib.assertMsg (builtins.isBool (
      release.api.modelArtifacts or null
    )) "Dungeon Scriber api.modelArtifacts must be a boolean";
    # The model volume is a separate dataset, never inside the blob store (whose GC and
    # backup own every file under it) nor around it.
    assert lib.assertMsg
      (
        let
          models = release.storage.modelHostPath or "";
          blobs = release.storage.blobHostPath;
        in
        lib.hasPrefix "/storage/" models
        && !lib.hasPrefix "${blobs}/" "${models}/"
        && !lib.hasPrefix "${models}/" "${blobs}/"
      )
      "The Dungeon Scriber model store must be its own ZFS dataset under /storage, apart from the blob store";
    release;
}
