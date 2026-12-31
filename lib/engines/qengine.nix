# QEngine (https://github.com/bpx03/QEngine), as one file: everything nardol's
# launcher and the contract check need to know about this engine is here, so
# replacing or dropping it touches this file and its profile entries only.
#
# It reads a safetensors folder in Meta's packed INT4 layout, not a GGUF or a
# .ninfer file. Chosen for Muse on 2026-12-31 by measurement on nardol's 4090 at
# 320 W, 262k context, low effort, the same uncensored-class weights and prompts:
#
#                         QEngine 2.7.3    NInfer-all
#   prose / code / JSON   147 / 323 / 393  89 / 195 / 221 tok/s
#   reading a long prompt 7.0k             2.5k tok/s
#   four at once          462              253 tok/s
#   peak VRAM             23,815 MiB: its conversation pool fills what is free
#
# Both passed the same three small coding-agent tasks and two video questions,
# which were too easy to rank the two on quality.
{
  # Profile fields this engine cannot start without.
  required = [
    "image"
    "modelId"
    "modelDir"
    "draftDir"
  ];

  # `docker run` arguments after the ones every engine shares. modelRoot is the
  # host folder that holds modelDir and draftDir; publish is docker's host side
  # of the port, "8000" or "127.0.0.1:8080".
  containerArgs =
    { publish, modelRoot }:
    p:
    [
      "--ulimit"
      "memlock=-1"
      "--shm-size"
      "2g"
      "--cap-drop"
      "ALL"
      "--security-opt"
      "no-new-privileges"
      # Its metrics page (9393) is deliberately not published.
      "-p"
      "${publish}:8080"
      "-v"
      "${modelRoot}:/models:ro"
      "-e"
      "QE_MODEL=/models/${p.modelDir}"
      # ⛔ NO CONVERSATION TEXT ON DISK. The diagnostics log dumps whole replies
      # that a client sent back changed. ⚠️ Its one-line notes still reach the
      # journal and can quote about 36 tokens of such a reply; no option stops that.
      "-e"
      "QE_DIAG_LOG="
      "-e"
      "QE_LOG_FILE=0"
      p.image
      # ⛔ NAMED, NOT LEFT TO THE "<model>-assistant" DEFAULT: a named drafter
      # that is missing stops the start, so the fallback profile serves. An
      # unnamed one could go missing and only cost speed.
      "--assistant"
      "/models/${p.draftDir}"
      "--served-name"
      p.modelId
      "--max-ctx"
      (toString p.maxModelLen)
      # Conversations waiting for their next message are kept in host RAM. The
      # default is 35% of it (47 GB on nardol), which other work here needs.
      "--idle-ram"
      "32"
      "--free-ram"
      "16"
    ]
    ++ p.extraArgs;
}
