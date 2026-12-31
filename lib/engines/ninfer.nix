# NInfer-all (WaveCut's build of NInfer), as one file. It reads .ninfer
# checkpoints. See qengine.nix for the shape every engine file has.
{
  required = [
    "image"
    "modelId"
    "ninferFile"
    "kvType"
  ];

  # publish is docker's host side of the port: "8000", or "127.0.0.1:8080".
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
      "/models/${p.ninferFile}"
      "--model-id"
      p.modelId
      "--max-context"
      (toString p.maxModelLen)
      "--kv-dtype"
      p.kvType
      "--host"
      "0.0.0.0"
      "--port"
      "8080"
      "--default-max-tokens"
      (toString (p.defaultMaxTokens or 32768))
    ]
    ++ p.extraArgs;
}
