# minas on a new LAN or subnet

minas takes its address by DHCP in userspace and in the initrd, and nothing in this
repository uses that address. The cluster link, Tailscale and everything the cluster
reaches on this host follow a new lease without a rebuild.

## What has to change outside this host

Whoever runs the LAN does these. Until they are done, the public hostnames and
`ssh minas` are down, and Tailscale is the way in.

1. Reserve an address for MAC `a8:a1:59:c0:4e:73`, so the forwards below stay true.
2. Point the SSH forward, WAN `2222`, at `<address>:22`. Remote LUKS unlock uses it too.
3. Point the LAN's reverse proxy for `saldivar.io` (WAN `80` and `443`) at
   `<address>:443` and `:80`.
4. If the public IP changes, update DNS for `minas.saldivar.io` and the hostnames in
   `hosts/nixos/minas-tirith/traefik-hostnames.nix`.
5. Give the BMC a known address. The route to it in
   `hosts/nixos/pelargir/wireguard.nix` still names `10.0.1.0/24`.

⛔ Do not reboot minas between the move and step 2. The disk unlock prompt is reachable
only through that forward or the BMC console.

## Check

From any tailnet machine, `ssh edgar@minas-tirith`, then on minas:

```sh
networkctl status eth0 | grep -E 'Address|Gateway|DNS'
ip rule | grep suppress_prefixlength          # priority 5000
ip route get "$(ip -4 route show default | awk '{print $3; exit}')"   # dev eth0, never tailscale0
curl -so /dev/null -w '%{http_code}\n' https://auth.saldivar.io/      # 302, through the node address
```

Then load a public hostname from outside the LAN.
