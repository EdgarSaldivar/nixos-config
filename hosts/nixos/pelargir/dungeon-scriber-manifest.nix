# Render the Dungeon Scriber manifest from an already-validated release
# (minas-tirith/dungeon-scriber-release-contract.nix). A function of the release, so
# checks/dungeon-scriber-deployment-contract.nix renders the staged and exposed shapes
# through this same code instead of a copy that could drift from it.
#
# Keep the manifest permanently owned after its first activation. k3s does not prune a
# removed auto-deploy file, so `staged = false` renders an inert object set rather
# than dropping the file and leaving the previous release live.
{ lib, pkgs }:
release:
let
  zeroDigest = lib.concatStrings (lib.replicate 64 "0");
  apiImage =
    if release.staged then
      release.apiImage
    else
      "registry.invalid/dungeon-scriber/inert@sha256:${zeroDigest}";
  apiDigest = lib.last (lib.splitString "@sha256:" apiImage);
  # The phone model files (storage.modelHostPath), mounted read-only at modelRoot only
  # while api.modelArtifacts is on. Each piece is one flow-style YAML item (JSON is valid
  # YAML) or empty, so the template keeps a single shape.
  modelRoot = "/var/lib/dungeon-scriber/models";
  modelSentinel = "${modelRoot}/.dungeon-scriber-model-root";
  modelInitContainer = lib.optionalString release.api.modelArtifacts (
    "- "
    + builtins.toJSON {
      name = "require-model-dataset";
      image = apiImage;
      imagePullPolicy = "IfNotPresent";
      command = [
        "sh"
        "-ec"
      ];
      args = [
        ''
          if [ ! -f ${modelSentinel} ] || [ ! -f ${modelRoot}/manifest.json ]; then
            echo "model volume lacks .dungeon-scriber-model-root or manifest.json: is the ZFS dataset mounted?" >&2
            exit 1
          fi
        ''
      ];
      securityContext = {
        allowPrivilegeEscalation = false;
        capabilities.drop = [ "ALL" ];
        readOnlyRootFilesystem = true;
      };
      resources = {
        requests = {
          cpu = "10m";
          memory = "16Mi";
          ephemeral-storage = "1Mi";
        };
        limits.memory = "64Mi";
      };
      volumeMounts = [
        {
          name = "models";
          mountPath = modelRoot;
          readOnly = true;
        }
      ];
    }
  );
  modelVolumeMount = lib.optionalString release.api.modelArtifacts (
    "- "
    + builtins.toJSON {
      name = "models";
      mountPath = modelRoot;
      readOnly = true;
    }
  );
  modelVolume = lib.optionalString release.api.modelArtifacts (
    "- "
    + builtins.toJSON {
      name = "models";
      persistentVolumeClaim = {
        claimName = "model-data";
        readOnly = true;
      };
    }
  );
  # Sign in with Apple (api.appleKeyId): the API takes five values or none. The client, team
  # and Key ID are settings; the private key and the sealing key are files of the runtime
  # Secret. Each piece continues an existing template line, so off renders the same bytes.
  appleOn = (release.api.appleKeyId or null) != null;
  appleSecretEnv = lib.optionalString appleOn (
    "\n              APPLE_SIGN_IN_PRIVATE_KEY=\"$(cat /run/secrets/dungeon-scriber/apple-sign-in-private-key)\""
    + "\n              APPLE_SIGN_IN_SEALING_KEY=\"$(cat /run/secrets/dungeon-scriber/apple-sign-in-sealing-key)\""
    + "\n              export APPLE_SIGN_IN_PRIVATE_KEY APPLE_SIGN_IN_SEALING_KEY"
  );
  appleSecretItems = lib.optionalString appleOn (
    "\n              - { key: apple-sign-in-private-key, path: apple-sign-in-private-key, mode: 0440 }"
    + "\n              - { key: apple-sign-in-sealing-key, path: apple-sign-in-sealing-key, mode: 0440 }"
  );
  # The complete API ConfigMap data. It is rendered into the ConfigMap and hashed into
  # the Pod template from this one value, so any edit to any key rolls the API.
  apiConfig = {
    NODE_ENV = "production";
    HOST = "0.0.0.0";
    PORT = "3001";
    BLOB_ROOT = "/var/lib/dungeon-scriber/blobs";
    TRUST_PROXY_HOPS = toString release.api.trustProxyHops;
    LOG_LEVEL = release.api.logLevel;
    DEFAULT_ENTITLEMENTS = release.api.defaultEntitlements;
    AUTH_LOGIN_RATE_LIMIT_MAX = toString release.api.loginRateLimitMax;
    AUTH_ROTATION_RATE_LIMIT_MAX = toString release.api.rotationRateLimitMax;
    SERVER_SPEAKER_NAMING_ENABLED = lib.boolToString release.api.serverSpeakerNaming;
    VOICE_RETENTION = release.api.voiceRetention;
    TRAINING_AUDIO_INTAKE = release.api.trainingAudioIntake;
    TRAINING_AUDIO_RETENTION = release.api.trainingAudioRetention;
    # The report watch pings its healthchecks check's /fail URL once an undecided
    # report has waited longer than this (whole hours, 1-168).
    REPORT_WATCH_OVERDUE_HOURS = "12";
  }
  // lib.optionalAttrs release.api.modelArtifacts { MODEL_ARTIFACT_DIR = modelRoot; }
  // lib.optionalAttrs appleOn {
    APPLE_SIGN_IN_CLIENT_ID = "app.dungeonscriber";
    APPLE_SIGN_IN_TEAM_ID = "N449SAELDJ";
    APPLE_SIGN_IN_KEY_ID = release.api.appleKeyId;
  };
  # JSON is valid YAML, and builtins.toJSON quotes every value as a string.
  apiConfigData = builtins.toJSON apiConfig;
  configHash = builtins.hashString "sha256" apiConfigData;
  # Direct tailnet clients are admitted only while Serve is off, and the contract then
  # requires trustProxyHops = 0. Serve on with 0 hops is the transitional state that
  # lets the API roll to 0 hops BEFORE this policy opens (see the runbook).
  directTailnet = release.tailnetExposure && !release.tailnet.https;
  apiPort = [
    {
      protocol = "TCP";
      port = 3001;
    }
  ];
  # Host traffic (kubelet probes, Serve's loopback proxy) needs no rule; see the
  # api-ingress comment in the manifest. JSON is valid YAML.
  apiIngressRules = builtins.toJSON (
    lib.optional directTailnet {
      from = [ { ipBlock.cidr = release.tailnet.clientCidr; } ];
      ports = apiPort;
    }
    # The public route: only minas' Traefik Pods, which run in their own namespace
    # with a Pod IP (hostPort, not hostNetwork), so they are not host traffic.
    ++ lib.optional release.public.enable {
      from = [
        {
          namespaceSelector.matchLabels."kubernetes.io/metadata.name" = release.public.ingressNamespace;
          podSelector.matchLabels.app = release.public.ingressApp;
        }
      ];
      ports = apiPort;
    }
  );
in
pkgs.replaceVars ../minas-tirith/manifests/dungeon-scriber.yaml.in {
  inherit apiImage;
  gitRevision =
    if release.staged then release.gitRevision else lib.concatStrings (lib.replicate 40 "0");
  inherit (release.placement) nodeName;
  inherit (release.storage)
    postgresStorageClass
    postgresSize
    blobHostPath
    blobCapacity
    modelHostPath
    modelCapacity
    ;
  inherit modelInitContainer modelVolumeMount modelVolume;
  inherit appleSecretEnv appleSecretItems;
  inherit apiConfigData configHash;
  inherit apiIngressRules;
  statefulReplicas = if release.staged then "1" else "0";
  apiReplicas = if release.enabled then "1" else "0";
  migrationSuspended = if release.enabled then "false" else "true";
  migrationJobName = "dungeon-scriber-migrate-${builtins.substring 0 12 apiDigest}";
  # The NodePort exists only while exposure is declared; minas drops it on every
  # interface but the tailnet regardless (minas-tirith/dungeon-scriber.nix).
  tailnetServiceSpec =
    if release.tailnetExposure then
      "{ type: NodePort, externalTrafficPolicy: Local, selector: { app: dungeon-scriber-api }, "
      + "ports: [{ name: http, port: 3001, targetPort: http, nodePort: ${toString release.tailnet.port} }] }"
    else
      "{ type: ClusterIP, selector: { app: dungeon-scriber-api }, ports: [{ name: http, port: 3001, targetPort: http }] }";
}
