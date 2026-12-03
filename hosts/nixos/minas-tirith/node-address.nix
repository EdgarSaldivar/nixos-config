# The address the host and the cluster use to reach services on minas itself.
#
# This is minas' end of the Pod bridge (cni0): the first address of the node's podCIDR,
# 10.42.1.0/24. It is deliberately NOT the LAN address, which comes from DHCP and moves
# with the network. Traefik's hostPort DNAT matches any local address, so 443 answers
# here exactly as it does on the LAN, and Pods on pelargir reach it over the tailnet
# through the advertised podCIDR.
#
# ⛔ It changes only if the node is deleted from the cluster and re-registers with another
# podCIDR. manifests/node-services.yaml repeats it (plain YAML); checks/minas-address.nix
# keeps the two equal.
"10.42.1.1"
