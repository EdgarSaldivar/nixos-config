#!/usr/bin/env bash
# A training run for the queue: docs/operations/gpu-training.md in nixos-config.
#
# 1. Set IMAGE, and put the training script and its data in this folder.
# 2. Use seat_run.py in the script's loop, so the run can be paused.
# 3. chmod +x run.sh
# It then shows under Train in the card's Amon Dîn menu.
IMAGE=
COMMAND=(python3 train.py)

set -u
name=train-$(basename "$PWD")
[ -n "$IMAGE" ] || { echo "set IMAGE in $PWD/run.sh" >&2; exit 2; }
sudo -n docker rm -f "$name" >/dev/null 2>&1
sudo -n docker run --rm --name "$name" --device "$SEAT_DEVICE" \
  --user "$(id -u):$(id -g)" -e HOME=/run-dir -e USER="$USER" --shm-size 8g \
  -v "$PWD:/run-dir" -w /run-dir --entrypoint "${COMMAND[0]}" "$IMAGE" "${COMMAND[@]:1}" &
run=$!
# Asked again until it stops: a script still loading its model has not set up
# its handler yet, and as a container's first process it ignores the signal.
trap 'while kill -0 "$run" 2>/dev/null; do sudo -n docker kill --signal TERM "$name" >/dev/null 2>&1; sleep 5; done' TERM
wait "$run"; rc=$?
# A signal ends the first wait early; the second one gets the real result.
[ "$rc" -le 128 ] || { wait "$run"; rc=$?; }
exit "$rc"
