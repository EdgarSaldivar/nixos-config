# The apps' front pages

`https://pin.saldivar.io/` (PinStellation) and `https://dungeon.saldivar.io/` (Dungeon
Scriber) are static pages served by one nginx on minas: `manifests/websites.yaml`,
namespace `websites`. The public addresses are `https://pinstellation.com/` and
`https://dungeonscriber.app/`, which Cloudflare Pages serves (projects `pinstellation` and
`dungeonscriber`, uploaded by hand; the steps are in each app's `website/README.md`). The
pages here name those as the real ones, so change both together. The routes are `pin-collector-website` and
`dungeon-scriber-website` in `traefik-routes/catalog.nix`.

- Only `/` and the pages' own files are routed to it. Everything else on those names goes
  where it always did. On `pin.saldivar.io` one list, `pinWebsite`, is allowed on the
  page's route and excluded from the app's, so the two rules cannot both match.
- The pages are made in each app's own repository, in `website/site`. They are not in this
  repository. minas holds the served copy under `/srv/websites/<site>/`, one folder per
  release and a `current` link. `/srv` is in the nightly backup.
- PinStellation's page links to `/support` and `/legal/…`, which the app still serves.

## Put up a new version of a page

No rebuild and no restart. From a checkout of the app's repository on the Mac:

```sh
site=pinstellation            # or dungeon-scriber
release=$(date +%F)-1         # a new name each time
COPYFILE_DISABLE=1 tar --no-mac-metadata --no-xattrs -C website/site -czf - . |
  ssh minas "mkdir /srv/websites/$site/$release &&
    tar -xzf - -C /srv/websites/$site/$release &&
    chmod -R u=rwX,go=rX /srv/websites/$site/$release &&
    ln -sfn $release /srv/websites/$site/current"
```

To go back, point `current` at the earlier folder with the same `ln -sfn`. Browsers ask
again for the page and its scripts every time and keep pictures and fonts for an hour, so
give a changed picture a new name.

`pinstellation.com` also has two Cloudflare redirect rules: `www` goes to the bare name, and
every path that is not one of the page's own files goes to the same path on
`pin.saldivar.io`. A new top-level file or folder must be added to that second rule.

A new file at the top of a page (not in its folders) also needs a line in the page's route
in `catalog.nix`, or it answers 404.

## Deploy a change to the routes or the server

The usual order, with two things to watch. Build minas' system first, because the ingress
monitor on pelargir expects the new answers as soon as pelargir is switched and pages after
about 15 minutes. Then:

1. switch pelargir;
2. `sudo k3s kubectl -n websites rollout status deploy/websites` must succeed. Do not go on
   without it: `pin.saldivar.io/` answers today and would become a 502;
3. switch minas.

## Go back

- **A bad page:** point `current` at the earlier release (above).
- **A bad deploy:** switch minas to its previous generation, then delete
  `/usr/local/etc/traefik/k8s-pin-collector-website.yml` and
  `/usr/local/etc/traefik/k8s-dungeon-scriber-website.yml`. Activation never removes a
  route file it no longer declares, and until they are gone they compete with the app's own
  route for `/`.

## Take a page down for good

Set `enabled = false` on its route in `catalog.nix`: that renders an empty route file, so
nothing has to be deleted by hand. In the same change, for PinStellation take `pinWebsite`
out of the app's route, which gives `/` back to the page the app itself serves. For Dungeon
Scriber set `dungeon.saldivar.io` back to `404` in the ingress baseline. The baseline is
built into pelargir's monitor, so rebuild **pelargir and minas**.

## Check

```sh
curl -sI https://pin.saldivar.io/            # 200, server: nginx, a Content-Security-Policy
curl -sI https://dungeon.saldivar.io/        # 200, the same
curl -s https://dungeon.saldivar.io/health   # still the API
curl -s -o /dev/null -w '%{http_code}\n' https://pin.saldivar.io/ready   # 404
```
