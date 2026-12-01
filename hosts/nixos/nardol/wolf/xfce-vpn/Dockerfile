# syntax=docker/dockerfile:1.11@sha256:10c699f1b6c8bdc8f6b4ce8974855dd8542f1768c26eb240237b8f1c9c6c9976

# Keep GoW's entrypoint, root cont-init hooks, retro user, and XFCE startup.
ARG XFCE_BASE=ghcr.io/games-on-whales/xfce@sha256:2ce1db7432bcb60caf5b3da23ea0ad5a24f300f3e7f346045fd6ba74a477ebcd
FROM ${XFCE_BASE}
USER root
SHELL ["/bin/bash", "-o", "errexit", "-o", "nounset", "-o", "pipefail", "-c"]
ARG DEBIAN_FRONTEND=noninteractive

# The pinned image uses HTTP Ubuntu mirrors. Use HTTPS for Plucky and leave
# other bases' package sources alone.
RUN . /etc/os-release \
    && if [[ "${ID:-}" == ubuntu && "${VERSION_CODENAME:-}" == plucky ]]; then \
         find /etc/apt -type f \( -name '*.list' -o -name '*.sources' \) \
           -exec sed -i -E \
             -e 's#http://((archive|security|ports)\.ubuntu\.com/)#https://\1#g' \
             {} +; \
       fi \
    && apt-get -o APT::Update::Error-Mode=any update \
    && apt-get install --yes --no-install-recommends \
         dbus \
         network-manager \
         network-manager-gnome \
         network-manager-openvpn-gnome \
         openvpn \
         polkitd \
         policykit-1-gnome \
    && install -d -o root -g root -m 0700 /etc/NetworkManager/system-connections \
    && rm -rf /var/lib/apt/lists/*

# The upstream launcher also starts D-Bus. Reuse the live system bus if
# the root NetworkManager hook has already started it.
RUN printf '%s\n' '#!/bin/sh' \
      'if dbus-send --system --print-reply --dest=org.freedesktop.DBus / org.freedesktop.DBus.ListNames >/dev/null 2>&1; then' \
      '  exit 0' 'fi' 'exec service dbus start' > /opt/gow/startdbus

COPY --chown=0:0 --chmod=0644 90-nardol-network-manager.sh /etc/cont-init.d/90-nardol-network-manager.sh
COPY --chown=0:0 --chmod=0644 90-nardol-container.conf /etc/NetworkManager/conf.d/90-nardol-container.conf
COPY --chown=0:0 --chmod=0755 90-nardol-resolver.sh /etc/NetworkManager/dispatcher.d/90-nardol-resolver
COPY --chown=0:0 --chmod=0644 49-retro-network-manager.rules /etc/polkit-1/rules.d/49-retro-network-manager.rules
COPY --chown=0:0 --chmod=0644 nm-applet.desktop /etc/xdg/autostart/nm-applet.desktop
