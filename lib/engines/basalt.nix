# Basalt-Ada (https://github.com/KurrynDev13/Basalt-Ada), the RTX 40 build of
# Basalt, as one file. It reads its own .basalt packs. See qengine.nix for the
# shape every engine file has.
#
# Chosen for Qwen4 35B with video on nardol's 4090 at 320 W, 2026-12-31, 262k
# context, uncensored files of the same model:
#
#                          Basalt-Ada, NVFP4    NInfer, IQ3_XXS
#   prose / code / JSON    287 / 510 / 630      241 / 374 / 419 tok/s
#   reading a long prompt  20k                  13k tok/s
#   12 s clip, first word  2.0 s                2.3 s
#
# ⚠️ Different files of the model, so this compares the choices, not the engines
# alone.
#
# It publishes programs, not images, so the image is built on the host
# (pkgs/basalt-image) and pinned by its ID.
{
  required = [
    "image"
    "modelId"
    "basaltFile"
    "kvType"
  ];

  containerArgs =
    { publish, modelRoot }:
    p:
    [
      "--ulimit"
      "memlock=-1"
      "--cap-drop"
      "ALL"
      "--security-opt"
      "no-new-privileges"
      "-p"
      "${publish}:8080"
      "-v"
      "${modelRoot}:/models:ro"
      p.image
      "serve"
      "/models/${p.basaltFile}"
      "--alias"
      p.modelId
      "--kv"
      p.kvType
      "--max-context"
      (toString p.maxModelLen)
      "--host"
      "0.0.0.0"
      "--port"
      "8080"
      # It answers only to `localhost` by default; the menu, OpenCode and the
      # gateway use the host's name.
      "--allowed-host"
      "*"
      # Its health check answers "ok" while the model still loads unless told not
      # to, and the menu and the wake gateway take that for ready.
      "--health-loading"
      "503"
    ]
    ++ p.extraArgs;
}
