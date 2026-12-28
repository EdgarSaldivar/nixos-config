# Inference profiles on nardol

A profile is a model plus the engine that serves it: ik-llama, vLLM, mainline
llama.cpp, or nInfer. Profiles are data in
[`lib/inference-profiles.nix`](../../../lib/inference-profiles.nix), and the
measured reasons behind each one are written next to it there. Every profile
runs in the same unit, `docker-ikllama.service`. The unit's launcher reads the
selected profile when it starts, and the name stays `ikllama` whichever engine
is behind it. The launcher, and why the name is frozen, are in
[`inference.nix`](../../../hosts/nixos/nardol/inference.nix).
[`nardol-inference-contract.nix`](../../../checks/nardol-inference-contract.nix)
enforces the profile rules.

## Switch profile

From the Amon Dîn menu on the Mac, or on nardol:

```sh
nardol-model list                    # * marks the selected profile
sudo nardol-model switch <profile>   # restarts the unit; waits up to 900 s for /health
```

The switch restarts the unit even when the new profile uses another engine.
It refuses to restart during a live game. It records the choice instead, and
the new profile starts when gaming ends. vLLM takes about 2.5 minutes to answer
`/health`; ik-llama takes under a minute.

`nardol-gaming.target` remains the explicit play choice after Moonlight exits.
Activation and ordinary inference restarts skip the model while that target or
its GPU handover is active; they do not end play. `sudo nardol-model serve` is
the explicit override: it stops gaming mode, releases the claim, and waits for
the selected model to answer. `sudo systemctl stop nardol-gaming.target` also
ends gaming mode and lets the restore helper start inference.

Confirm what the server is running, not what the menu says:

```sh
journalctl -u docker-ikllama -n 50 | grep 'inference: serving profile'
curl -s localhost:8000/health
```

## GLM batch and single

Keep `glm-4.6v-flash` for batch work; its saved selection carries over. Select
`glm-4.6v-flash-single` for one request with a larger vision budget, then switch back to
`glm-4.6v-flash` for batch work:

```sh
sudo nardol-model switch glm-4.6v-flash-single
sudo nardol-model switch glm-4.6v-flash
```

The batch profile is configured for three requests at a 140000-token window;
the single profile allows one at the same window with more visual detail. Each
limit includes input, image or video tokens, and the reply. Only one profile is
served at a time. Batch reserves 8.125 GiB of GPU memory for KV cache, an upper
capacity of 425984 tokens (enough for three full windows), and enables PyTorch
expandable segments. Single retains its measured 0.95 GPU utilization budget
and allocator behavior. Measurements and memory limits are recorded beside the profiles in
[`lib/inference-profiles.nix`](../../../lib/inference-profiles.nix).

An earlier Batch run at 0.95 passed three concurrent 135756-token prompts with
16 one-megapixel images each. Later mixed image batches ran out of memory.
Startup profiling used one video item. When changing the memory budget, test
repeated mixed image batches alongside near-full text windows, monitor peak
VRAM use, and inspect the service journal for allocator OOMs before relying
on the three-request capacity. Include differently sized images arriving
together, rather than only repeating one image size.

Both windows exceed the checkpoint's native 131072-token context and explicitly
enable the engine's long-context override. Treat that extrapolation as
experimental. For a fair batch/single comparison, send the same source images
or videos without resizing or re-encoding them differently for either profile.
The single profile's larger pixel budget preserves more detail, especially
in long clips and high-resolution still images.

## Qwen3.5-9B for many short requests

`qwen3.5-9b-fp8-batch` serves the official Qwen3.5-9B with vision, quantized to FP8 at load: 32
requests at once, 16k each, prefix caching on. It was measured on 2026-11-11 for PinCollector's
release-sheet reading and Suggest details reader. It answers about 400 lookups a minute (16 at
once, p95 2.3 s), against one at a time on the 27B. Sheet accuracy is 683 of 693 fields, with
every miss flagged, against the 27B's 693. Switching is the owner's call:

```sh
sudo nardol-model switch qwen3.5-9b-fp8-batch
sudo nardol-model switch qwen3.8-27b-heretic     # back
```

Its checkpoint must be in the Hugging Face cache first (`hf download Qwen/Qwen3.5-9B`, done for
the benchmark). Prefix caching is on against the module default, so watch for garbled answers,
the symptom in the open hybrid-model reports. The numbers and the reasoning are beside the
profile in [`lib/inference-profiles.nix`](../../../lib/inference-profiles.nix).

## Model files

The weights live on the host and are not in git.

| engine | location | fetch |
|---|---|---|
| ik-llama, llama-cpp | `/srv/inference/gguf/` (vision files in `vision/`) | `hf download <repo> <file> --local-dir ...` |
| vLLM | Hugging Face cache under `/srv/inference/hub/` | `hf download <repo>` |
| nInfer | `/srv/inference/gguf/` | the pinned file download below |

The launcher runs vLLM with `HF_HUB_OFFLINE=1`, so a missing checkpoint fails
at start instead of downloading. The `hf` CLI is in the pinned vLLM image:

```sh
sudo docker run --rm -v /srv/inference:/root/.cache/huggingface \
  --entrypoint hf vllm/vllm-openai@sha256:<pinned digest> download <repo>
```

## Muse Glimmer and Qwen4 on NInfer-all

Select one profile in Amon Dîn’s **Model** menu. Each accepts a 262144-token
window including the reply and defaults to 32768 output tokens. If the full
output budget is reserved, both profiles support 229376 prompt tokens,
including chat templates.

| Profile | OpenAI model ID | Requests | Cache |
|---|---|---:|---|
| `muse-glimmer-1.5-30b-uncensored` | `muse-glimmer-1.5` | 4 | sk4v4, automatic capacity |
| `qwen4-35b-a3b` | `qwen4-35b-a3b` | 1 | int8 |

Both profiles enable vision with overlay residency. Qwen4 uses WaveCut’s
uncensored DealignAI Q4_K_M checkpoint (22.31 GiB) with three MTP draft tokens.
Allow about 18 GiB of host RAM for routed experts and 38.15 GiB for the BF16
n-gram table, plus the engine’s working memory. NInfer caches frequently used
experts on the GPU, as recommended for 24 GB cards in the
[model card](https://huggingface.co/WaveCut/Qwen4-35B-A3B-Uncensored-DealignAI-Q4_K_M-NInfer-all).

On nardol, stage each missing file and verify its SHA-256 before the container
reads it under `/models`. The three files together need about 78.4 GiB.

```sh
set -eu
download_ninfer_file() {
  dest=/srv/inference/gguf/$3
  if ! sudo test -f "$dest"; then
    sudo curl -fL -C - -o "$dest.part" "https://huggingface.co/WaveCut/$1/resolve/$2/$3"
    printf '%s  %s\n' "$4" "$dest.part" | sudo sha256sum -c - || return 1
    sudo mv "$dest.part" "$dest"
  else
    printf '%s  %s\n' "$4" "$dest" | sudo sha256sum -c -
  fi
}
download_ninfer_file Muse-Glimmer-1.5-30B-Uncensored-NVFP4-NInfer-all \
  1597a638e32b4bdcc05945ce9aede96f578dbbf2 \
  Muse-Glimmer-1.5-30B-Uncensored-NVFP4-ninferall-v4.ninfer \
  6bebf193df6808a0d0d500f57deab196e4d1cd323c0e10bf76e2d8201deb934d
download_ninfer_file Qwen4-35B-A3B-Uncensored-DealignAI-Q4_K_M-NInfer-all \
  927c87af3f045215dc034ad470ec999088cb493c \
  Qwen4-35B-A3B-Uncensored-DealignAI-Q4_K_M-ninferall-v4.ninfer \
  93fc29af788c2e33fa3775e3bd52579a5576ebdc8a8f376bb684a97af8761bdc
download_ninfer_file Qwen4-35B-A3B-ngram-table-NInfer-all \
  4e81eccacbc8ce049b043784fd1207049b78e394 \
  Qwen4-35B-A3B-ngram-table-BF16-ninfer-v3.ninfer \
  2dae82829102881527d4f8401146638d121c784cdbd622dd7661d9a6ae3d5c7b
```

To test Qwen4 on nardol, switch profiles and check the advertised ID before
sending a chat request. For Muse use its profile and model ID from the table.

```sh
sudo nardol-model switch qwen4-35b-a3b
curl -fsS http://localhost:8000/health
curl -fsS http://localhost:8000/v1/models
curl -fsS http://localhost:8000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"qwen4-35b-a3b","messages":[{"role":"user","content":"Reply with OK"}],"max_tokens":128}'
```

In each Nardol entry in OpenCode’s JSONC, place each marker on the same
line as its value. Keep both numeric limits and their markers together on one
line. With the output marker, switching away from these profiles restores
16384 output tokens or half the new context, whichever is smaller.
Keep the entire input array on one line. Amon Dîn reads
these fields from `/v1/models` when the serving profile changes. For example,

```jsonc
"modelID": "qwen4-35b-a3b", // amon-din:nardol-model
"capabilities": {
  "input": ["text", "image"], // amon-din:nardol-input
  "output": ["text"], "tools": true
},
"limit": {
  "context": 262144, "output": 32768 // amon-din:nardol-context amon-din:nardol-output
}
```

## Patched vLLM image

`qwen3.8-27b-vllm-batch` runs on a local build of the pinned vLLM image with a
two-line patch for quantized token embeddings. The build is in
[`vllm-embedq/Dockerfile`](../../../hosts/nixos/nardol/vllm-embedq/Dockerfile).
The profile pins the build by image ID, so after any rebuild:

```sh
sudo docker build -t vllm-openai:0.30.0-embedq hosts/nixos/nardol/vllm-embedq
sudo docker image inspect vllm-openai:0.30.0-embedq --format '{{.Id}}'
```

Put the printed ID in the profile's `image` field and deploy. If the image is
missing, the switch fails at start. There is no stock-image fallback profile;
to run batch work without the patch, download `RedHatAI/Qwen3.8-27B-INT4` and
add a profile for it (it has no MTP and does about 26 clips/min).

## Sampling and thinking

Every Qwen profile serves Qwen's non-thinking sampling preset unless a request sends
its own values. The server keeps thinking off because Home Assistant cannot
turn it off per request. Coding clients should turn it on per request with
`chat_template_kwargs: {"enable_thinking": true}` and Qwen's thinking preset
(temperature 1.0, top_p 0.95, top_k 20). The reasons and the measurements are
on `ikSampling` in `inference.nix`. GLM-4.6V-Flash takes the sampling from its own
checkpoint config, which already matches its model card.

## Add a profile

1. Download the files as described in [Model files](#model-files).
2. Add an entry to `lib/inference-profiles.nix`. Set only the fields its
   engine uses. `nix flake check` rejects:
   - a field that belongs to another engine,
   - a non-ik profile without `maxModelLen`,
   - a vLLM profile without `model`, or a llama-cpp profile without `ggufFile`.
3. Find the context ceiling by filling the context, not by starting the server.
   A config that starts can still run out of memory at depth, and a vision
   profile can run out on its first multi-image request. Fill to about 97%
   occupancy, then send an image request, before writing a number down.
4. Deploy as AGENTS.md describes, then switch to the profile and confirm the
   journal line above.

## Try a model from Hugging Face

A tried profile serves any Hugging Face model without a commit. It is one JSON
file in `/var/lib/nardol-inference/profiles.d/`, outside git and outside the
flake check, so treat it as an experiment, not as fleet config.

```sh
sudo nardol-model try <org/repo>            # download, add, switch
sudo nardol-model try <org/repo> --file '*Q5_K_M*' --name my-model --no-switch
sudo nardol-model tweak <name> ctx=65536 kv=q4_0 seqs=2
sudo nardol-model forget <name>             # switch away, delete files and profile
sudo nardol-model promote <name>            # print a lib/inference-profiles.nix entry
```

From the Mac: Amon Dîn → Model → **Try a model from Hugging Face…**, and
**Forget a tried model**. Tried models appear under **Tried** while nardol is up.

- **A GGUF repo** runs on ik_llama (`--engine llama-cpp` for an architecture ik
  lacks). The default pick is Q4_K_M, then Q4_K_S, IQ4_XS, Q5_K_M; every shard of
  a split file comes along, and an mmproj (Q8_0 preferred) if the repo has one.
  Files go to `/srv/inference/gguf/user/<name>/`.
- **A safetensors repo** runs on vLLM, FP8 when the checkpoint is unquantized.
  Repos that need `trust_remote_code` (an `auto_map` in `config.json`) are
  refused. Files go to the shared HF cache; `forget` deletes only blobs no other
  model uses.
- Every tried profile starts at 32k context. Nothing has measured its ceiling;
  raise `ctx` with `tweak` and fill the context before relying on it.
- **Gated repos:** accept the terms on huggingface.co, then put a *read* token in
  `/var/lib/nardol-inference/hf-token` (root, mode 0600). It is passed through
  temporary 0600 files, never on a command line.

### When a tried model does not come up

`switch` returns to the default and exits 1. The unit also counts failed starts
per tried profile in `/var/lib/nardol-inference/user-failures/`: after two, the
launcher serves the default instead, and `/status` shows `fallback`. A clean
switch resets the count. Fix it with `tweak` (usually a smaller `ctx` or `gpu`),
then switch again. A model too big for 24 GB fails this way; pick a smaller
quant with `--file`.

To keep a tried model, run `promote`, move its GGUFs out of `gguf/user/`, add the
entry, measure it as [Add a profile](#add-a-profile) says, then `forget` it.

## Before you switch nardol

Check `systemctl is-active nardol-gaming.target` before switching nardol
(AGENTS.md section 1). A deployment can still change Wolf or GPU services
during play. The inference unit's start condition skips a model restart while
gaming owns the GPU; after activation, confirm the gaming target is still
active and inference is inactive when a game was in progress.
After deployment, verify that the retired inference power-cap unit is absent
and the GPU reports its factory power limit:

```sh
systemctl show nardol-inference-powerlimit.service -p LoadState
nvidia-smi --query-gpu=power.limit,power.default_limit --format=csv,noheader
```

Expect `LoadState=not-found` and matching current/default limits. The inference
module no longer changes GPU power limits.

When enabled, the Dungeon Scriber worker takes the GPU whenever inference is
stopped. The host configuration currently disables it until the owner explicitly
re-enables it. If it is enabled again, pause it before running an inference
container by hand; see
[dungeon-scriber-worker.md](dungeon-scriber-worker.md#pause-or-disable).
