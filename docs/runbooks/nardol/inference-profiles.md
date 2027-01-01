# Inference profiles on nardol

A profile is a model plus the engine that serves it: QEngine, Basalt, nInfer,
vLLM, ik-llama or mainline llama.cpp. Profiles are data in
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

`sudo seatctl nardol-4090 free` unloads the model and keeps the card empty, after a
reboot and after a game too, until a model is chosen again
([GPU cards](../../operations/gpu-seats.md#choose-what-a-card-serves)).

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

## Model files

The weights live on the host and are not in git.

| engine | location | fetch |
|---|---|---|
| ik-llama, llama-cpp | `/srv/inference/gguf/` | `hf download <repo> <file> --local-dir ...` |
| vLLM | Hugging Face cache under `/srv/inference/hub/` | `hf download <repo>` |
| Basalt, nInfer | one file in `/srv/inference/gguf/` | the pinned download below |
| QEngine | a folder each for model and drafter in `/srv/inference/gguf/` | the pinned download below |

The launcher runs vLLM with `HF_HUB_OFFLINE=1`, so a missing checkpoint fails
at start instead of downloading. The `hf` CLI is in the pinned vLLM image:

```sh
sudo docker run --rm -v /srv/inference:/root/.cache/huggingface \
  --entrypoint hf vllm/vllm-openai@sha256:<pinned digest> download <repo>
```

## When a profile will not start

The unit tries five times in ten minutes, then stops, and the menu shows the card as failed.
No other model takes its place: pick one, in the menu or here. Missing model files count as a
failed start. A model added with `nardol-model try` is different: after two failed starts the
default serves instead.

```sh
journalctl -u docker-ikllama -n 100         # which profile it started, and why that failed
sudo nardol-model switch qwen4-35b-a3b-fast # also lifts the limit on failed starts
```

## Muse Glimmer and Qwen4

Select one in Amon Dîn’s **Model** menu, named by what it is for. Each accepts a 262144-token
window including the reply.

| Menu name | Profile | OpenAI model ID | Engine | Images | Video | At once |
|---|---|---|---|---|---|---:|
| Coding + video: Muse 30B (the default) | `muse-glimmer-1.5-30b-uncensored` | `muse-glimmer-1.5` | QEngine | yes | yes | 16 |
| Coding: Qwen4 35B (fastest) | `qwen4-35b-a3b-fast` | `qwen4-35b-a3b` | QEngine | yes | no | 4 |
| Video: Qwen4 35B | `qwen4-35b-a3b-vision` | `qwen4-35b-a3b` | Basalt | yes | yes | 1 |

Requests at once share one pool of memory, so 16 or 4 of them cannot all be long. The coding
Qwen4 is the official model; the other two are uncensored. Both Qwen4 profiles keep part of the
model in host RAM: allow 50 GB for coding and 30 GB for video.

QEngine sets no default output limit: a request that names none can run to the end of the
window. Its metrics page is not published. Its journal can quote a few dozen tokens of a reply
that a client sent back changed.

### Get the files

Each comes from a pinned revision and is checked against the checksums Hugging Face publishes
for it. Together they need about 97 GB.

```sh
set -eu
root=/srv/inference/gguf
fetch() { # repository, revision, folder under $root, optional single file
  sudo docker run --rm -v "$root:$root" --entrypoint hf \
    vllm/vllm-openai@sha256:<pinned digest> download "$1" ${4:+"$4"} --revision "$2" \
    --local-dir "$root/$3"
  curl -fsS "https://huggingface.co/api/models/$1/tree/$2?recursive=1" \
    | nix run nixpkgs#jq -- -r --arg f "${4:-}" --arg d "$root/$3" \
      '.[] | select(.lfs and ($f == "" or .path == $f)) | "\(.lfs.oid)  \($d)/\(.path)"' \
    | sudo sha256sum -c -
}
fetch chibifire/Muse-Glimmer-1.5-30B-Uncensored-Heretic-INT4-QEngine \
  6e157512eabd07998e56eb4fd71d7d9635f4e2b5 muse-glimmer-1.5-30b-uncensored-int4
fetch meta-models/Muse-Glimmer-1.5-30B-INT4-assistant \
  1966a87abdb368b106ae19d1382667ecf6d0b928 muse-glimmer-1.5-30b-int4-assistant
fetch bpx03/Qwen4-35B-A3B-KF4-DenseINT8-QEngine \
  93d42a4a509a2ef71987ef459be52c59ba9e51c9 qwen4-35b-a3b-kf4
fetch RadixArk/Qwen4-35B-A3B-Dflash2 \
  162f0a55c9d0649a91eaf7d4514df15f6c5c95c8 qwen4-35b-a3b-dflash2
fetch SC117/Qwen4-35B-A3B-abliterated-Basalt \
  b3eff43c0c4a8912881c4e31a07eef98a398e8de . Qwen4-35B-A3B-abliterated-NVFP4.basalt
```

Basalt publishes programs, not images. Build its image on nardol from
[`pkgs/basalt-image`](../../../pkgs/basalt-image/Dockerfile), then put its ID in the profile. A
rebuild gets a new ID.

```sh
mkdir basalt-build && cd basalt-build
curl -fL -o basalt.tar.gz https://github.com/KurrynDev13/Basalt-Ada/releases/download/v0.12.0-ada.2/basalt-v0.12.0-ada.2-linux-x64.tar.gz
echo '39d426fdef8236a5df776a2a0f03ede21b3ea07e746180ec62b3c06f1974160b  basalt.tar.gz' | sha256sum -c -
cp <repository>/pkgs/basalt-image/Dockerfile .
sudo docker build -t basalt:v0.12.0-ada.2 . && sudo docker image inspect basalt:v0.12.0-ada.2 --format '{{.Id}}'
```

To test Qwen4 on nardol, switch profiles and check the advertised ID before
sending a chat request. For Muse use its profile and model ID from the table.

```sh
sudo nardol-model switch qwen4-35b-a3b-fast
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

Tried GGUF models serve Qwen's non-thinking sampling preset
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
