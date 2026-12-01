#!/bin/sh
# Sourced by GoW /entrypoint.sh as root before it execs gosu retro.
# The base XFCE startup also calls /opt/gow/startdbus; starting dbus here
# makes the system bus available to NetworkManager before that user startup.
if service dbus start; then
  install -m 0644 /etc/resolv.conf /run/nardol-docker-resolv.conf
  /usr/sbin/NetworkManager --no-daemon >/var/log/nardol-network-manager.log 2>&1 &
  # Give the daemon time to become available while keeping XFCE usable if it fails.
  if ! nm-online --wait-for-startup --quiet --timeout=10; then
    echo 'NetworkManager startup failed. See /var/log/nardol-network-manager.log.' >&2
  elif nmcli -t -f DEVICE,STATE device | grep -Fxq 'eth0:connected (externally)'; then
    # Activate a managed base for VPNs while retaining Docker's link settings.
    if ! nmcli connection clone --temporary eth0 'Wolf Docker bridge' ||
       ! nmcli --wait 10 connection up 'Wolf Docker bridge' ifname eth0; then
      echo 'Could not activate the NetworkManager profile for the Docker bridge.' >&2
    fi
  fi
else
  echo 'Could not start the system D-Bus for NetworkManager.' >&2
fi
