# PinCollector Phase 1 on k3s

`pin-collector-release.nix` declares separate `staged` and `enabled` gates. Staging
creates the retained data services; enabling unsuspends migration/bootstrap and declares
one API replica and one model replica.

## Declared shape

- Namespace `pin-collector`, Restricted Pod Security.
- API Deployment (Python, `api`) at one replica on minas-tirith.
- The Rust server that takes over from it (`server`), and its background work (`work`), in their own auto-deploy file. Who
  answers the public and who does the jobs, `hosts/nixos/minas-tirith/pin-collector-server-release.nix` says (`visitors`,
  `jobs`), with the order for going back: **`visitors` first, on minas.** See "Python or Rust" below.
- pgvector PostgreSQL StatefulSet with a `local-path-retain` PVC.
- Garage (S3 object store) StatefulSet in its own auto-deploy file,
  `minas-pin-collector-garage.yaml`; see `pin-collector-garage.md`.
- Triton/model Deployment on minas-tirith with `runtimeClassName: nvidia`, one accounted
  `nvidia.com/gpu` request, a retained model cache, and no public Service.
- An API-image-digest-versioned migration Job; API startup migrations and seed ingestion are off.
- `send-notifications`, a CronJob on minas-tirith every 15 minutes in the API image
  (`python -m app.maintenance.send_notifications`), suspended unless the release sets
  `notificationSender`. With no APNs settings it sends nothing and exits 0, but still
  expires and prunes notification events, so it runs before the APNs key exists.
- `release-import`, a CronJob on minas-tirith in the API image
  (`python -m app.maintenance.release_import --write`), suspended unless the release sets
  `releaseImport`. It runs at 10:00 UTC, which is 02:00 or 03:00 Pacific, can start up to 10
  minutes late and has 1h50 to run, so it ends by 05:00 Pacific. Requests 384Mi with a 1536Mi limit
  and mounts the database URL, the Garage app key and secret, and the reader's key.
- `news-import`, a CronJob on minas-tirith in the API image
  (`python -m app.maintenance.news_import --write`), suspended unless the release sets
  `newsImport`. It runs at 20 minutes past every third hour UTC with an hour to run, has its own
  `pin-collector-news-import-config` ConfigMap and mounts only the database URL and the reader's key (no
  Garage keys: the Pod parses outside XML), and requests 256Mi with a 512Mi limit.
- ClusterIP Services only. The minas Traefik file provider owns `pin.saldivar.io`; admin is
  `/admin` on the same origin. The front page at `/` is a static page from another workload
  ([websites.md](websites.md)); every other path is the app.

The device plugin advertises three time-slices for Plex, Jellyfin, and PinCollector. This
only lets the scheduler account for all three; it does not increase VRAM, throughput, or
fault isolation.

## Secrets

`secrets/pin-collector.yaml` is encrypted to the admin and pelargir recipients only.
Sops-nix renders each value to its own tmpfs file on pelargir.
`k3s-apply-secrets` passes those files to `kubectl create secret --from-file` and pipes the
generated object directly to `kubectl apply`, preserving arbitrary bytes without inserting
them into YAML, command arguments, logs, the Nix store, or persistent disk. The worker node
cannot decrypt the SOPS document.

Application secrets are mounted as files, with each workload receiving only the keys it
needs. Garage's admin token is limited to Garage and its bootstrap Job; the API uses a
separate app key restricted to `pin-collector-uploads`. Do not
replace file mounts with `secretKeyRef` env values: resolved env values persist in
containerd metadata. Store the read-only package token
as compact Docker config JSON under `ghcr_dockerconfigjson`. Provision or replace it
through the hidden-input helper so it never enters a plaintext temporary file or shell
argument. Set `registryPullSecretReady = true` only after that encrypted key exists.

## Enabling a release

After the PinCollector manual publish workflow completes, verify its API fingerprint and
both OCI revision labels match the reviewed commit, then set:

- `gitRevision` to the reviewed 40-character lowercase Git commit;
- `apiImage` and `modelImage` to the workflow's `ghcr.io/...@sha256:...` outputs;
- `apiImageRevision` and `modelImageRevision` to the independently inspected
  `org.opencontainers.image.revision` labels; both must equal `gitRevision`;
- `registryPullSecretReady = true` only after the encrypted key exists;
- `staged = true` to create retained PVCs and start only PostgreSQL and Garage;
- `enabled = true` only after the old PostgreSQL and object data has been restored under a
  separately authorized cutover. This unsuspends the migration Job and raises API/model
  replicas from zero to one.

When GitHub Actions minutes are spent, the images are published by hand on nardol with
buildx (linux/amd64, provenance and SBOM). First run the workflow's test gate locally on
the reviewed commit: backend `pytest tests` and `ruff check app tests`, and model-service
`pytest tests`. The API is built from `git archive` of that commit with
`--build-arg PIN_COLLECTOR_BUILD_SHA=<full sha>` and tagged `:<full sha>`, as the workflow
does. The model image may instead be relabelled from the live model digest, same layers
with only its revision label changed, when
`git diff OLD..NEW -- model-service seed-data .dockerignore` is empty: its requirements are
ranges, so a rebuild could pull untested torch or transformers versions. Verify both OCI
revision labels and the API's baked fingerprint from the published images either way.

Feature gates, each optional and off when absent. Set one in the release that first pins
an image carrying the feature, never earlier: the config is useless or harmful to an older
image.

- `trainingPull = true` (PinCollector 20249fac and later) unsuspends the `training-pull` CronJob, every
  night. ⛔ An older image must never run it: its export doesn't leave out the scans of people who were
  never asked. So it belongs to the release that pins such an image, and leaves with it on a rollback.
- `notificationSender = true` (PinCollector 9e894cd and later, Wave 3) unsuspends the
  `send-notifications` CronJob.
- `collectorPages = true` (Wave 4, PinCollector PR #132) mounts `collector-link-key` into
  the API and sets `PIN_COLLECTOR_COLLECTOR_LINK_KEY_FILE` and `PIN_COLLECTOR_GET_APP_URL`.
  That changes the API Pod template, so the API restarts with the release. The "Get the
  app" link points at `/support` until a TestFlight invite exists. The link key is in
  `secrets/pin-collector.yaml` as `collector_link_key`; replacing it makes every existing
  collector link show as null until its owner makes a new one.
- `stardust = true` and `plus = true` (PinCollector b237cd9 and later, Wave 2) set
  `PIN_COLLECTOR_STARDUST_ENABLED` and `PIN_COLLECTOR_PLUS_ENABLED` in the API ConfigMap.
  A ConfigMap edit restarts nothing, so the renderer also names the switches that are on in
  the API Pod's `pin-collector.saldivar.io/feature-gates` annotation: flipping either
  restarts the API with the release. `plus_beta_open` keeps the app's default (true), so
  while it is on every signed-in account has Plus. Turn stardust on only after the
  conversion below. Neither gate renames the migration Job.
- `giftLists = true` (PinCollector #434, gift lists) sets `PIN_COLLECTOR_GIFT_LISTS_ENABLED: "true"`
  in the API ConfigMap, and the API Pod's own `pin-collector.saldivar.io/gift-lists` annotation
  restarts the API onto it. It adds no secret: the gift page's cookie is signed with the
  collector pages' link key, so the release contract refuses it without `collectorPages`. Off
  (the default) every gift list route answers 404. Turn it on in a release whose image carries
  the gift list (its migration adds two tables) and after the app that shows Share wish list has
  shipped. It does not rename the migration Job (`checks/pin-collector-gift-lists-gate.nix`).
- `parksTrading = { shops = [ ... ]; hotels = [ ... ]; boardPictures = [ ... ]; spots = [ ... ];
  peopleFlags = [ ... ]; usualTimes = [ ... ]; }` (PinCollector #467 to #480, the parks trading map;
  images from 67d8c342 on) sets each listed feature's `PIN_COLLECTOR_<FEATURE>_RESORTS` (for
  example `PIN_COLLECTOR_TRADING_IN_SHOPS_RESORTS: "wdw,dlr"`) in the API ConfigMap, and the API
  Pod's own `pin-collector.saldivar.io/parks-trading` annotation names them, so any change rolls
  the API. Absent or empty, a feature is off everywhere (the app's default): its reads answer off
  and reports are discarded. The contract takes only `wdw`, `dlr`, `dlp`, `hkdl` and `shdr`
  (Tokyo never takes part), and every feature's resorts must be in `shops`.
  `peopleFlagsMinCollectors = N` sets `PIN_COLLECTOR_PEOPLE_FLAGS_MIN_COLLECTORS`: people flags
  show in a park once N accounts have sent something there in 14 days (the app's default, 20,
  applies when unset; 0 turns that gate off) and needs `peopleFlags`. While people flags are gated
  off in a park, usual times' lands stay empty there. It adds no secret, reaches no other workload's ConfigMap and does not rename the
  migration Job (`checks/pin-collector-parks-trading-gate.nix`). Rollback: drop the list and
  deploy; stored reports stay, unshown while off.

- `suggestDetailsKeys = true` (PinCollector Step 3 of Suggest details, PR #251, and later) declares
  `serpapi_api_key`, `searchapi_api_key` (PinCollector #279 and later) and `detail_reader_api_key`
  from `secrets/pin-collector.yaml`, adds them to `pin-collector-runtime` as `serpapi-api-key`,
  `searchapi-api-key` and `detail-reader-api-key`, mounts them into the API (and the stardust
  conversion Job, which mounts what the API does), and sets `PIN_COLLECTOR_SERPAPI_API_KEY_FILE`,
  `PIN_COLLECTOR_SEARCHAPI_API_KEY_FILE` and `PIN_COLLECTOR_DETAIL_READER_API_KEY_FILE`. The new
  items change the API Pod template, so the API restarts with the release; the migration Job keeps
  its name. All three keys must be in the SOPS document first, because sops-nix validates it at
  build time:

  ```sh
  sops secrets/pin-collector.yaml      # add serpapi_api_key:, searchapi_api_key: and detail_reader_api_key:, save
  sops -d --extract '["serpapi_api_key"]' secrets/pin-collector.yaml | wc -c        # a length, not the value
  sops -d --extract '["searchapi_api_key"]' secrets/pin-collector.yaml | wc -c
  sops -d --extract '["detail_reader_api_key"]' secrets/pin-collector.yaml | wc -c
  ```

  The reader key is a dedicated key for the reader's gateway at `inference.orleans.io`, not one
  shared with other clients. The keys alone turn nothing on: outside lookups start only when an
  admin chooses a provider (SearchApi or SerpApi, the other as fallback) and Qwen at
  `/admin/ui/suggestions`, and the app shows them only to collectors who agree. SearchApi searches
  only by a short-lived link to the picture, so it also needs the API's `PIN_COLLECTOR_PUBLIC_API_BASE_URL`. No NetworkPolicy limits the API's egress (the namespace's policies are
  ingress only), so it can reach `serpapi.com`, `www.searchapi.io` and `inference.orleans.io` on 443 as it does Resend
  and Apple. `inference.orleans.io` resolves to the home network's public address, so from a Pod it
  depends on the router's NAT loopback, as the coredns-custom notes describe for `saldivar.io`.

- `accountMail = true` (PinCollector's password reset codes) declares `resend_api_key` from
  `secrets/pin-collector.yaml`, adds it to `pin-collector-runtime` as `resend-api-key`, mounts it into
  the API (and the stardust conversion Job), and sets `PIN_COLLECTOR_RESEND_API_KEY_FILE` (on the
  API image's entrypoint allowlist) and `PIN_COLLECTOR_MAIL_FROM: "PinStellation
  <no-reply@pinstellation.com>"`. The app's default sender, `no-reply@saldivar.io`, isn't verified in
  Resend. The key has Sending access, limited to `pinstellation.com`. Only the API sends mail, so the
  nightly release import gets neither. The API restarts with the release; the migration Job keeps its
  name. The key must be in the SOPS document first:

  ```sh
  sops secrets/pin-collector.yaml      # add resend_api_key:, save
  sops -d --extract '["resend_api_key"]' secrets/pin-collector.yaml | wc -c          # a length, not the value
  ```

- `appleSignInKey = true` with `appleKeyId = "<Key ID>"` (Sign in with Apple's private key) declares
  `apple_sign_in_key` (the .p8, whole), adds it as `apple-sign-in-key`, mounts it into the API and
  sets `PIN_COLLECTOR_APPLE_TEAM_ID: N449SAELDJ`, `PIN_COLLECTOR_APPLE_KEY_ID` and
  `PIN_COLLECTOR_APPLE_PRIVATE_KEY_FILE`, a path the app reads itself. With all three the server keeps
  Apple refresh tokens and revokes them when an account is deleted. Sign-in works without them. The
  release contract refuses the gate without a 10-character Key ID. Add the key first:

  ```sh
  sops secrets/pin-collector.yaml      # add apple_sign_in_key: | with the .p8's lines, save
  sops -d --extract '["apple_sign_in_key"]' secrets/pin-collector.yaml | head -1   # -----BEGIN PRIVATE KEY-----
  ```

- Photo screening (PinCollector #290 and later; migration `20261112_screen01`) has three gates, turned
  on in this order:

  1. `photoScreeningKey = true` declares `openai_api_key` (a restricted key in its own OpenAI project,
     with a spend cap), adds it as `openai-api-key`, mounts it into the API (and the stardust conversion
     Job) and sets `PIN_COLLECTOR_OPENAI_API_KEY_FILE`, a path the app reads itself. The API restarts
     with the release. The key alone checks no photo, but the privacy page names OpenAI from then on.
     With it the owner dry-runs the catalog in the API Pod; the dry run sends the unchecked catalog
     photos to OpenAI's moderation endpoint and writes nothing:

     ```sh
     sudo -n k3s kubectl -n pin-collector exec deploy/api -c api -- python -m app.maintenance.check_catalog_photos   # on pelargir
     ```

  2. `photoChecks = true`, after reading what the dry run would flag, sets
     `PIN_COLLECTOR_PHOTO_CHECKS_ENABLED: "true"`: every new catalog photo is checked as it is saved and
     the API's People reports sweep checks the rest. The API Pod's own
     `pin-collector.saldivar.io/photo-checks` annotation restarts the API onto it. The release contract
     refuses it without `photoScreeningKey`.
  3. `peopleReportsAlert = true` declares `people_reports_alert_url` (the ping URL of a Healthchecks
     check "PinCollector people reports", period about 10 minutes, since the API re-sends its state
     every 5), adds it as `people-reports-alert-url`, mounts it into the API and sets
     `PIN_COLLECTOR_PEOPLE_REPORTS_ALERT_URL_FILE`. Evaluating pelargir fails while the gate is on and
     the SOPS document lacks the key (the release contract's `assertSecretsPresent`, applied in
     `secrets/sops.nix`). Add it first:

     ```sh
     sops secrets/pin-collector.yaml      # add people_reports_alert_url:, save
     sops -d --extract '["people_reports_alert_url"]' secrets/pin-collector.yaml | wc -c   # a length, not the value
     ```

  None of the three reaches the nightly release import or the migration, and none renames the
  migration Job. Rollback: set a gate back to false; with none set, photos behave as before #290.

- `newsImport = true` (Home's automatic Pin news, PinCollector BUILD.md S2: migration
  `20261112_news01`, the run, the trial) unsuspends the `news-import` CronJob. Like `releaseImport` it
  mounts the reader's key, so the release contract refuses it without `suggestDetailsKeys = true`, and
  it never renames the migration Job. Turning news on takes three separate steps, all the owner's:

  1. A release whose image contains the news import sets `newsImport = true` (with the owner's OK for
     the migration). The job then runs every 3 hours and finds the master switch off: it fetches nothing.
  2. On `/admin/ui/releases/news`, each source's robots and terms check is written down, then that source
     is switched on. A source can't go on before its check.
  3. After the trial (`tools/news_trial` in PinCollector) passes, the page's master switch goes on.

  Off again without a deploy: the master switch, or a source's switch; "Remove this source's stories"
  deletes what one source brought. Rollback of the job itself: set `newsImport` back to false.

- `releaseImport = true` (PinCollector's monthly release sheets, PRs #257, #259 and #261, and later)
  unsuspends the `release-import` CronJob. It mounts the reader's key, so the release contract
  refuses it without `suggestDetailsKeys = true`. Neither gate renames the migration Job. Turning
  it on takes two separate steps, both the owner's:

  1. A release whose image contains those PRs sets `releaseImport = true`. That deploy also runs
     migrations `20261109_release01` to `20261109_release03`. From then on the job reads only the
     sheets an admin uploaded and left waiting on the Releases page.
  2. The fetch has its own switch at `/admin/ui/releases`, off by default. While it is off the job
     never touches the feed. The source is `PIN_COLLECTOR_RELEASE_FEED_SOURCE` (`disney_pins_blog`), set
     in both `pin-collector-api-config` (the admin's "Run import now", PinCollector #272) and
     `pin-collector-release-import-config` (the nightly job). Change it in both together.

  Sheets have their own reader (PinCollector #275, #276): `PIN_COLLECTOR_RELEASE_READER_BASE_URL`
  (`http://100.80.226.32:8000/v1`, edoras's vLLM at its Tailscale address, no key) and
  `PIN_COLLECTOR_RELEASE_READER_MODEL` (`default`, the name edoras's vLLM serves), in the same two ConfigMaps.
  The URL is also the API Pod's `pin-collector.saldivar.io/release-reader` annotation: a ConfigMap edit restarts
  nothing, so the annotation is what rolls the API (Read again) onto a moved reader, while the nightly job's Pods read
  their ConfigMap at each run. `checks/pin-collector-feature-gates.nix` fails when the three disagree. The API ConfigMap
  is in the migration Job's name, so moving the reader also reruns the (idempotent) migration. Suggest details still
  uses `inference.orleans.io`.

  edoras answers on port 8000 of its tailnet address through `tailscale serve --tcp=8000`, which forwards to vLLM on
  its loopback (`vllm-tailnet-serve` in `hosts/nixos/edoras/inference.nix`; nothing there listens on its LAN). It is
  the address rather than edoras's MagicDNS name because this repository is public and the name contains the
  tailnet's. So the Pods need no DNS for it, and no `*.ts.net` certificate: the validator takes plain http only to a
  private or Tailscale IP and never sends a key over it, and Tailscale encrypts the hop. edoras must be switched
  before pelargir whenever the two change together: pelargir's manifest names a port that only edoras's serve opens.

  How a Pod reaches it: no NetworkPolicy limits the API's or the jobs' egress (the namespace's policies are ingress
  only). The Pods run on minas-tirith, which routes edoras's address out `tailscale0`, and flannel masquerades Pod
  traffic leaving the cluster, so edoras sees minas's own tailnet address. Which tailnet peers may connect to edoras
  on 8000 is the tailnet policy's call, in the admin console, not in this repository.

  The fallback is nardol at its Tailscale address, `http://100.66.174.88:8000/v1`. Not `10.0.0.118`: minas routes all
  of 10.0.0.0/20 out its own eth0 to the other site's LAN. Port 8000 answers on nardol's Tailscale address because
  Docker publishes it past nardol's firewall, which opens it only on eth0 (`hosts/nixos/nardol/inference.nix`).

  If the reader is asleep, off, serving another model, or serving one without vision, a read falls back to Tesseract
  and says why on the sheet. A reader that refuses (as nardol does with nothing on port 8000) falls back at once. An
  unplugged edoras doesn't refuse: Tailscale drops the connection attempts, so a read first waits until the Pod's kernel
  gives up on connecting, about 2 minutes (its SYN retries; the reader's own timeout is 280 s), once per sheet. The
  nightly job's 1h50 deadline absorbs a few; an admin's Read again hangs that long.
  While edoras is offline (for a move, say), point both pairs and the annotation back at nardol or accept that wait.
  Delete both pairs and the annotation to send sheets back to `inference.orleans.io`.

  Disney Pins Blog's terms ban scraping without permission. The owner has asked it by email, and
  turning the fetch on before it answers is the owner's call. If it stays silent, WDWNT's feed may
  stand in. If it says no, stop and ask the owner (PinCollector
  `docs/adr/0019-monthly-release-sheets.md`).

  A run killed mid-read leaves its sheet `reading`. The next run puts it back to wait, and if that
  read dies too the sheet is marked failed, which fails that run, and an admin can read it again.

### The nightly training pull

CronJob `training-pull` runs every night at 10:17 UTC once a release sets `trainingPull = true`. It also takes deleted
accounts' scans out of the training archive on minas, so it must not stop quietly: pelargir asks once a day
whether a pull has succeeded in the last 48 hours (`pincollector-training-watch.nix`) and otherwise sends one
message a day through the ingress monitor's Healthchecks check, which turns itself up again within minutes.
That message is not an outage. What each of the pull's own messages means: PinCollector
`docs/runbooks/training-feedback-loop.md`. The watch waits while the ingress monitor is counting failures,
so it never covers up an outage, and it also reports when it can't tell.

- By hand: `sudo k3s kubectl -n pin-collector create job --from=cronjob/training-pull training-pull-<stamp>`
- What the watch thinks: `journalctl -u pincollector-training-watch` on pelargir

### The stardust conversion

`stardustConversion = "dry-run"`, `"apply"` or `"refresh"` appends a one-shot Job,
`pin-collector-stardust-<mode>-<API digest>-<spec hash>`, and a NetworkPolicy admitting it
to PostgreSQL. It runs `python -m app.maintenance.convert_stardust` (plus `--apply` or
`--refresh`) in the API image with the API's ConfigMap and secret files, after waiting for
the schema to reach the image's Alembic head. It mounts every secret file the API does, on
purpose: it runs with the API's ConfigMap, and the entrypoint refuses a configured secret
file it cannot read. It never retries (`backoffLimit: 0`) and gets an hour. Re-rendering
the same release gives the same Job, so it runs once. A new mode, a new API image, an edit
to the Job's template, or a `collectorPages` flip renames it, and so runs it again. That is
harmless: a dry run writes nothing, `--apply` skips accounts it already converted, and
`--refresh` is idempotent. Removing the field prunes the Job, its Pod and its log. The
contract requires an enabled release and rejects `apply` or `refresh` once
`stardust = true`: the command refuses then too, because a conversion would get round the
daily limits.

Four deploys, each its own merged PR and each with the owner's go for that run:

1. `stardustConversion = "dry-run"`, stardust and Plus off. It writes nothing. Its log is
   one line of JSON: accounts seen, skipped and converted, total stardust, how many start at
   each level, the spread of starting stardust, and hand-recorded trades (max, p99, over
   50). Give that line to the owner before the next deploy, which prunes the Job and its log.
2. With the owner's OK on those numbers, `stardustConversion = "apply"`. Its report says
   `"applied": true`.
3. Right before switch-on, `stardustConversion = "refresh"`: it pays the history and the
   accounts added since the apply.
4. Once the refresh Job is Complete and its report has been read,
   `stardust = true; plus = true;` with `stardustConversion` removed. This switch-on goes
   out with the iOS release that shows stardust and Plus.

Read a run on pelargir:

```sh
sudo -n k3s kubectl -n pin-collector get jobs | grep stardust
sudo -n k3s kubectl -n pin-collector logs job/<name>
sudo -n k3s kubectl -n pin-collector logs job/<name> -c wait-for-migration-head
```

A failed run stays failed, and redeploying the same release does not recreate it. Read its
log and fix the cause. Then, with the owner's go, delete the Job; k3s recreates it at its
next apply of the file (a deploy that changes the file, or a k3s server restart).

## Rollback

Setting `staged = false` keeps the frozen manifest under management but renders both
StatefulSets and both Deployments at zero replicas with the migration Job suspended. This
preserves PVCs and prevents k3s from continuing to reconcile a stale release. Changing
declared release gates is a deployment action and requires separate authority.

The Nix assertions reject an enabled release without staging, or a staged release with a
missing registry gate, mutable image, wrong repository, malformed revision, or image
revision that differs from the reviewed commit. Rebuild pelargir first so namespace,
Secrets, PVCs, workloads, and migration land before minas publishes the Traefik route.

## Python or Rust

Two servers answer the same from the same database (PinCollector ADR 0023, and its `docs/runbooks/rust-cutover.md`). To see
which one the public gets: `curl https://pin.saldivar.io/health` names the commit it was built from, `gitRevision` of
`pin-collector-server-release.nix` for Rust and of `pin-collector-release.nix` for Python. Logs: `deploy/server` and
`deploy/work`, or `deploy/api`.

Rust doesn't answer well? minas goes back to its generation from before `visitors` changed, if nothing else was switched there since;
otherwise set it to "python" and switch minas. That takes no Pod restart and moves no data. Only after that touch pelargir.
With `jobs` on "rust" the sender (`send-notifications`) is suspended because `work` does it, and `release-import`, `news-import` and
`training-pull` run Rust's image on the schedules below.

A release of the API's image is then checked inside the cluster (`exec deploy/api`), not by the public `/health`.

## Acceptance

Require the migration Job complete (and a declared stardust conversion Job with it, its
report read), all four workloads healthy, `/health` and `/ready` at 200, `/admin`
redirecting to the session-aware `/admin/ui` entry point (and an unauthenticated
`/admin/ui` redirecting to `/admin/ui/login`), the exact two image IDs,
both OCI revision labels and workload annotations matching `gitRevision`, the API
fingerprint reporting that revision, the expected Alembic head, restored row/object
inventories, and a real GPU recognition while Plex and Jellyfin remain scheduled. Preserve
legacy Compose volumes and retained PVCs until a restore drill is accepted. Rollback,
restart, deployment, and production data mutation each remain separately authorized
actions.
