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
#
# It also serves Qwen4 35B (bpx03's KF4 conversion of the official model), chosen
# for coding the same day, 262k context, against Seppia with the UD-IQ4_XS file:
#
#                         nardol 4090, 320 W    erelas 3090, 280 W
#                         QEngine    Seppia     QEngine    Seppia
#   prose                 329        323        266        255 tok/s
#   code                  622        606        495        417 tok/s
#   JSON                  634        490        500        413 tok/s
#   four at once          707        614        579        429 tok/s
#   reading a long prompt 17k        18k        9.1k       9.7k tok/s
#
# ⚠️ Different files of the model, so this compares the choices, not the engines
# alone. Qwen4 with images needs the `-vision` image and `--vision 1`; it takes no
# video on this engine. Muse takes images and video in the plain image.
let
  # nardol's profiles name every field, with null for the ones left out.
  orElse = d: v: if v == null then d else v;
in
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
    ]
    ++ builtins.concatMap (e: [
      "-e"
      e
    ]) (orElse [ ] (p.env or null))
    ++ [
      p.image
      # ⛔ NAMED, NOT LEFT TO THE "<model>-assistant" DEFAULT: a named drafter
      # that is missing stops the start, which the menu shows as failed. An
      # unnamed one could go missing and only cost speed. Muse's is given with
      # `--assistant`, Qwen4's with `--drafts`.
      (orElse "--assistant" (p.draftOption or null))
      "/models/${p.draftDir}"
      "--served-name"
      p.modelId
      "--max-ctx"
      (toString p.maxModelLen)
      # Conversations waiting for their next message are kept in host RAM. The
      # default is 35% of it (47 GB on nardol), which other work here needs.
      "--idle-ram"
      (toString (orElse 32 (p.idleRam or null)))
      # What the engine leaves to the rest of the host.
      "--free-ram"
      (toString (orElse 16 (p.freeRam or null)))
    ]
    ++ p.extraArgs;
}
