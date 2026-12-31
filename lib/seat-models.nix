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
# Fields of a model: label, summary, engine (a file in lib/engines), maxModelLen, extraArgs,
# and what that engine's file lists as required. Paths are relative to the
# host's fleet.gpuServe.modelRoot.
{
  # Pin Collector has first call on this card (owner, 2026-11-29).
  edoras-3090 = {
    train = true;
    models = { };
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
        label = "Qwen4 35B with images (uncensored)";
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
