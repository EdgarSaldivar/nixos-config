#!/bin/sh
set -eu

case "${2:-}" in
  dns-change|vpn-up|vpn-down)
    resolver=/run/nardol-docker-resolv.conf
    vpn_resolver=/run/NetworkManager/resolv.conf
    if [ -r "$vpn_resolver" ] && grep -q '^nameserver[[:space:]]' "$vpn_resolver"; then
      resolver=$vpn_resolver
    fi
    # Docker bind-mounts this file, so it cannot be replaced by a rename.
    if [ -r "$resolver" ] && ! cmp -s "$resolver" /etc/resolv.conf; then
      cat "$resolver" > /etc/resolv.conf
    fi
    ;;
esac
