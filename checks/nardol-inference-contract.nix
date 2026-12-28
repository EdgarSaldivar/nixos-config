{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:

# The inference endpoint gained runtime model switching on 2026-09-17, and with
# it three couplings that are invisible at the point of edit and expensive at
# the point of failure. Each assertion below exists because breaking it produces
# a WORKING deployment that is wrong, not a build error.
let
  cfg = nixosConfigurations.nardol.config;
  inference = cfg.nardol.inference;
  profileData = import ../lib/inference-profiles.nix;
  amonDinPackages = import ../pkgs/amon-din.nix { inherit pkgs; };
  profileNames = lib.attrNames profileData.profiles;
  batch = profileData.profiles."glm-4.6v-flash";
  single = profileData.profiles."glm-4.6v-flash-single";
  muse = profileData.profiles."muse-glimmer-1.5-30b-uncensored";
  qwen4 = profileData.profiles."qwen4-35b-a3b";

  # Inspect the generated command for each named profile, rather than only
  # checking that the argument-building source contains a flag somewhere.
  profileCommand =
    name:
    lib.findFirst (line: lib.hasInfix "exec docker " line) "" (
      lib.splitString "\n" (builtins.elemAt (lib.splitString "\n${name})\n" launcherText) 1)
    );
  museCommand = profileCommand "muse-glimmer-1.5-30b-uncensored";
  qwen4Command = profileCommand "qwen4-35b-a3b";
  batchCommand = profileCommand "glm-4.6v-flash";
  singleCommand = profileCommand "glm-4.6v-flash-single";

  # The unit the arbitration, restore and inhibit paths all name by hand.
  ikUnit = cfg.systemd.services."docker-ikllama" or null;
  launcherText = if ikUnit == null then "" else ikUnit.script;

  # The Mac menu is built from the same file. If someone replaces that import
  # with a hand-written list, the menu starts offering models nardol cannot
  # serve -- the exact drift lib/inference-profiles.nix exists to prevent.
  amonDinText = builtins.readFile ../pkgs/amon-din.nix;
  localProbeText = builtins.readFile ../pkgs/nardol-local-seat-probe.nix;
  fakeCurl = pkgs.writeShellApplication {
    name = "curl";
    text = ''
      status="''${FAKE_CURL_STATUS:-0}"
      if [ "$status" = 0 ]; then
        response="''${FAKE_CURL_RESPONSE:-}"
        if [ -z "$response" ]; then
          response='{"state":"ready"}'
        fi
        printf '%s\n' "$response"
      else
        exit "$status"
      fi
    '';
  };
  localProbeUnderTest = pkgs.callPackage ../pkgs/nardol-local-seat-probe.nix {
    curl = fakeCurl;
  };
  leaseSource = builtins.readFile ../pkgs/nardol-lease/main.go;
  leaseExec = cfg.systemd.services.nardol-lease.serviceConfig.ExecStart;

  # Every servable GGUF must sit under the directory the container mounts, or
  # the server fails at load with a path only its own log mentions.
  ggufRoot = "${inference.stateDir}/gguf";
  badPaths = lib.filter (p: p != null && !lib.hasPrefix "${ggufRoot}/" p) (
    lib.mapAttrsToList (_: p: p.ggufFile) profileData.profiles
    ++ lib.mapAttrsToList (_: p: p.draftModel) profileData.profiles
    ++ lib.mapAttrsToList (_: p: p.mmproj) profileData.profiles
  );

  # nInfer consumes its checkpoint from /models, which is the read-only view
  # of ggufRoot.  Unlike GGUF paths, its field is deliberately a relative
  # filename: an absolute host path would leak into the container command and
  # make the mount contract impossible to verify.
  badNinferFiles = lib.filter (
    name:
    let
      p = profileData.profiles.${name};
    in
    p.engine == "ninfer"
    && p.ninferFile != null
    && (lib.hasPrefix "/" p.ninferFile || lib.hasInfix "/../" "/${p.ninferFile}")
  ) profileNames;

  # A field that belongs to another engine is ignored by this one, so setting
  # it reads as a choice and does nothing. Each engine's foreign fields:
  ggufOnly = [
    "ggufFile"
    "mmproj"
    "specStages"
    "mtpRequantizeOutputTensor"
    "cpuMoe"
    "draftModel"
    "batchSize"
    "ubatchSize"
  ];
  vllmOnly = [
    "model"
    "quantization"
    "gpuMemoryUtilization"
    "kvCacheMemoryBytes"
    "expandableSegments"
    "enforceEager"
    "allowLongContext"
    "image"
    "reasoningParser"
    "toolCallParser"
  ];
  ninferOnly = [
    "ninferFile"
    "modelId"
  ];

  # A profile's own image must be content-addressed like the module's: a
  # registry digest, or a local build pinned by its image ID. A tag on a local
  # build is reassigned by the next `docker build -t` without a commit here.
  unpinnedImages = lib.filter (
    name:
    let
      i = profileData.profiles.${name}.image;
    in
    i != null && !(lib.hasInfix "@sha256:" i || lib.hasPrefix "sha256:" i)
  ) profileNames;
  foreign = {
    ik-llama = vllmOnly ++ ninferOnly;
    llama-cpp =
      vllmOnly
      ++ ninferOnly
      ++ [
        "specStages"
        "mtpRequantizeOutputTensor"
        "cpuMoe"
        "draftModel"
        "batchSize"
        "ubatchSize"
      ];
    vllm = ggufOnly ++ ninferOnly;
    # nInfer needs its own digest-pinned image just like vLLM, but none of
    # vLLM's checkpoint or allocator knobs apply to it.
    ninfer = ggufOnly ++ (lib.remove "image" vllmOnly);
  };
  badEngine = lib.filter (name: !(foreign ? ${profileData.profiles.${name}.engine})) profileNames;
  misplaced = lib.concatMap (
    name:
    let
      p = profileData.profiles.${name};
    in
    map (f: "${name}.${f}") (lib.filter (f: p.${f} != null) (foreign.${p.engine} or [ ]))
  ) profileNames;
  conflictingKvBudgets = lib.filter (
    name:
    let
      p = profileData.profiles.${name};
    in
    p.kvCacheMemoryBytes != null && p.gpuMemoryUtilization != null
  ) profileNames;

  # ⛔ ONLY ik INHERITS A CONTEXT CEILING. The module default was measured for
  # the ik 27B; vLLM's weights are heavier and the same number OOMs at init
  # there (measured 2026-09-13). Each non-ik profile states its own.
  noCeiling = lib.filter (
    name:
    let
      p = profileData.profiles.${name};
    in
    p.engine != "ik-llama" && p.maxModelLen == null
  ) profileNames;
  noModel = lib.filter (
    name:
    let
      p = profileData.profiles.${name};
    in
    (p.engine == "vllm" && p.model == null)
    || (p.engine == "llama-cpp" && p.ggufFile == null)
    || (
      p.engine == "ninfer"
      && (p.ninferFile == null || p.modelId == null || p.kvType == null || p.image == null)
    )
  ) profileNames;

  # A profile asking for an mtp stage without a draft head only works when the
  # MODEL file carries the tensors. That is a property of the file, so it cannot
  # be checked here -- but the inverse can: a draft head with no mtp stage is
  # 1.8 GiB of VRAM bought for nothing.
  draftWithoutStage = lib.filter (
    name:
    let
      p = profileData.profiles.${name};
      stages = if p.specStages == null then inference.specStages else p.specStages;
    in
    p.draftModel != null && !lib.any (s: lib.hasPrefix "mtp" s) stages
  ) profileNames;
in

if !lib.elem profileData.default profileNames then
  throw "nardol inference: default profile '${profileData.default}' is not in lib/inference-profiles.nix"

else if badPaths != [ ] then
  throw "nardol inference: GGUF outside ${ggufRoot}, the container cannot see it: ${toString badPaths}"

else if badNinferFiles != [ ] then
  throw "nardol inference: nInfer file(s) ${toString badNinferFiles} must be relative to the read-only /models mount"

else if badEngine != [ ] then
  throw "nardol inference: profile(s) ${toString badEngine} name an engine the launcher does not know"

else if misplaced != [ ] then
  throw "nardol inference: field(s) ${toString misplaced} do not apply to that profile's engine and would be ignored"

else if conflictingKvBudgets != [ ] then
  throw "nardol inference: profile(s) ${toString conflictingKvBudgets} set both fixed KV bytes and GPU utilization"

else if
  muse.engine != "ninfer"
  || muse.ninferFile != "Muse-Glimmer-1.5-30B-Uncensored-NVFP4-ninferall-v4.ninfer"
  || muse.modelId != "muse-glimmer-1.5"
  || !(lib.hasPrefix "ghcr.io/iamwavecut/ninfer-all@sha256:" muse.image)
  || muse.maxModelLen != 262144
  || !(lib.all (arg: lib.hasInfix arg museCommand) [
    "${ggufRoot}:/models:ro"
    "${muse.image} serve /models/${muse.ninferFile}"
    "--model-id muse-glimmer-1.5"
    "--max-context 262144"
    "--kv-dtype sk4v4"
    "--nvfp4-w4a8-int"
    "--vision --vision-residency overlay"
    "--default-max-tokens 32768"
    "--kv-capacity auto"
    "--max-concurrency 4"
    "--host 0.0.0.0 --port 8080"
  ])
then
  throw "nardol inference: Muse Glimmer must use its pinned nInfer image, model ID, relative NVFP4 file, and configured 262144-token window"

else if
  qwen4.engine != "ninfer"
  || qwen4.ninferFile != "Qwen4-35B-A3B-Uncensored-DealignAI-Q4_K_M-ninferall-v4.ninfer"
  || qwen4.modelId != "qwen4-35b-a3b"
  || qwen4.image != muse.image
  || qwen4.maxModelLen != 262144
  || qwen4.kvType != "int8"
  || !(lib.all (arg: lib.hasInfix arg qwen4Command) [
    "${ggufRoot}:/models:ro"
    "${qwen4.image} serve /models/${qwen4.ninferFile}"
    "--model-id qwen4-35b-a3b"
    "--max-context 262144"
    "--kv-dtype int8"
    "--expert-residency host"
    "--ngram-table /models/Qwen4-35B-A3B-ngram-table-BF16-ninfer-v3.ninfer"
    "--ngram-residency ram"
    "--spec mtp"
    "--draft-tokens 3"
    "--lm-head-draft"
    "--vision --vision-residency overlay"
    "--default-max-tokens 32768"
    "--max-concurrency 1"
    "--host 0.0.0.0 --port 8080"
  ])
then
  throw "nardol inference: Qwen4 35B A3B must use its pinned nInfer image, n-gram table, MTP flags, and 262144-token window"

else if
  batch.engine != "vllm"
  || batch.model != "3MPER0RR/GLM-4.6V-Flash-3MPER0RR-abliterated"
  || batch.maxModelLen != 140000
  || batch.kvCacheMemoryBytes != 8724152320
  || builtins.div batch.kvCacheMemoryBytes 20480 != 425984
  || builtins.div batch.kvCacheMemoryBytes 20480 < 3 * batch.maxModelLen
  || batch.expandableSegments != true
  || batch.gpuMemoryUtilization != null
  || batch.quantization != "fp8"
  || batch.kvType != "fp8"
  || batch.enforceEager != false
  || batch.allowLongContext != true
  || batch.reasoningParser != "glm45"
  || batch.toolCallParser != "glm45"
  || !lib.hasInfix "--max-num-seqs 3" (lib.concatStringsSep " " batch.extraArgs)
  || !lib.hasInfix "--max-num-batched-tokens 4096" (lib.concatStringsSep " " batch.extraArgs)
  || !lib.hasInfix "--limit-mm-per-prompt {\"image\":16,\"video\":1}" (
    lib.concatStringsSep " " batch.extraArgs
  )
  || !lib.hasInfix "--mm-processor-kwargs {\"size\":{\"longest_edge\":7372800,\"shortest_edge\":12544}}" (
    lib.concatStringsSep " " batch.extraArgs
  )
  || !lib.hasInfix "--kv-cache-memory-bytes" batchCommand
  || !lib.hasInfix "8724152320" batchCommand
  || lib.hasInfix "--gpu-memory-utilization" batchCommand
  || !lib.hasInfix "PYTORCH_ALLOC_CONF=expandable_segments:True" batchCommand
  || !lib.hasInfix inference.image (
    builtins.elemAt (lib.splitString "PYTORCH_ALLOC_CONF=expandable_segments:True" batchCommand) 1
  )
then
  throw "nardol inference: GLM Batch lost its fixed KV budget, three 140k windows, vision limits, or launch flags"

else if
  single.engine != "vllm"
  || single.model != batch.model
  || single.maxModelLen != 140000
  || single.gpuMemoryUtilization != 0.95
  || single.kvCacheMemoryBytes != null
  || single.expandableSegments != null
  || single.quantization != "fp8"
  || single.kvType != "fp8"
  || single.enforceEager != false
  || single.allowLongContext != true
  || single.reasoningParser != "glm45"
  || single.toolCallParser != "glm45"
  || !lib.hasInfix "--max-num-seqs 1" (lib.concatStringsSep " " single.extraArgs)
  || !lib.hasInfix "--max-num-batched-tokens 4096" (lib.concatStringsSep " " single.extraArgs)
  || !lib.hasInfix "--limit-mm-per-prompt {\"image\":16,\"video\":1}" (
    lib.concatStringsSep " " single.extraArgs
  )
  || !lib.hasInfix "--mm-processor-kwargs {\"size\":{\"longest_edge\":55664000,\"shortest_edge\":12544}}" (
    lib.concatStringsSep " " single.extraArgs
  )
  || !lib.hasInfix "--gpu-memory-utilization" singleCommand
  || !lib.hasInfix "0.95" singleCommand
  || lib.hasInfix "--kv-cache-memory-bytes" singleCommand
  || lib.hasInfix "PYTORCH_ALLOC_CONF=expandable_segments:True" singleCommand
then
  throw "nardol inference: GLM Single's stable budget, vision settings, or allocator changed"

else if
  nixosConfigurations.nardol.options.nardol.inference ? powerLimitWatts
  || cfg.systemd.services ? nardol-inference-powerlimit
  || lib.hasInfix "nardol-inference-powerlimit" (
    builtins.readFile ../hosts/nixos/nardol/inference.nix
  )
then
  throw "nardol inference: retired GPU power cap option or service is still present"

else if noCeiling != [ ] then
  throw "nardol inference: non-ik profile(s) ${toString noCeiling} must set maxModelLen; the inherited one is ik's"

else if unpinnedImages != [ ] then
  throw "nardol inference: profile(s) ${toString unpinnedImages} name an image by tag; pin a digest or a local image ID"

else if noModel != [ ] then
  throw "nardol inference: profile(s) ${toString noModel} do not name a checkpoint their engine can read"

else if draftWithoutStage != [ ] then
  throw "nardol inference: profile(s) ${toString draftWithoutStage} load a draft head with no mtp stage"

# ⛔ THE UNIT NAME IS LOAD-BEARING AND IS SPELLED IN THREE OTHER PLACES.
# gaming-arbitration.nix conflicts with docker-ikllama by name,
# nardol-inference-restore starts it by name, and nardol-inference-inhibit binds
# to it. A container renamed per model would leave all three pointing at a unit
# that no longer exists -- and systemd CREATES a unit when you set properties on
# a name, so the phantom would absorb the policy while the real server ran
# without it. That exact failure is already recorded in inference.nix.
else if ikUnit == null || inference.containerName != "ikllama" then
  throw "nardol inference: docker-ikllama unit is gone; arbitration and restore name it directly"

# The engine and model are chosen by the launcher at exec time, from the state
# file. A unit that stops reading it serves the default after every switch while
# the menu reports the new choice.
else if !lib.hasInfix "read -r PROFILE < /var/lib/nardol-inference/profile" launcherText then
  throw "nardol inference: the launcher no longer reads the profile state file; every switch would silently serve the default"

else if lib.any (name: !lib.hasInfix "\n${name})\n" ("\n" + launcherText)) profileNames then
  throw "nardol inference: a profile has no branch in the launcher, so selecting it serves the default"

else if
  lib.any (n: !lib.hasInfix "--name=ikllama" n) (
    lib.filter (l: lib.hasInfix "exec docker" l) (lib.splitString "\n" launcherText)
  )
then
  throw "nardol inference: a launcher branch runs a container not named ikllama; stop and rm would miss it"

# ⛔ A TAG ON A PUBLISHED IMAGE LETS UPSTREAM CHANGE THE ENGINE WITH NO COMMIT.
else if
  !lib.hasInfix "@sha256:" inference.image || !lib.hasInfix "@sha256:" inference.llamaCppImage
then
  throw "nardol inference: the vLLM and llama.cpp images must be digest-pinned"

# ⚠️ A FLOATING TAG HERE MEANS THE NEXT REBUILD SILENTLY CHANGES THE ENGINE.
# /root/ik-rebuild.sh reassigns both `local` and `next`; only a revision tag
# pins what is actually deployed.
else if inference.ikLlamaImage == "ik-llama:local" || inference.ikLlamaImage == "ik-llama:next" then
  throw "nardol inference: ikLlamaImage pins a floating tag; use the revision tag the rebuild script printed"

else if
  !lib.hasInfix "profiles.profiles" amonDinText
  || !lib.hasInfix "profiles ? import ../lib/inference-profiles.nix" amonDinText
then
  throw "nardol inference: Amon Din no longer derives its model menu from the shared profile data"

else if
  !lib.hasInfix "nardol-local-seat-probe" amonDinText || !(amonDinPackages ? nardol-local-seat-probe)
then
  throw "nardol local seat: Amon Din must expose the standalone read-only availability probe"

else if
  !(amonDinPackages ? amon-din-serve)
  || !lib.hasInfix ''echo "Serve inference | bash='' amonDinText
  || !lib.hasInfix "nardol-model serve" amonDinText
  || !lib.hasInfix "systemctl stop nardol-gaming.target" (
    builtins.readFile ../hosts/nixos/nardol/inference.nix
  )
  || !lib.hasInfix "systemctl start docker-ikllama" (
    builtins.readFile ../hosts/nixos/nardol/inference.nix
  )
  || !lib.hasInfix ''wait_ready "$profile"'' (builtins.readFile ../hosts/nixos/nardol/inference.nix)
  || !lib.hasInfix "serve)" (builtins.readFile ../hosts/nixos/nardol/inference.nix)
then
  throw "nardol inference: Amon Din serve must wake the host and override gaming ownership"

# A unit that hit its restart limit refuses every start, including the switch
# back to a working profile, until reset-failed (hit 2026-10-08). The menu must
# offer the way out, and the lease must say when it is needed.
else if
  !(amonDinPackages ? amon-din-restore)
  || !lib.hasInfix "nardol-model restore" amonDinText
  || !lib.hasInfix "restore)" (builtins.readFile ../hosts/nixos/nardol/inference.nix)
  || !lib.hasInfix "systemctl reset-failed docker-ikllama.service" (
    builtins.readFile ../hosts/nixos/nardol/inference.nix
  )
  || !lib.hasInfix "start-limit-hit" leaseSource
  || !lib.hasInfix "--serving-state" leaseExec
then
  throw "nardol inference: the restart-limit recovery path (restore, lease reporting) is incomplete"

# Tried profiles (nardol-model try) live outside git, so the guards that keep
# them from becoming a second, unreviewed fleet config are checked here: a
# failing one falls back to the default, the HF token never reaches a command
# line, remote code is refused, and the lease only accepts validated names.
else if
  !lib.hasInfix "try)" (builtins.readFile ../hosts/nixos/nardol/inference.nix)
  || !lib.hasInfix "forget)" (builtins.readFile ../hosts/nixos/nardol/inference.nix)
  || !lib.hasInfix ''user_profile "$PROFILE" || true'' (
    builtins.readFile ../hosts/nixos/nardol/inference.nix
  )
  || !lib.hasInfix "--env-file" (builtins.readFile ../hosts/nixos/nardol/inference.nix)
  || !lib.hasInfix "-H @" (builtins.readFile ../hosts/nixos/nardol/inference.nix)
  || !lib.hasInfix "auto_map" (builtins.readFile ../hosts/nixos/nardol/inference.nix)
  || !lib.hasInfix ''SuccessExitStatus = "143 137"'' (
    builtins.readFile ../hosts/nixos/nardol/inference.nix
  )
  || !lib.hasInfix "--user-profiles-dir" leaseExec
  || !lib.hasInfix "triedName.MatchString" leaseSource
  || !(amonDinPackages ? amon-din-try)
then
  throw "nardol inference: tried profiles lost a guard (fallback, token handling, remote-code refusal, or name validation)"

# The Palantír switch must survive model switches and reboots (the unit's own
# condition reads it), and the menu must be able to show and flip it.
else if
  !lib.hasInfix "[ ! -e ${"$"}{offFile} ] || exit 1" (
    builtins.readFile ../hosts/nixos/nardol/palantir.nix
  )
  || !lib.hasInfix "--palantir-off-file" (builtins.readFile ../hosts/nixos/nardol/inference-lease.nix)
  || !lib.hasInfix "func palantirState" leaseSource
  || !(amonDinPackages ? amon-din-palantir-toggle)
  || !lib.hasInfix "nardol-palantir" amonDinText
then
  throw "nardol inference: the Palantír on/off switch lost its condition, lease report, or menu toggle"

else if
  !lib.hasInfix "http://nardol:8002/status" localProbeText
  || !lib.hasInfix ''"state":"asleep"'' localProbeText
  || !lib.hasInfix ''"state":"degraded"'' localProbeText
  || !lib.hasInfix "28)" localProbeText
  || !lib.hasInfix "6)" localProbeText
  || !lib.hasInfix "7)" localProbeText
  || !lib.hasInfix ''HandleFunc("/status"'' leaseSource
  || !lib.hasInfix ''"state": "gaming"'' leaseSource
  || !lib.hasInfix ''"state": "busy"'' leaseSource
  || !lib.hasInfix ''"state": "loading"'' leaseSource
  || !lib.hasInfix ''"state": "ready"'' leaseSource
then
  throw "nardol local seat: status must distinguish unreachable, HTTP failure, gaming, busy, loading, and ready without waking the host"

else if
  !lib.hasInfix "--health-url" leaseExec
  || !lib.hasInfix "--model-state" leaseExec
  || !lib.hasInfix inference.profileStateFile leaseExec
  || !lib.hasInfix "--known-profiles" leaseExec
  || !lib.hasInfix "--gaming-unit" leaseExec
  || !lib.hasInfix "--inference-unit" leaseExec
then
  throw "nardol local seat: nardol-lease status inputs are not bound to the selected inference service"

else
  pkgs.runCommand "nardol-inference-contract-ok"
    {
      nativeBuildInputs = [
        localProbeUnderTest
        pkgs.gnugrep
      ];
    }
    ''
      assert_state() {
        expected="$1"
        status="$2"
        actual=$(FAKE_CURL_STATUS="$status" nardol-local-seat-probe)
        printf '%s\n' "$actual" | grep -F '"state":"'"$expected"'"' >/dev/null
      }

      forwarded=$(FAKE_CURL_STATUS=0 FAKE_CURL_RESPONSE='{"state":"ready","detail":"fixture"}' nardol-local-seat-probe)
      test "$forwarded" = '{"state":"ready","detail":"fixture"}'
      assert_state asleep 28
      assert_state degraded 6
      assert_state degraded 7
      assert_state degraded 22
      assert_state degraded 55
      touch "$out"
    ''
