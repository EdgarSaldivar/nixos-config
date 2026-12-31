# What each GPU outside nardol can serve, by card (ids from lib/gpu-seats.nix).
#
# Read by the host (modules/nixos/fleet/gpu-serve.nix), which turns an entry into
# a container, and by the Mac menu (pkgs/amon-din.nix), which offers it.
# nardol's list is lib/inference-profiles.nix.
#
# ⛔ KEYED BY CARD, NOT BY MODEL. A context window, a cache type or a draft depth
# measured on one card says nothing about another. A card with no entry here is
# shown in the menu and serves nothing.
#
# `train = true` lets training runs queue for the card (`seatctl <card> train`).
# A card may have only that, and serve nothing. `trainWatts` lowers its power
# limit while a run has the card.
#
# `default = "free"` is a card that stays empty until something is chosen for it.
# `note` is a line the menu shows under the card's models.
#
# A card whose one model is another module's unit (`fleet.gpuServe.external`)
# lists just that model's label and summary, to be stopped and brought back.
#
# Fields of a model: label, summary, engine (a file in lib/engines), maxModelLen, extraArgs,
# and what that engine's file lists as required. Paths are relative to the
# host's fleet.gpuServe.modelRoot.
{
  # Pin Collector has first call on this card (owner, 2026-11-29).
  edoras-3090 = {
    train = true;
    port = 8010;
    default = "free";
    models = {
      # The A4000's model, already on the host's disk. Measured on this card at
      # 250 W, 2026-12-31: room for 234,168 tokens over all requests; a 126,437
      # token prompt recalled facts from its start, middle and end in 60 s; 32
      # requests at once filled the cache to 98.7% with none refused. Peak 22.6 GB,
      # and three minutes to load. The model itself goes to 262k, which does not
      # fit here.
      "qwen3.5-9b" = {
        label = "Qwen3.5-9B";
        summary = "vLLM. Images, up to 128k context, up to 32 at once.";
        engine = "vllm";
        # The digest nardol and the A4000 run.
        image = "vllm/vllm-openai@sha256:5f5e535216848d0c52159c8c13a0af04be5f6fe1a84e79914300610796f76d40";
        model = "Qwen/Qwen3.5-9B";
        modelId = "qwen3.5-9b";
        maxModelLen = 131072;
        # Ampere has no FP8 hardware: see hosts/nixos/edoras/inference.nix.
        env = [ "VLLM_DISABLED_KERNELS=CutlassFP8ScaledMMLinearKernel" ];
        extraArgs = [
          "--quantization"
          "fp8"
          "--kv-cache-dtype"
          "auto"
          "--gpu-memory-utilization"
          "0.90"
          "--max-num-seqs"
          "32"
          "--max-num-batched-tokens"
          "8192"
          "--enable-prefix-caching"
          "--reasoning-parser"
          "qwen3"
          "--enable-auto-tool-choice"
          "--tool-call-parser"
          "qwen3_xml"
          "--default-chat-template-kwargs"
          ''{"enable_thinking": false}''
          "--limit-mm-per-prompt"
          ''{"image":16,"video":0}''
          "--mm-processor-kwargs"
          ''{"max_pixels":1048576}''
          "--speculative-config"
          ''{"method":"qwen3_next_mtp","num_speculative_tokens":2}''
          "--override-generation-config"
          ''{"temperature":0.7,"top_p":0.8,"top_k":20,"min_p":0.0}''
        ];
      };
    };
  };

  # Pin Collector's sheet reader. The unit and its settings are
  # hosts/nixos/edoras/inference.nix, and this file changes neither.
  edoras-a4000 = {
    port = 8000;
    default = "qwen3.5-9b-fp8-batch";
    note = "Pin Collector reads sheets with this model";
    models."qwen3.5-9b-fp8-batch" = {
      label = "Qwen3.5-9B FP8 (many short requests)";
      summary = "Pin Collector's sheet reader: images up to 4 MP, four at once.";
    };
  };

  # Dungeon Scriber has first call on this one. Its models are
  # lib/inference-profiles.nix, switched with nardol-model.
  nardol-4090 = {
    train = true;
    models = { };
  };

  erelas-3090 = {
    train = true;
    # While training only. At the card's own 280 W its memory reached 94 C within
    # a minute of training (2026-12-31); edoras's peaked at 88 C at 250 W.
    trainWatts = 250;
    port = 8080;
    default = "qwen4-35b-a3b-vision";
    models = {
      # The settings of `vlm-arm`, the container started by hand that this
      # replaces (2026-12-31), except its spare cache volumes. Four requests
      # share the card; the experts and the n-gram table stay in RAM (~58 GB).
      "qwen4-35b-a3b-vision" = {
        label = "Qwen4 35B with images and video (uncensored)";
        summary = "Small cut on NInfer. Images and video, 32k context, four at once.";
        engine = "ninfer";
        image = "ghcr.io/iamwavecut/ninfer-all@sha256:77d0db02b12750d80f03bbaf05ca45151d20eb4d616977a37e8142fdd6348c92";
        modelId = "qwen4-35b-a3b";
        ninferFile = "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-Uncensored-ninfer-v3.ninfer";
        kvType = "int8";
        maxModelLen = 32768;
        defaultMaxTokens = 1024;
        extraArgs = [
          "--vision-max-merged"
          "8192"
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
          "--vision-adaptive-video"
          "--max-request-mib"
          "1024"
          "--max-concurrency"
          "4"
        ];
      };

      # Not uncensored: no such file exists in a format Seppia reads yet.
      "qwen4-35b-a3b-fast" = {
        label = "Qwen4 35B text only (fastest)";
        summary = "Seppia. No images, 262k context, one at a time. The official model, not uncensored.";
        engine = "seppia";
        # v0.8.7, built from pkgs/seppia-image on erelas.
        image = "sha256:5d5c079a9f4c586eb4ebfef1981deb925e2a94c9f64a735ffc78869302effdc2";
        modelId = "qwen4-35b-a3b";
        ggufFile = "seppia/Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf";
        drafterDir = "seppia/Qwen4-35B-A3B-dflash2";
        kvType = "int8";
        maxModelLen = 262144;
        extraArgs = [
          "--vision"
          "off"
          "--ple-io"
          "ram"
          "--max-batch"
          "1"
        ];
      };
    };
  };
}
