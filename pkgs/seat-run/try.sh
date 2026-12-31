#!/usr/bin/env bash
# Try this run's finished model: docs/operations/gpu-training.md in nixos-config.
#
# This one serves a LoRA adapter beside its base model with vLLM. Another engine
# is another try.sh; the rules are in the guide.
#
# 1. Set IMAGE, BASE and, if the adapter is elsewhere, ADAPTER.
# 2. chmod +x try.sh
# It then shows under Try in the card's Amon Dîn menu.
IMAGE=
BASE= # the base model's folder on this host
ADAPTER=adapter
ARGS=(--max-model-len 8192 --gpu-memory-utilization 0.90 --max-lora-rank 16)

set -u
run=$(basename "$PWD")
name=try-$run
[ -n "$IMAGE" ] && [ -d "$BASE" ] || { echo "set IMAGE and BASE in $PWD/try.sh" >&2; exit 2; }
[ -d "$ADAPTER" ] || { echo "no adapter in $PWD/$ADAPTER" >&2; exit 2; }
sudo -n docker rm -f "$name" >/dev/null 2>&1
# The base answers as `base`, the finished model under the run's own name.
sudo -n docker run --rm --name "$name" --device "$SEAT_DEVICE" --ipc=host -p "$SEAT_PUBLISH:8000" \
  -e HF_HUB_OFFLINE=1 -v "$BASE:/base:ro" -v "$PWD:/run-dir:ro" --entrypoint vllm "$IMAGE" serve /base \
  --served-model-name base --port 8000 --enable-lora --lora-modules "$run=/run-dir/$ADAPTER" "${ARGS[@]}" &
server=$!
stop() { while kill -0 "$server" 2>/dev/null; do sudo -n docker stop -t 10 "$name" >/dev/null 2>&1; sleep 1; done; }
trap stop TERM
# A server can load an adapter and quietly not use it, so ask before saying ready.
(
  until sudo -n docker exec "$name" true 2>/dev/null; do kill -0 "$server" 2>/dev/null || exit 1; sleep 1; done
  if sudo -n docker exec "$name" python3 /run-dir/prove.py "$run"; then touch ready; else stop; fi
) &
wait "$server"; rc=$?
[ "$rc" -le 128 ] || { wait "$server"; rc=$?; }
[ -e ready ] || rc=1
exit "$rc"
