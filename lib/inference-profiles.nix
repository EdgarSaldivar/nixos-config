# Servable models for nardol's inference endpoint, as data.
#
# ⛔ ONE FILE BECAUSE TWO HOSTS NEED THE SAME LIST AND THEY CANNOT SEE EACH
# OTHER. hosts/nixos/nardol/inference.nix turns these into container arguments;
# pkgs/amon-din.nix turns them into a menu on dol-amroth. A menu offering a
# model nardol cannot serve is worse than no menu, and that is exactly what two
# hand-maintained lists produce after the first edit that only touches one.
#
# ⚠️ EVERY FIELD HERE IS A PER-MODEL FACT, NOT A PREFERENCE. Context ceilings,
# KV type and draft depth were measured against ONE checkpoint and do not
# transfer, to another model or to another card. A profile with the wrong ceiling
# starts fine and dies when the context fills — the failure this fleet has
# already been bitten by once.
#
# null means "inherit the module-level option" where inference.nix has one. The
# context window has none: every profile states its own.
#
# ⛔ A PROFILE CHOOSES ITS ENGINE, NOT JUST ITS MODEL. Switching to a vLLM
# profile replaces the NInfer server with vLLM inside the SAME systemd unit
# (see the launcher in inference.nix), because a checkpoint only runs on the
# engine whose format it is in: .ninfer files only in NInfer, safetensors only
# in vLLM. A field that does not apply to a profile's engine stays null, and
# nix flake check refuses a profile that sets one anyway.
let
  # Every field a consumer may read, so a profile names only what it uses.
  fields = {
    engine = "ik-llama";
    # GGUF engines (ik-llama, llama-cpp).
    ggufFile = null;
    mmproj = null;
    kvType = null;
    specStages = null;
    mtpRequantizeOutputTensor = null;
    cpuMoe = null;
    draftModel = null;
    batchSize = null;
    ubatchSize = null;
    # vLLM.
    model = null;
    quantization = null;
    gpuMemoryUtilization = null;
    kvCacheMemoryBytes = null; # fixed vLLM KV budget, instead of GPU utilization
    expandableSegments = null; # vLLM container's PyTorch allocator
    enforceEager = null;
    allowLongContext = null;
    image = null; # null: the module's pinned vLLM image
    reasoningParser = null; # null: qwen3
    toolCallParser = null; # null: the module's toolCallParser
    # NInfer-all uses the CUDA 13.4 image and a checkpoint relative to ggufRoot.
    ninferFile = null;
    modelId = null; # the API model ID, for every engine but vLLM and the GGUF ones
    # QEngine (lib/engines/qengine.nix): folders relative to ggufRoot.
    modelDir = null;
    draftDir = null;
    draftOption = null; # how the drafter is named; null: --assistant
    idleRam = null; # GB of host RAM for waiting conversations; null: 32
    # Basalt-Ada (lib/engines/basalt.nix): a pack relative to ggufRoot.
    basaltFile = null;
    # All engines.
    can = [ ]; # of "images", "video" and "tools", beside text
    maxModelLen = null;
    extraArgs = [ ];
  };
in
{
  # The profile served when nothing has been chosen, and the fallback whenever
  # the saved choice names a profile that no longer exists.
  default = "muse-glimmer-1.5-30b-uncensored";

  profiles = builtins.mapAttrs (_: p: fields // p) {
    # chibifire/Muse-Glimmer-1.5-30B-Uncensored-Heretic-INT4-QEngine, with Meta's
    # own drafter. The measurements are in lib/engines/qengine.nix. Its author
    # reports 0 of 50 refusals and HumanEval 163/164 (official model 161/164).
    #
    # ⚠️ KEEP THIS NAME WHEN THE ENGINE OR FILE CHANGES. It is the choice saved on
    # nardol, and older generations know it too. A saved name that no longer
    # exists serves the default.
    "muse-glimmer-1.5-30b-uncensored" = {
      engine = "qengine";
      label = "Coding + video: Muse 30B";
      summary = "Uncensored. Images and video, 262k context, up to 16 at once from one shared pool.";
      can = [
        "images"
        "video"
        "tools"
      ];
      modelDir = "muse-glimmer-1.5-30b-uncensored-int4";
      draftDir = "muse-glimmer-1.5-30b-int4-assistant";
      # 2.7.3
      image = "ghcr.io/bpx03/qengine@sha256:74eb84c2baf362848938cc76526f76a0985bcae684f89dd969f189b8ca33719a";
      modelId = "muse-glimmer-1.5";
      maxModelLen = 262144;
    };

    # bpx03/Qwen4-35B-A3B-KF4-DenseINT8-QEngine, the official model, with its
    # DFlash2 drafter. Measured against Seppia in lib/engines/qengine.nix.
    # Images cost no speed. The n-gram table and the experts that do not fit the
    # card take about 37 GB of host RAM.
    "qwen4-35b-a3b-fast" = {
      engine = "qengine";
      label = "Coding: Qwen4 35B (fastest)";
      summary = "The official model, not uncensored. Images but no video, 262k context, up to 4 at once from one shared pool.";
      can = [
        "images"
        "tools"
      ];
      modelDir = "qwen4-35b-a3b-kf4";
      draftDir = "qwen4-35b-a3b-dflash2";
      draftOption = "--drafts";
      idleRam = 16;
      # 2.7.3-vision: the plain image has no PyTorch, which Qwen4's images need.
      image = "ghcr.io/bpx03/qengine@sha256:63267e63ef406d1bf6c740f025c95ad47e8231f08b96994133eb7ed83ba06db4";
      modelId = "qwen4-35b-a3b";
      maxModelLen = 262144;
      extraArgs = [
        "--max-seqs"
        "4"
        "--vision"
        "1"
      ];
    };

    # SC117/Qwen4-35B-A3B-abliterated-Basalt. The measurements are in
    # lib/engines/basalt.nix. One request at a time: this is for one video
    # stream at full speed. A clip is cut down to 32k tokens; the model's own
    # default is 12k, which reads a minute in 2.3 s instead of 5 but sees less.
    "qwen4-35b-a3b-vision" = {
      engine = "basalt";
      label = "Video: Qwen4 35B";
      summary = "Uncensored. Images and video, 262k context, one at a time.";
      can = [
        "images"
        "video"
        "tools"
      ];
      basaltFile = "Qwen4-35B-A3B-abliterated-NVFP4.basalt";
      # v0.12.0-ada.2, built from pkgs/basalt-image on nardol.
      image = "sha256:951d7409d0b1bf4e159e8a26a5349bb2867bbd1d587261a7ebbc99c5fc609f23";
      modelId = "qwen4-35b-a3b";
      kvType = "int8";
      maxModelLen = 262144;
      extraArgs = [
        "--ple-io"
        "ram"
        "--vision"
        "dynamic"
        "--video-max-tokens"
        "32768"
      ];
    };
  };
}
