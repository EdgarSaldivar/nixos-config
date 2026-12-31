# Minas V Rising (PC, vanilla PvE)

Configuration lives in [vrising.yaml](../../../hosts/nixos/minas-tirith/manifests/vrising.yaml).
Pelargir delivers it as the frozen `minas-vrising.yaml` AddOn; do not rename that
entry. The Deployment uses the existing `games` namespace and one Pod pinned to
Minas. Recreate prevents concurrent world writers and hostPort collisions.

The new world is `minas-pve`, displayed as **Minas V Rising**, for up to 12 players.
It uses the official `StandardPvE` preset without gameplay overrides or mods.
Do not change `SAVE_NAME` to rename the display name: it selects a different world.
Do not copy, mount, remove or modify the legacy `/etc/gameservers/vrising` or
`/etc/gameservers/vrising1` trees. Only the new `vrising-pve/server` and
`vrising-pve/data` directories are mounted; the entrypoint initializes ownership
for UID/GID 1000. The wrapper image is digest-pinned, but SteamCMD downloads and
updates the PC game server on startup, so clients must match the downloaded game
version. The startup probe allows 30 minutes for the first boot.

## Prepare and connect

The join password lives under `vrising_server_password` in
`secrets/cluster-apps.yaml`. Pelargir renders it into the `games/vrising` Secret.
On the admin Mac, copy it to the clipboard without printing it:

```sh
sops --decrypt --extract '["vrising_server_password"]' secrets/cluster-apps.yaml | pbcopy
```

1. Confirm Minas's **current DHCP reservation** in the router. Do not reuse a
   historical LAN address. Before enabling the Pod, check for another user of UDP
   9876/9877, including old game containers and the CNI iptables NAT rules; `ss`
   alone cannot see hostPort DNAT. Resolve any conflict before proceeding without
   touching legacy save directories.
2. For WAN players, forward **UDP 9876 and UDP 9877** on the router to the same
   ports at that reservation. Permit them through any upstream firewall. This
   manifest does not configure the router. Use the public IP or a DNS-only name
   resolving to it; a web proxy/Traefik route cannot carry this game traffic.
3. In the PC client's server browser, choose **Direct Connect** and enter
   `<Minas-LAN-IP>:9876` on the LAN, or `<public-IP-or-DNS>:9876` from outside.
   Enter the shared password in the game's prompt. Do not use port 9877 as the
   game endpoint. Both Steam and EOS listings are disabled, so absence from the
   public server browser is expected.
4. Test WAN access from a genuinely external network. NAT hairpin behavior makes
   a public-address test from inside the LAN inconclusive.

## Validate after an authorized deployment

Run cluster commands on Pelargir or an authorized administrative context:

```sh
kubectl -n games get deployment vrising
kubectl -n games get pods -l app=vrising -o wide
kubectl -n games describe deployment vrising
kubectl -n games logs deployment/vrising --tail=100
kubectl -n games exec deployment/vrising -- cat /proc/net/udp /proc/net/udp6
```

Confirm one ready Pod on `minas-tirith`, the expected image digest, and no mount,
SteamCMD or settings-load errors. In the socket tables, local port `2694` is 9876
and `2695` is 9877 (hexadecimal). Startup and readiness require the wildcard UDP
game socket in state `07`; a process existing alone does not pass. This proves a
socket is bound, not that WAN routing or password authentication works. There is
no TCP probe, liveness restart loop, ingress or RCON. Readiness also does not block
hostPort traffic while false.

Check the installed preset at
`/home/steam/vrising/server/VRisingServer_Data/StreamingAssets/GameSettingPresets/StandardPvE.json`
and startup output for preset-loading errors. Verify the chosen world, player
limit and PvE rules from the client. Test that an incorrect password fails and
the correct password succeeds before sharing the endpoint.

The official server reads `VR_PASSWORD` from its environment. Never replace it
with the image's `SERVER_PASSWORD` setting: that writes the password to persistent
JSON and uses it in `jq` arguments. The image's `SERVER_PASSWORD: NOT SET` startup
message is expected with this setup; verify authentication through the client.
Do not dump the Pod environment or Secret into logs. Environment injection still
exposes the secret to privileged node/container administrators and runtime
metadata; it is not protection against node root. Confirm the persistent
`data/Settings/ServerHostSettings.json` has no populated `Password` field without
printing any secret value.

## Rotate the join password

1. Generate a new nonempty random alphanumeric password and edit only its encrypted
   SOPS value. Follow the normal checks and master-only deployment procedure for
   the separately authorized change.
2. The existing `cluster-apps-secrets.yaml` template's `restartUnits` restarts
   `k3s-apply-secrets.service` when the rendered value changes. Check the service
   result on Pelargir and the Secret's metadata/resourceVersion, without dumping
   its data. Do not hand-edit the Kubernetes Secret as durable state.
3. Environment variables do not refresh in an existing Pod. In an authorized
   maintenance window, notify players and recreate the Pod, for example with
   `kubectl -n games rollout restart deployment/vrising`. Recreate interrupts all
   sessions. The Pod grants 60 seconds for shutdown; the upstream wrapper's own
   server wait is 30 seconds before it forces termination. Inspect shutdown logs
   for that fallback rather than assuming the longer Pod grace guarantees a save.
4. Wait for readiness, reconnect, and confirm the old password fails and the new
   one works. Deliver the password privately, outside this repository.

## Backups and restore

The [existing backup job](../../../hosts/nixos/minas-tirith/backup-root-data.nix)
is configured daily with up to 30 minutes of randomized delay. Its
[script](../../../hosts/nixos/minas-tirith/scripts/backup-root-data.sh) includes
`/etc`, so both new volumes are covered by the mirror at
`/storage2/backup/minas-tirith/etc/gameservers/vrising-pve/`. It snapshots
`storage2/backup` after a successful copy and retains 14 daily and 7 weekly
snapshots. Check the timer, service journal and snapshot contents to establish
that a particular backup actually exists.

This is an on-host copy, not an off-site backup. The job does **not** stop V Rising
or coordinate with its world saves: a live copy may be inconsistent. The game's
own autosaves in `data/Saves/` are not independent backups, and this manifest does
not add a backup scheduler or promise an autosave retention policy.

For a consistent manual capture or restore, arrange an authorized maintenance
window: declare `replicas: 0` in git and deploy through the normal master-only
workflow, then verify the Pod has stopped gracefully. Copy the complete `data`
tree (including settings and saves) to a separate recovery location while stopped.
For restore, preserve the current tree before replacing it with a known-good
copy, retain UID/GID 1000, and keep the `minas-pve` save name. The `server` tree is
the separate downloadable binary cache; preserve it too when a matching game
version is needed for recovery. Declare `replicas: 1` in a subsequent change,
deploy and validate the restored world through a client. Never restore over a
running writer or use legacy save paths. See also
[filesystem restore](filesystem-restore.md).

## Upstream references

- [Image entrypoint and volume contract](https://github.com/rhavinx/vrising)
- [Official PC host-setting environment overrides](https://github.com/StunlockStudios/vrising-dedicated-server-instructions/blob/master/1.1.x-pc/INSTRUCTIONS.md)
- [Official StandardPvE example](https://github.com/StunlockStudios/vrising-dedicated-server-instructions/blob/master/1.0.x/examples/start_server_example_02.bat)
