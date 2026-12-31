# Seppia (https://github.com/sfumato-ai/seppia), as one file. It reads GGUF.
# See qengine.nix for the shape every engine file has.
#
# The fastest engine measured for Qwen4 35B (2026-12-31, text only):
#
#   erelas's 3090 at 280 W   Seppia, UD-IQ4_XS   NInfer, uncensored IQ3_XXS
#   prose / code / JSON      201 / 346 / 393     171 / 279 / 301 tok/s
#   reading a long prompt    9.7k                6.0k tok/s
#   four at once             469                 275 tok/s
#
# ⚠️ The two columns are different files of the model, so this compares the two
# choices on that card, not the engines alone.
#
# ⚠️ Beta software, and BUSL-1.1 rather than open source: free to use below $1M
# in yearly finances. It publishes programs, not images, so the image is built
# on the host (pkgs/seppia-image) and pinned by its ID.
{
  required = [
    "image"
    "modelId"
    "ggufFile"
    "drafterDir"
    "kvType"
  ];

  containerArgs =
    { publish, modelRoot }:
    p:
    [
      "--ulimit"
      "memlock=-1"
      "-p"
      "${publish}:8080"
      "-v"
      "${modelRoot}:/models:ro"
      p.image
      "serve"
      "/models/${p.ggufFile}"
      "--drafter"
      "hybrid"
      "--drafter-path"
      "/models/${p.drafterDir}"
      "--model-id"
      p.modelId
      "--quant"
      "kv=${p.kvType}"
      "--ctx"
      (toString p.maxModelLen)
      # Conversations are not written to disk.
      "--kv-disk"
      "off"
      "--host"
      "0.0.0.0"
      "--port"
      "8080"
    ]
    ++ p.extraArgs;
}
