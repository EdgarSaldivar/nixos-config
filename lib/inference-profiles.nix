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
    modelId = null; # the API model ID, nInfer and QEngine
    # QEngine (lib/engines/qengine.nix): folders relative to ggufRoot.
    modelDir = null;
    draftDir = null;
    # All engines.
    maxModelLen = null;
    extraArgs = [ ];
    # The profile to serve after two failed starts in a row. Give it the same
    # model ID and window, so clients do not notice which one answers.
    fallback = null;
  };
in
{
  # The profile served when nothing has been chosen, and the fallback whenever
  # the saved choice names a profile that no longer exists.
  default = "muse-glimmer-1.5-30b-uncensored";

  profiles = builtins.mapAttrs (_: p: fields // p) {
    # chibifire/Muse-Glimmer-1.5-30B-Uncensored-Heretic-INT4-QEngine, with Meta's
    # own drafter. The measurements are in lib/engines/qengine.nix. It is a
    # different uncensoring edit from the NInfer file below; its author reports
    # 0 of 50 refusals and HumanEval 163/164 (official model 161/164).
    #
    # ⚠️ This name was the NInfer profile until 2026-12-31. It was kept so the
    # choice saved on nardol, and a rollback to an older generation, both still
    # name a profile that exists.
    "muse-glimmer-1.5-30b-uncensored" = {
      engine = "qengine";
      label = "Muse-Glimmer 1.5 30B (uncensored)";
      summary = "INT4 on QEngine with images and video, up to 16 requests, 262k context.";
      modelDir = "muse-glimmer-1.5-30b-uncensored-int4";
      draftDir = "muse-glimmer-1.5-30b-int4-assistant";
      # 2.7.3
      image = "ghcr.io/bpx03/qengine@sha256:74eb84c2baf362848938cc76526f76a0985bcae684f89dd969f189b8ca33719a";
      modelId = "muse-glimmer-1.5";
      maxModelLen = 262144;
      fallback = "muse-glimmer-1.5-30b-uncensored-ninfer";
    };

    # WaveCut/Muse-Glimmer-1.5-30B-Uncensored-NVFP4-NInfer-all. The .ninfer
    # checkpoint is stored under ggufRoot and served by its own pinned image.
    "muse-glimmer-1.5-30b-uncensored-ninfer" = {
      engine = "ninfer";
      label = "Muse-Glimmer 1.5 30B (uncensored, fallback)";
      summary = "Slower fallback for the one above. NVFP4 vision, four requests, 262k context.";
      ninferFile = "Muse-Glimmer-1.5-30B-Uncensored-NVFP4-ninferall-v4.ninfer";
      image = "ghcr.io/iamwavecut/ninfer-all@sha256:77d0db02b12750d80f03bbaf05ca45151d20eb4d616977a37e8142fdd6348c92";
      modelId = "muse-glimmer-1.5";
      maxModelLen = 262144;
      kvType = "sk4v4";
      extraArgs = [
        "--nvfp4-w4a8-int"
        "--vision"
        "--vision-residency"
        "overlay"
        "--kv-capacity"
        "auto"
        "--max-concurrency"
        "4"
      ];
    };

    "qwen4-35b-a3b" = {
      engine = "ninfer";
      label = "Qwen4 35B A3B (uncensored)";
      summary = "DealignAI Q4_K_M Qwen4 35B A3B with vision, MTP speculative decoding and 262k context.";
      ninferFile = "Qwen4-35B-A3B-Uncensored-DealignAI-Q4_K_M-ninferall-v4.ninfer";
      image = "ghcr.io/iamwavecut/ninfer-all@sha256:77d0db02b12750d80f03bbaf05ca45151d20eb4d616977a37e8142fdd6348c92";
      modelId = "qwen4-35b-a3b";
      maxModelLen = 262144;
      kvType = "int8";
      extraArgs = [
        # Keep the routed experts in RAM and cache hot experts on the 24 GiB GPU.
        "--expert-residency"
        "host"
        "--ngram-table"
        "/models/Qwen4-35B-A3B-ngram-table-BF16-ninfer-v3.ninfer"
        "--ngram-residency"
        "ram"
        "--spec"
        "mtp"
        "--draft-tokens"
        "3"
        "--lm-head-draft"
        "--vision"
        "--vision-residency"
        "overlay"
        "--max-concurrency"
        "1"
      ];
    };

    # ── QWEN3.5-9B, FP8 AT LOAD, MANY SHORT REQUESTS ──────────────────────
    #
    # Qwen/Qwen3.5-9B (official; 9.7B dense hybrid with vision and an MTP head), FP8 weights
    # quantized at load (Ada runs FP8 natively), fp8 KV, on the stock pinned image. Measured
    # 2026-11-11 for PinCollector's two jobs against the 27B heretic on ik-llama (report:
    # starlight-handoff reports/qwen-serving-bench.md, setup D1b; same harness for both):
    #
    #                                   this profile          qwen3.8-27b-heretic
    #   release sheets, 693 fields      683, 0 wrong silently  693, 0
    #   seconds per sheet               41                     49
    #   Suggest details reader, 52      0 failures, 0.9 s      1 failure, 2.0 s
    #   8 / 16 lookups at once, p95     1.6 s / 2.3 s          15.8 s / -
    #   lookups a minute at 8 / 16      298 / 412              30 (one at a time)
    #   4 lookups during a sheet read   waited 1.1-1.3 s       up to 8.2 s
    #   decode, one stream              107 tok/s              72 tok/s
    #   peak 23,908 MiB; startup 175 s from a warm download.
    #
    # The ten sheet misses are series positions ("11 of 12") and "N Pins On A Card" left off a
    # name, all flagged for the admin. The 27B column is a model no longer offered here; it stays
    # as the bar this one was measured against.
    #
    # 16k per request: a lookup is 2-3k tokens, a sheet panel ~1.7k in and up to 6,000 out.
    # ⚠️ PREFIX CACHING ON, AGAINST THE MODULE DEFAULT (the flag below comes after the module's
    # --no-enable-prefix-caching, and the last one wins): every lookup repeats the same system
    # prompt and series list. It is the trigger in the open hybrid-model corruption reports, so
    # watch for garbled answers; the measured accuracy equals the same model with it off (8x64k).
    # 8192-token prefill chunks at 0.90 were measured clean. vLLM's startup profile skips the
    # GDN prefill transient, so a bigger chunk or utilisation is unmeasured. Images only (video
    # 0), capped at 1 MP. The checkpoint must already be in the HF cache
    # under /srv/inference (HF_HUB_OFFLINE); it is, since the 2026-11-11 benchmark.
    "qwen3.5-9b-fp8-batch" = {
      engine = "vllm";
      label = "Qwen3.5-9B FP8 (many short requests)";
      summary = "9B with vision, 32 at once, 16k each, prefix cache: ~400 lookups/min. Stock image.";
      model = "Qwen/Qwen3.5-9B";
      quantization = "fp8";
      maxModelLen = 16384;
      gpuMemoryUtilization = 0.90;
      enforceEager = false;
      extraArgs = [
        "--max-num-seqs"
        "32"
        "--max-num-batched-tokens"
        "8192"
        "--enable-prefix-caching"
        "--limit-mm-per-prompt"
        ''{"image":16,"video":0}''
        "--mm-processor-kwargs"
        ''{"max_pixels":1048576}''
        "--speculative-config"
        ''{"method":"qwen3_next_mtp","num_speculative_tokens":2}''
        # Qwen's non-thinking preset, for requests that send no
        # sampling (vLLM otherwise takes the checkpoint's thinking preset).
        "--override-generation-config"
        ''{"temperature":0.7,"top_p":0.8,"top_k":20,"min_p":0.0}''
      ];
    };
  };
}
