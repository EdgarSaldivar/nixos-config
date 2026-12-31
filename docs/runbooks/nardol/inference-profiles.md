# Inference profiles on nardol

A profile is a model plus the engine that serves it: ik-llama, vLLM, mainline
llama.cpp, nInfer, or QEngine. Profiles are data in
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

## Qwen3.5-9B for many short requests

`qwen3.5-9b-fp8-batch` serves the official Qwen3.5-9B with vision, quantized to FP8 at load: 32
requests at once, 16k each, prefix caching on. It was measured on 2026-11-11 for PinCollector's
release-sheet reading and Suggest details reader. It answers about 400 lookups a minute (16 at
once, p95 2.3 s). Sheet accuracy is 683 of 693 fields, with every miss flagged. edoras serves
the same profile on its A4000. Switching is the owner's call:

```sh
sudo nardol-model switch qwen3.5-9b-fp8-batch
sudo nardol-model switch muse-glimmer-1.5-30b-uncensored     # back
```

Its checkpoint must be in the Hugging Face cache first (`hf download Qwen/Qwen3.5-9B`, done for
the benchmark). Prefix caching is on against the module default, so watch for garbled answers,
the symptom in the open hybrid-model reports. The numbers and the reasoning are beside the
profile in [`lib/inference-profiles.nix`](../../../lib/inference-profiles.nix).

## Model files

The weights live on the host and are not in git.

| engine | location | fetch |
|---|---|---|
| ik-llama, llama-cpp | `/srv/inference/gguf/` | `hf download <repo> <file> --local-dir ...` |
| vLLM | Hugging Face cache under `/srv/inference/hub/` | `hf download <repo>` |
| nInfer | `/srv/inference/gguf/` | the pinned file download below |
| QEngine | a folder each for model and drafter in `/srv/inference/gguf/` | the pinned download below |

The launcher runs vLLM with `HF_HUB_OFFLINE=1`, so a missing checkpoint fails
at start instead of downloading. The `hf` CLI is in the pinned vLLM image:

```sh
sudo docker run --rm -v /srv/inference:/root/.cache/huggingface \
  --entrypoint hf vllm/vllm-openai@sha256:<pinned digest> download <repo>
```

## When a profile will not start

A profile can name a `fallback`. After two failed starts in a row the unit serves that
profile instead, under the same model ID. Muse on QEngine falls back to Muse on NInfer.
Missing model files count as a failed start. A start skipped during a game does not count.
The fallback keeps serving until the unit is stopped cleanly (a game, a deploy) or the
profile is chosen again. `nardol-model switch` reports a fallback as a failed switch.

```sh
cat /run/nardol-inference/serving        # fallback=1 when a fallback is serving
journalctl -u docker-ikllama -n 100      # why the first choice failed
sudo nardol-model switch muse-glimmer-1.5-30b-uncensored
```

## Muse Glimmer and Qwen4

Select one profile in Amon Dîn’s **Model** menu. Each accepts a 262144-token
window including the reply and defaults to 32768 output tokens. If the full
output budget is reserved, both profiles support 229376 prompt tokens,
including chat templates.

| Profile | OpenAI model ID | Requests | Cache |
|---|---|---:|---|
| `muse-glimmer-1.5-30b-uncensored` (QEngine, the default) | `muse-glimmer-1.5` | 16 | one pool, fills free memory |
| `muse-glimmer-1.5-30b-uncensored-ninfer` (its fallback) | `muse-glimmer-1.5` | 4 | sk4v4, automatic capacity |
| `qwen4-35b-a3b` | `qwen4-35b-a3b` | 1 | int8 |

All three accept images. QEngine sets no default output limit: a request that names none
can run to the end of the window. Its metrics page is not published. Its journal can
quote a few dozen tokens of a reply that a client sent back changed.

The NInfer profiles enable vision with overlay residency. Qwen4 uses WaveCut’s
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

QEngine reads a model folder and a drafter folder. `SHA256SUMS` in the model repository
covers its files. This needs about 17 GB:

```sh
set -eu
fetch_folder() { # repository, revision, folder under /srv/inference/gguf
  sudo docker run --rm -v /srv/inference:/srv/inference --entrypoint hf \
    vllm/vllm-openai@sha256:<pinned digest> download "$1" --revision "$2" \
    --local-dir "/srv/inference/gguf/$3"
}
fetch_folder chibifire/Muse-Glimmer-1.5-30B-Uncensored-Heretic-INT4-QEngine \
  6e157512eabd07998e56eb4fd71d7d9635f4e2b5 muse-glimmer-1.5-30b-uncensored-int4
fetch_folder meta-models/Muse-Glimmer-1.5-30B-INT4-assistant \
  1966a87abdb368b106ae19d1382667ecf6d0b928 muse-glimmer-1.5-30b-int4-assistant
cd /
sudo sha256sum -c - <<'SUMS'
3b7e60e562f010c5aa464db772ee2b3d1fc57d40bfe6f0cbfe50651d61b46667  /srv/inference/gguf/muse-glimmer-1.5-30b-uncensored-int4/model-00001-of-00004.safetensors
9c2456ba0045418c615f36cb0ee0bc1f7ede24c35d6e75601d57dab285e9bc29  /srv/inference/gguf/muse-glimmer-1.5-30b-uncensored-int4/model-00002-of-00004.safetensors
d84658f2c24006cfdabe8073a9f1356c00e8de4119718e431c302aa14c8b6836  /srv/inference/gguf/muse-glimmer-1.5-30b-uncensored-int4/model-00003-of-00004.safetensors
6508c18bc571cbda27c20d9108741641b9ac0cf4bc180efc1cf032512650acd5  /srv/inference/gguf/muse-glimmer-1.5-30b-uncensored-int4/model-00004-of-00004.safetensors
c9dbee66967b58f31a7c27f723c3760da3526ccd0427578e8905b0abb0031c4d  /srv/inference/gguf/muse-glimmer-1.5-30b-uncensored-int4/tokenizer.json
65247c973f2469b9766c89d3792a57f58977aef0231b0509dab86810ba5d962e  /srv/inference/gguf/muse-glimmer-1.5-30b-int4-assistant/model.safetensors
SUMS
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

## Sampling and thinking

`qwen3.5-9b-fp8-batch` and tried GGUF models serve Qwen's non-thinking sampling preset
unless a request sends its own values. Those servers keep thinking off because Home
Assistant cannot turn it off per request. Coding clients should turn it on per request with
`chat_template_kwargs: {"enable_thinking": true}` and Qwen's thinking preset
(temperature 1.0, top_p 0.95, top_k 20). The reasons and the measurements are
on `ikSampling` in `inference.nix`.

## Add a profile

1. Download the files as described in [Model files](#model-files).
2. Add an entry to `lib/inference-profiles.nix`. Set only the fields its
   engine uses. `nix flake check` rejects:
   - a field that belongs to another engine,
   - a profile without `maxModelLen`,
   - a vLLM profile without `model`, or a GGUF profile without `ggufFile`,
   - a `fallback` on the same engine, or with another model ID or window.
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
