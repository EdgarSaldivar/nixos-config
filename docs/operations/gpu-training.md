# Train on a card

Cards with `train = true` in [`lib/seat-models.nix`](../../lib/seat-models.nix) have a queue of
training runs, kept by [`gpu-serve.nix`](../../modules/nixos/fleet/gpu-serve.nix). That is nardol's
4090 and the 3090s of erelas and edoras.

```sh
sudo seatctl erelas-3090 train recaps-v2            # queue ~/training/recaps-v2; a path works too
sudo seatctl erelas-3090 queue
sudo seatctl erelas-3090 pause                      # save, stop, and load the model again
sudo seatctl erelas-3090 resume
sudo seatctl erelas-3090 drop recaps-v2             # take a waiting or paused run out
```

Amon Dîn's submenu for the card has pause and carry on, with the progress, and **Train**: every folder in
`~/training` on that host with an executable `run.sh`, unless it is queued or finished. The status
service reads the names without a login, so do not put anything private in one. A finished run is not
offered again; give a new version a new name.

The queue takes the card's job lock, stops the card's model, and starts the runs in order. The model
loads again when the queue is empty or paused. It waits for a job that already has the lock, and for
any other program with more than 1.5 GB on the card. A failed run moves aside and the next one starts.
A reboot tells the run to save, and it carries on afterwards. A deploy does not touch it. The host cannot
sleep during a run. A card with `trainWatts` runs at that power limit while it trains.

## On nardol

Games come first. Play asks, waits for the run to save, and starts the game; **Serve inference** or
`systemctl stop nardol-gaming.target` ends gaming mode, and the run carries on. The queue never starts
during gaming mode. The model comes back when the queue is empty or paused, and until then
`nardol-model serve` says which run has the card.

## What a run is

A folder with an executable `run.sh`. The queue knows nothing about the trainer, so a new one needs no
change here. `run.sh` runs in that folder as the login user, with a clean environment, and must:

| | |
|---|---|
| **Use the card it is given** | `SEAT_DEVICE` is what a container needs: `--device "$SEAT_DEVICE"`. `SEAT_GPU` is the card's UUID. |
| **Not take the card's lock** | The queue already holds it, and a second `flock` would wait forever. `SEAT_LOCK_HELD=1` says so. |
| **Save on SIGTERM and exit 85** | Within 15 minutes, after which it is killed. Only `run.sh` gets the signal, so it must pass it on, and stop its own container. |
| **Carry on when started again** | From its last save: weights, optimizer, step and random state. |
| **Exit 0 when finished** | Anything else, when nobody asked it to stop, is a failure. |

It should also keep a file named `progress` with the step and the total, such as `250 4000`. The menu's
percentage and time left come from it.

## Start a new one

```sh
sudo seatctl new recaps-v3          # on the host: makes ~/training/recaps-v3
```

It holds [`run.sh`](../../pkgs/seat-run/run.sh), which runs a script in a container and passes the stop
request on, and [`seat_run.py`](../../pkgs/seat-run/seat_run.py), which does the rest of the table for a
PyTorch loop:

```python
from seat_run import Run

run = Run("resume.pt", steps, model=model, opt=opt, sched=sched)
for step in run:          # 1 to steps, or from after the last save
    ...                   # one whole step
model.save_pretrained("adapter")
run.finish()
```

A paused run then ends with the same weights as one that was left alone, when the order of the data
depends only on the step and a fixed seed. Set `IMAGE` in `run.sh`, add the script and its data, and
`chmod +x run.sh`: from then on it is in the menu. The folder is the container's `/run-dir`; mount
anything outside it, such as a base model, with another `-v`.

A trainer that already pauses in its own way keeps it: `run.sh` turns its exit code into 85 and writes its
step into `progress`. One that is not a PyTorch loop needs its own way to do what the table says.

## Try the result

A run folder with an executable `try.sh` is under **Try a finished run** in the card's menu, or
`sudo seatctl <card> try recaps-v3`. The card's model stops, and the finished one answers at the same
address. **Stop trying it** (`untry`) brings the old one back. When another run is waiting, the queue
holds it back for ten minutes after one that can be tried, and for as long as it is being tried.

`try.sh` runs like `run.sh` and must:

| | |
|---|---|
| **Serve at the card's address** | `-p "$SEAT_PUBLISH:<its port>"` for `docker run`: an OpenAI-style server. |
| **Prove it is the new model** | And only then create the file `ready`. A server can load an adapter without an error and not apply it. |
| **Stop on SIGTERM** | With its container. |

The one `seatctl new` writes serves a LoRA adapter beside its base with vLLM: set `IMAGE`, `BASE` and
`chmod +x try.sh`. The finished model has the run's name in `/v1/models`, and the other one is `base`.
[`prove.py`](../../pkgs/seat-run/prove.py) compares how likely the two find the same text, and the base
with itself; put lines like the training data in `probe.txt`. It proves that the adapter is used, not that
it is better. When it finds no difference, look at the adapter's layer names first. Trained on
`AutoModelForCausalLM`, a Qwen3.5 adapter has `model.model.layers`, where vLLM, which loads the model with
its image part, wants `model.model.language_model.layers`: it loads, and changes nothing. An engine that takes only merged models needs its own `try.sh` and its own proof.

Trying changes nothing for good: a reboot, a game or a deploy that stops the queue ends it.

## When something is wrong

- `journalctl -u gpu-train-<card>` has the run's own output and why it is waiting.
- `/var/lib/gpu-seats/<card>.train/` holds `queue`, `done` and `failed`, one small file per run with its
  folder. To try a failed run again, queue its folder again.
- A run that paused by itself: a 3090's memory stayed at 98 °C or more for a minute. It saved and keeps
  its place; the menu says so. See `journalctl -u vram-temp-monitor`, then carry on from the menu. The
  other cards have no such reading.
- edoras: keep heavy runs out of 01:30 to 04:30 Pacific, when Pin Collector imports. The queue does not
  know about that window; pause it.
