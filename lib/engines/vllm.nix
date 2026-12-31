# vLLM, as one file, for the cards in lib/seat-models.nix. It reads a safetensors
# model from a Hugging Face cache. See qengine.nix for the shape every engine
# file has. nardol's and edoras's older vLLM units render their arguments with
# lib/inference-engine.nix instead.
{
  required = [
    "image"
    "model"
    "modelId"
  ];

  # publish is docker's host side of the port; modelRoot is the folder that
  # holds the cache's `hub`.
  containerArgs =
    { publish, modelRoot }:
    p:
    [
      "-p"
      "${publish}:8080"
      "--ipc=host" # its workers share memory
      "-v"
      "${modelRoot}:/root/.cache/huggingface:ro"
      # A missing model fails at once instead of becoming a download.
      "-e"
      "HF_HUB_OFFLINE=1"
    ]
    ++ builtins.concatMap (e: [
      "-e"
      e
    ]) (p.env or [ ])
    ++ [
      p.image
      "--model"
      p.model
      # Its own name, and the one the older vLLM units answer to.
      "--served-model-name"
      p.modelId
      "default"
      "--port"
      "8080"
      "--max-model-len"
      (toString p.maxModelLen)
    ]
    ++ p.extraArgs;
}
