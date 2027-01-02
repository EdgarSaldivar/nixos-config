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
| `training`, `job` | the card's job lock is held; `training` when the job's name says so, or with `managed` when it came from the [training queue](gpu-training.md) |
| `gaming` | gaming mode owns the card |
| `other` | something else is using it, named by container or program |
| `free` | none of the above, and under 1.5 GB in use |
| `unknown` | the driver did not answer for this card |

A menu row that says **No answer** means the request failed: the host is off,
Tailscale is not connected on the Mac, or the service is down
(`systemctl status gpu-seatd` on the host).

## Choose what a card serves

nardol has its own commands ([inference profiles](../runbooks/nardol/inference-profiles.md)).
On the other hosts, [`gpu-serve.nix`](../../modules/nixos/fleet/gpu-serve.nix) serves one
model per card, picked from [`lib/seat-models.nix`](../../lib/seat-models.nix). Use the card's
submenu in Amon Dîn, or on the host:

```sh
sudo seatctl                                       # cards, choices and models
sudo seatctl erelas-3090 serve qwen4-35b-a3b-fast
sudo seatctl erelas-3090 free                      # stop, and stay empty after a reboot
sudo seatctl erelas-3090 restore                   # the default model
sudo seatctl erelas-3090 keep 2h                   # then back to what it was set to before
sudo seatctl erelas-3090 keep 07:00                # the same, at the next 7:00; `always` cancels it
```

`free` and `keep` work on nardol too, as `nardol-4090`. Choosing a model there ends `free`.

A timed choice is ended on the host by `gpu-seat-timed`, so the Mac can sleep and a reboot does
not lose it. When the time comes and a job has the card, it waits for the job. During training
it only records the model, which loads after the run. Any new choice cancels it.

The choice survives reboots. It never takes a card from something else: a held job lock,
or another program with more than 1.5 GB on the card, stops the command and the unit's own
start, and the message names it. After that program ends, choose a model again.

Each server listens on loopback and is offered to the tailnet on the same port, without a
login: `http://erelas:8080/v1` for erelas's 3090 and `http://edoras:8010/v1` for edoras's. A crash loop stops after five starts in ten
minutes (`journalctl -u gpu-seat-erelas-3090`); choosing a model again clears it.

Two cards differ:

- **edoras's 3090** has `free` as its default, so it stays empty until a model is chosen.
- **edoras's A4000** serves Pin Collector's sheet reader from its own unit, `docker-vllm`
  ([`inference.nix`](../../hosts/nixos/edoras/inference.nix)). It has that one model, on port 8000, and
  can only be freed and brought back. While it is free, Pin Collector cannot read sheets.

To add a model, add an entry under its card in `lib/seat-models.nix`. The engine it names is
a file in `lib/engines`, which lists the fields that engine needs. Measure it on that card
first, with the context nearly full.

### Files erelas's models need

Under `/srv/vlm-temp/models`:

| Model | Files |
|---|---|
| `qwen4-35b-a3b-vision` | the `.ninfer` checkpoint and the BF16 n-gram table named in its entry |
| `qwen4-35b-a3b-fast` | `qwen4-35b-a3b-kf4`, and the drafter folder `seppia/Qwen4-35B-A3B-dflash2` |
| `muse-glimmer-1.5-30b-uncensored` | `muse-glimmer-1.5-30b-uncensored-int4` and `muse-glimmer-1.5-30b-int4-assistant` |

The folders of the last two are the ones nardol uses, fetched
[the same way](../runbooks/nardol/inference-profiles.md#get-the-files) with
`root=/srv/vlm-temp/models` and the drafter's folder as named here. Two of this 3090's cores
are off (`pkgs/skipcore`), and Muse has to be told so, which its entry does: without that it
hangs the card for ten seconds and stops.

### Files edoras's models need

Muse and Qwen4 use the same folders and names as nardol, under `/srv/inference/gguf` too, so
the commands in [Get the files](../runbooks/nardol/inference-profiles.md#get-the-files) work
there unchanged. Skip the last one, the Basalt file. They take about 61 GB. Qwen3.5-9B comes
from the Hugging Face folder Pin Collector's model already uses.

edoras has 31 GB of RAM and no swap. A new model on its 3090 needs a `ramLimit`, so that it
cannot take the memory of Pin Collector's model on the A4000.

No card serves a model on Seppia now; its engine file stays for the next one that does.
Seppia publishes programs, not images. Build the image on the host from
[`pkgs/seppia-image`](../../pkgs/seppia-image/Dockerfile), then put its ID in the entry. A
rebuild gets a new ID.

```sh
mkdir seppia-build && cd seppia-build
curl -fL -o cu134.tar.gz https://github.com/sfumato-ai/seppia/releases/download/v0.8.7/seppia-linux-x86_64-cu134.tar.gz
echo '51c64501ed3795880ee785c5069b2c08bc201f626eb0507a2f883c7908dead41  cu134.tar.gz' | sha256sum -c -
cp <repository>/pkgs/seppia-image/Dockerfile .
sudo docker build -t seppia:v0.8.7 . && sudo docker image inspect seppia:v0.8.7 --format '{{.Id}}'
```

## Play on a card

**Play** is on every card with games: nardol's 4090 and erelas's 3060. It stops the card's model, or lets a training
run save first, checks that the card can stream, and opens Moonlight. **End the game** brings back what
the card did before; a card that was free stays free. A model chosen during a game loads when it ends.

```sh
amon-din nardol-4090                      # on the Mac; without a card, the first one with games
sudo seatctl nardol-4090 play             # on the host
sudo seatctl nardol-4090 end-game
```

If something will not let go of the card within two minutes, no game starts and the model comes back. If someone's job held the card, that job is left alone.

## Change several cards at once

**Scenes** in the Amon Dîn menu are in [`lib/gpu-scenes.nix`](../../lib/gpu-scenes.nix). A scene
first says what it would change and stop, and does nothing until you agree. It leaves a card
alone when that card trains, runs someone's job or does not answer; only Play goes over a training
run from the queue, which saves first. **Save how the cards are now** keeps your own scenes in
`~/.config/amon-din/scenes.json` on the Mac.

```sh
amon-din-scene preview game-night    # what it would do now
amon-din-scene apply game-night      # without asking
```

## Choose the card OpenCode uses

**OpenCode uses** in the menu, or `amon-din-scene opencode erelas-3090`. **Any ready card**
(`amon-din-scene opencode shared`) is the [shared address](#give-an-app-the-shared-address): OpenCode then follows
its models by itself, and no scene or suggestion moves it. One card means that one only, also for what OpenCode asks
through the shared address. For one card, Amon Dîn rewrites the
address, model name and context size in OpenCode's config once that card serves a model. It changes
only lines with a marker, and another card needs one beside the address:

```jsonc
"baseURL": "http://nardol:8000/v1", // amon-din:nardol-url
```

A second provider with the address `http://pelargir:8005/v1` puts the choice of model in OpenCode's own picker:
`coding` is any coding model, and `coding:muse-glimmer-1.5-30b-uncensored` is that one alone. A marker at the end of
the line keeps its context size right, such as `// amon-din:app coding`.

## Give an app the shared address

[`gpu-router`](../../hosts/nixos/pelargir/gpu-router.nix) on pelargir is one OpenAI-style address for the models on
every card. It is configured to listen on the tailnet only and has no login. Each request goes to the first card that
serves a model good enough for that app right now, so an app keeps working while you play on another card.
[`lib/gpu-apps.nix`](../../lib/gpu-apps.nix) lists the apps, and for each its models, cards and needs.

| The app lets you set | Use |
|---|---|
| only an address | `http://pelargir:8005/<app>/v1`, with any model name and any key |
| an address and a model | `http://pelargir:8005/v1`, and the app's id as the model |
| one model of an app | the same, and `<app>:<model>` as the model, such as `coding:qwen4-35b-a3b-fast` |
| exactly one model, on any card | `http://pelargir:8005/v1`, and the model's own name, such as `qwen4-35b-a3b-fast` |

For an app that takes only HTTPS, put `https://pelargir.<tailnet>.ts.net:8443` in place of `http://pelargir:8005`. It needs the
full name, which `tailscale status --self` shows on pelargir. It is for the tailnet only, like the other address.

A card is passed over when it has a game, a training run or a job on it, is free, or serves a model that is not on
the app's list. A request with an image, a video or tools goes only to a model that takes them. With no card for it
the app gets an error that says what each card is doing. That comes at once when they are all taken, after 20
seconds when one is empty (it may be changing its model), and after 90 when one is loading or waking. The router loads, stops and moves nothing, and never sends a
request twice.

```sh
curl -s http://pelargir:8005/apps         # where each app would go now, or why nowhere
curl -s http://pelargir:8005/v1/models    # everything that can be asked for
ssh pelargir journalctl -u gpu-router     # moves, waits and refusals; never what was asked
```

To add an app, add an entry to `lib/gpu-apps.nix` and deploy pelargir. Try it with every model you list: an app that
was only checked with one must name that one alone. An app that sends related requests one after another, such as
counting tokens and then completing them, needs a single model too.

Home Assistant uses the same router on pelargir itself, at `127.0.0.1:8001`.

**Two machines with the same model:** the first card in the app's `cards` gets the request, also when it is busy.

**A machine that sleeps** is woken for any app that lists its card, but only when no card that is awake will do, and
not when the model it had before it slept is not for that app. A card that is changing its model gets 20 seconds
first, and one that is loading gets 5 minutes. The machine stays awake afterwards.

**By hand**, in the menu or the Mac app, for every device at once and until it is changed back:

| Setting | In the menu | Command |
|---|---|---|
| an app uses one card only | **Shared address ▸** the app **▸ Only …** | `amon-din-route pin home erelas-3090`, and `auto` to undo |
| no app uses a card | the card **▸ Keep apps off this card** | `amon-din-route reserve nardol-4090 on`, and `off` to undo |

An app that is set to one card gets an error when that one cannot take it, and goes nowhere else. It may use its card
even when that is reserved. For OpenCode use `amon-din-scene opencode <card>`, which covers both of its addresses. The
router keeps these in `/var/lib/gpu-router/by-hand.json` on pelargir.

## See who uses the cards

**Usage** in the menu and in the Mac app shows today and the last 7 days: for each app its requests, tokens and speed,
and for each card how long it worked. The router counts both and keeps 30 days in `/var/lib/gpu-router/usage.json`
on pelargir, never what was asked or answered.

- An app that talks to a card directly is not among the apps. Its work is in the card's hours.
- A card counts as working above 30% of its power limit, looked at every 15 seconds.
- Speed is tokens a second from the first word, for answers that are streamed by a server that counts them.

```sh
curl -s http://pelargir:8005/usage
```

## See what changed

**Recent changes** in the menu lists the last changes to every card, including games and timed
choices that ended. Each host keeps its own in `/var/lib/gpu-seats/history`, and serves them
without a login, by model or run name only.

## See what Auto would do

[`gpu-planner`](../../hosts/nixos/pelargir/gpu-planner.nix) on pelargir reads every host's cards twice a
minute. [`lib/gpu-needs.nix`](../../lib/gpu-needs.nix) lists what the cards are for and where each need
can run. When a need's home card has a game, a training run or a job on it, failed, or does not answer
for two minutes, the planner names the card that could take over: an empty one first, then one whose
model matters less. It changes nothing. Setting a card yourself, or leaving it free, is never a reason.
If you did what it said, it suggests going back once the home card serves again.

The menu shows a **Suggested** line while there is one. Clicking it asks like any scene, then does it.
**What Auto would have done** lists the earlier ones, to compare with what you did yourself.

```sh
curl -s http://pelargir:8004/plan          # now, and the log
amon-din-scene preview suggested           # what agreeing would change
```

## The Mac app

**Amon Dîn.app** is a window with the same cards and choices. It runs the same commands as the
menu and reads `amon-din-seats --json` every ten seconds while it is open; the card names and models
come from `amon-din-seats --catalog`. It is Swift, needs Xcode, and is built outside Nix:

```sh
apps/amon-din/build.sh --install    # test, build, and put it in /Applications
```

Update Amon Dîn's packages first: the app uses the commands in `~/.nix-profile/bin`. A profile that
still has the earlier `amon-din-app` package needs `nix profile remove amon-din-app` before that
update. Once the app is installed, the menu has **Open Amon Dîn…**.

## Add a card

1. Read its UUID on the host: `nvidia-smi --query-gpu=uuid,name,pci.bus_id --format=csv`.
2. Add an entry to `lib/gpu-seats.nix`, with the lock files its jobs hold.
3. To serve models or take training runs, give it an entry in `lib/seat-models.nix`. With a second
   card in the machine, set `hardware.nvidia-container-toolkit.device-name-strategy = "uuid"`.
4. To let scenes, OpenCode or the planner use it, name it in `lib/gpu-scenes.nix` or `lib/gpu-needs.nix`.
   To let apps reach it, add it to their `cards` in `lib/gpu-apps.nix`.
5. Deploy the host as AGENTS.md describes, then update Amon Dîn and its app on the Mac.

Nothing else names cards: the menu, the app and the planner take them from that list.

## Add a machine

1. Import `modules/nixos/fleet/gpu-seats.nix`, `gpu-serve.nix` and `nvidia-headless.nix` from
   `modules/nixos/fleet`, and set `enable = true` on `fleet.gpuSeats`, `fleet.gpuServe` and
   `fleet.nvidiaHeadless`. It needs Docker and Tailscale.
2. Put its model files in one folder and set `fleet.gpuServe.modelRoot` to it.
3. If it can wake by network, add its `mac` under `hosts` in `lib/gpu-seats.nix`; commands then wake it
   first. `address` there is for logging in to it only. Its cards and models are always asked by its
   tailnet name, which must match `networking.hostName`.
4. Add its cards as above.

## Give a card games

One card per machine, because Wolf uses fixed ports. It can keep its models and its training.

1. Set `games = true` on the card in `lib/gpu-seats.nix`, and import `modules/nixos/games` on its machine.
   A card with `noGames` refuses, and says why: erelas's 3090 has a bad core that is only hidden from CUDA.
2. With more than one card in the machine, also set the graphics device by its PCI address, for example
   `fleet.games.renderNode = "/dev/dri/by-path/pci-0000:81:00.0-render"`. `ls -l /dev/dri/by-path` lists
   them. Games then see that card alone.
3. Check the space on `/srv`: games install under `/srv/games`, and Wolf keeps its state in `/srv/wolf`.
4. Deploy, then pair Moonlight with the machine and sign in to Steam there once.
5. Test with a real stream while another card of the machine serves a model.

`checks/games-contract.nix` builds such a machine from edoras's settings, without deploying it.

Moonlight calls a machine by `fleet.games.streamName`, so give each its own. To pair one, add it in
Moonlight by its address, and answer the PIN on the page that its log names: `journalctl -u docker-wolf`.

## Make a training job show up by name

The service names a job after its container, or after its script when it has no
container. Better, start it from the
[training queue](gpu-training.md), which shows its progress and can pause it. A name containing `train`, `finetune`, `qlora` or `sft` as a word is
shown as training. Hold the card's lock file with `flock` for the whole run, so
the card also reads busy between steps.
