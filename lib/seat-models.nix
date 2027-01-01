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
# lists just that model's label, summary and `shownEngine` (for the menu), to be
# stopped and brought back. Naming no `engine` is what marks it.
#
# Fields of a model: label, summary, `can` (of "images", "video" and "tools"), engine (a file in lib/engines), maxModelLen, extraArgs,
# and what that engine's file lists as required. Paths are relative to the
# host's fleet.gpuServe.modelRoot. `ramLimit` (GB) caps the host RAM a model may take.
{
  # Pin Collector has first call on this card (owner, 2026-11-29).
  edoras-3090 = {
    train = true;
    port = 8010;
    default = "free";
    models = {
      # ⛔ THIS HOST HAS 31 GB OF RAM AND NO SWAP, and Pin Collector's model needs
      # its share at all times. Every model here has a `ramLimit`, and the two on
      # QEngine keep the RAM settings they were measured with, next to that model.
      #
      # Measured on this card at 250 W, 2026-12-31, without touching that model:
      # 99 / 213 / 239 tok/s for prose, code and JSON, 267 with four at once, a
      # 12-second clip in 5 s and a minute in 22 s, a 249k-token prompt in 149 s.
      # Peak 23.9 GB on the card.
      "muse-glimmer-1.5-30b-uncensored" = {
        label = "Coding + video: Muse 30B";
        summary = "Uncensored. Images and video, 262k context, up to 16 at once from one shared pool.";
        can = [
          "images"
          "video"
          "tools"
        ];
        engine = "qengine";
        # 2.7.3
        image = "ghcr.io/bpx03/qengine@sha256:74eb84c2baf362848938cc76526f76a0985bcae684f89dd969f189b8ca33719a";
        modelId = "muse-glimmer-1.5";
        modelDir = "gguf/muse-glimmer-1.5-30b-uncensored-int4";
        draftDir = "gguf/muse-glimmer-1.5-30b-int4-assistant";
        maxModelLen = 262144;
        idleRam = 2;
        freeRam = 5;
        ramLimit = 19;
        extraArgs = [ ];
      };

      # Measured the same way: about 150 / 258 / 235 tok/s on text it has not seen,
      # 314 with four at once, a 252k-token prompt in 39 s. Peak 24.0 GB on the card.
      # ⚠️ REPEATING A PROMPT FLATTERS IT (225 / 460 / 465). Its 21 GB n-gram table
      # does not fit in this host's RAM, so new text reads rows from disk. Loading
      # the table first gained only 12-16%; a higher `ramLimit` gained nothing.
      "qwen4-35b-a3b-fast" = {
        label = "Coding: Qwen4 35B (fastest)";
        summary = "The official model, not uncensored. Images but no video, 262k context, up to 4 at once from one shared pool.";
        can = [
          "images"
          "tools"
        ];
        engine = "qengine";
        # 2.7.3-vision
        image = "ghcr.io/bpx03/qengine@sha256:63267e63ef406d1bf6c740f025c95ad47e8231f08b96994133eb7ed83ba06db4";
        modelId = "qwen4-35b-a3b";
        modelDir = "gguf/qwen4-35b-a3b-kf4";
        draftDir = "gguf/qwen4-35b-a3b-dflash2";
        draftOption = "--drafts";
        maxModelLen = 262144;
        idleRam = 2;
        freeRam = 5;
        ramLimit = 19;
        extraArgs = [
          "--max-seqs"
          "4"
          "--vision"
          "1"
        ];
      };

      # The A4000's model, already on the host's disk. Measured on this card at
      # 250 W, 2026-12-31: room for 234,168 tokens over all requests; a 126,437
      # token prompt recalled facts from its start, middle and end in 60 s; 32
      # requests at once filled the cache to 98.7% with none refused. Peak 22.6 GB,
      # and three minutes to load. The model itself goes to 262k, which does not
      # fit here.
      "qwen3.5-9b" = {
        label = "Many small jobs: Qwen3.5-9B";
        summary = "Images but no video, up to 128k context, up to 32 at once from one shared pool.";
        can = [
          "images"
          "tools"
        ];
        engine = "vllm";
        # The digest nardol and the A4000 run.
        image = "vllm/vllm-openai@sha256:5f5e535216848d0c52159c8c13a0af04be5f6fe1a84e79914300610796f76d40";
        model = "Qwen/Qwen3.5-9B";
        modelId = "qwen3.5-9b";
        maxModelLen = 131072;
        ramLimit = 19;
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
      label = "Pin Collector: Qwen3.5-9B";
      summary = "Reads its sheets. Images up to 4 MP but no video, 16k context, 4 at once.";
      can = [
        "images"
        "tools"
      ];
      shownEngine = "vllm";
      modelId = "default";
      maxModelLen = 16384;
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
      # One request at a time, for one video stream at full speed, since
      # 2026-12-31; it was four at once with 32k each. The experts and the n-gram
      # table stay in RAM (~50 GB). Measured with 262k: 160 / 258 / 290 tok/s for
      # prose, code and JSON, the same as with 131k; peak 19.8 GB. A 12-second clip
      # answers in 3.7 s and a minute in 19 s, because the larger window keeps
      # more detail (53k tokens; at 32k it was cut to 25k and took 10 s).
      "qwen4-35b-a3b-vision" = {
        label = "Video: Qwen4 35B";
        summary = "Uncensored. Images and video, 262k context, one at a time.";
        can = [
          "images"
          "video"
          "tools"
        ];
        engine = "ninfer";
        image = "ghcr.io/iamwavecut/ninfer-all@sha256:77d0db02b12750d80f03bbaf05ca45151d20eb4d616977a37e8142fdd6348c92";
        modelId = "qwen4-35b-a3b";
        ninferFile = "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-Uncensored-ninfer-v3.ninfer";
        kvType = "int8";
        maxModelLen = 262144;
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
          "1"
        ];
      };

      # The same model and settings as nardol's (lib/inference-profiles.nix),
      # measured on this card: lib/engines/qengine.nix. Seppia served it before.
      "qwen4-35b-a3b-fast" = {
        label = "Coding: Qwen4 35B (fastest)";
        summary = "The official model, not uncensored. Images but no video, 262k context, up to 4 at once from one shared pool.";
        can = [
          "images"
          "tools"
        ];
        engine = "qengine";
        # 2.7.3-vision
        image = "ghcr.io/bpx03/qengine@sha256:63267e63ef406d1bf6c740f025c95ad47e8231f08b96994133eb7ed83ba06db4";
        modelId = "qwen4-35b-a3b";
        modelDir = "qwen4-35b-a3b-kf4";
        draftDir = "seppia/Qwen4-35B-A3B-dflash2";
        draftOption = "--drafts";
        idleRam = 16;
        maxModelLen = 262144;
        extraArgs = [
          "--max-seqs"
          "4"
          "--vision"
          "1"
        ];
      };

      # Measured on this card: 127 / 279 / 332 tok/s for prose, code and JSON,
      # 376 with four at once, a 12-second clip in 4.1 s, peak 23.9 GB.
      "muse-glimmer-1.5-30b-uncensored" = {
        label = "Coding + video: Muse 30B";
        summary = "Uncensored. Images and video, 262k context, up to 16 at once from one shared pool.";
        can = [
          "images"
          "video"
          "tools"
        ];
        engine = "qengine";
        # 2.7.3
        image = "ghcr.io/bpx03/qengine@sha256:74eb84c2baf362848938cc76526f76a0985bcae684f89dd969f189b8ca33719a";
        modelId = "muse-glimmer-1.5";
        modelDir = "muse-glimmer-1.5-30b-uncensored-int4";
        draftDir = "muse-glimmer-1.5-30b-int4-assistant";
        maxModelLen = 262144;
        # ⛔ TWO OF THIS CARD'S 82 CORES ARE OFF (pkgs/skipcore), and this model's
        # code waits for all of them at once: without this it hangs for ten
        # seconds and the driver resets it (Xid 43, 2026-12-31).
        env = [ "GLIMMER_TEST_SMS=80" ];
        extraArgs = [ ];
      };
    };
  };
}
