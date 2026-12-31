# GPU cards in the Amon Dîn menu

Each GPU the fleet can put to work is one entry in
[`lib/gpu-seats.nix`](../../lib/gpu-seats.nix). The hosts and the Mac menu both
read that file. Each host runs `gpu-seatd`, set up by
[`gpu-seats.nix`](../../modules/nixos/fleet/gpu-seats.nix), which answers
`GET /seats` on port 8003. The port is configured to open on the tailnet only,
and the service has no endpoint that changes anything.

## Read a host's cards

```sh
curl -s http://erelas:8003/seats
```

`mode` is one of:

| Mode | Meaning |
|---|---|
| `serving`, `loading`, `failed` | the state of the card's own model server |
| `training`, `job` | the card's job lock is held; `training` when the job's name says so |
| `gaming` | gaming mode owns the card |
| `other` | something else is using it, named by container or program |
| `free` | none of the above, and under 1.5 GB in use |
| `unknown` | the driver did not answer for this card |

A menu row that says **No answer** means the request failed: the host is off,
Tailscale is not connected on the Mac, or the service is down
(`systemctl status gpu-seatd` on the host).

## Add a card

1. Read its UUID on the host: `nvidia-smi --query-gpu=uuid,name --format=csv`.
2. Add an entry to `lib/gpu-seats.nix`, with the lock files its jobs hold.
3. On a new host, import the module and set `fleet.gpuSeats.enable = true`.
4. If the host serves a model on it, describe that under
   `fleet.gpuSeats.seats.<id>`, as edoras's `inference.nix` does.
5. Deploy the host as AGENTS.md describes, then update Amon Dîn on the Mac.

## Make a training job show up by name

The service names a job after its container, or after its script when it has no
container. A name containing `train`, `finetune`, `qlora` or `sft` as a word is
shown as training. Hold the card's lock file with `flock` for the whole run, so
the card also reads busy between steps.
