# Nardol Wolf XFCE VPN image

Build this context with Docker. `XFCE_BASE` can select another GoW XFCE image;
the default is the reviewed, pinned Ubuntu 25.04 image. The build uses HTTPS
for the Ubuntu mirrors in that image.

The image retains the upstream `/entrypoint.sh` and XFCE startup. Its root
`/etc/cont-init.d` hook starts the system D-Bus and NetworkManager without
systemd. `nm-applet` starts in the `retro` XFCE session. Import a PIA or
ExpressVPN OpenVPN profile through the applet or Network Connections UI; no
profile, account, or VPN secret is baked into the image. Docker's external
`eth0` configuration remains usable when no VPN is configured or connected.

Controller contract:

- Use Docker bridge networking and supply `NET_ADMIN` plus `/dev/net/tun`.
- Mount a persistent, root-owned `0700` directory at `/etc/netplan` for the
  pinned Ubuntu image. Ubuntu's NetworkManager writes imported system profiles
  there as root-owned `0600` YAML files. If an overridden base uses the
  NetworkManager keyfile backend, persist `/etc/NetworkManager/system-connections`
  instead.
- Persist the `retro` home directory as usual. The OpenVPN importer may save
  certificates it extracts from a profile in `~/.cert`.
- Use Docker's container-local `/etc/resolv.conf`. The NetworkManager
  dispatcher writes the VPN resolver into that file and restores Docker's
  resolver when the VPN disconnects.
- Keep the upstream GoW entrypoint and user settings. The container starts
  without VPN credentials and uses the normal Docker connection until a VPN
  is activated.

This context does not select an image in Wolf or alter the runner. The
controller handles image build, runtime integration, and connectivity tests.
