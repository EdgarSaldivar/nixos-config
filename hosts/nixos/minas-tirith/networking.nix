# minas-tirith — networking.
#
# Split out of system.nix on 2026-08-16; contents unchanged.
{ ... }:
{
  # ---------------------------------------------------------------------------
  # Networking — systemd-networkd, matched by MAC not by interface name.
  # ---------------------------------------------------------------------------
  # This board renumbers PCI devices (see pci=realloc=off in
  # hardware-configuration.nix) and a rename has broken networking on Edgar's
  # hardware before. Matching on MAC means the config survives enp38s0 becoming
  # something else.
  #
  # DHCP since 2026-12-02, at the owner's request: the LAN is DHCP-managed, and its
  # subnet changes. Nothing in this repository may depend on the lease. Services are
  # reached at ./node-address.nix and the routing rule below follows the connected
  # subnet. What lives outside this host (port forwards, the LAN's reverse proxy) is in
  # docs/runbooks/minas-tirith/lan-move.md.
  #
  # useDHCP stays false: it would add catch-all DHCP units for every NIC. DHCP is
  # enabled only on the MAC-matched LAN network below.
  networking.useDHCP = false;
  networking.useNetworkd = true;
  systemd.network.enable = true;

  # ⛔ THE LOCAL LAN MUST NOT BE ROUTED OVER TAILSCALE. Without this, replies to
  # LAN hosts leave via tailscale0 sourced from this node's 100.x address, the
  # peer discards them as coming from the wrong address, and the connection never
  # establishes — it presents as a total silent blackhole.
  #
  # This took down all 26 public hostnames on 2026-08-10. The friend's server at
  # 10.0.1.203 fronts the router's 80/443 forwards and reverse-proxies saldivar.io
  # to this host. Its SYNs arrived on eth0 addressed to our own MAC and were never
  # answered, because `ip route get 10.0.1.203` resolved to `dev tailscale0
  # table 52`. Tailscale installs policy rule 5270 (`from all lookup 52`), which
  # wins over the main table's own `10.0.0.0/20 dev eth0` link route.
  #
  # ⚠️ WHY IT LOOKED IMPOSSIBLE TO DIAGNOSE, recorded because it will mislead again:
  # a reverse-path/asymmetric-routing failure leaves NO evidence in the places you
  # look first. There is no conntrack entry, no iptables counter increments, and the
  # CNI hostPort DNAT rule never matches — so it reads as "the packet never arrived"
  # even though tcpdump shows it arriving with the correct destination MAC.
  #
  # ⚠️ Docker did not expose this: its published port and SNAT behaviour kept the
  # reply on the path the request came in on. A k3s `hostPort` is PREROUTING DNAT,
  # which leaves the reply to ordinary policy routing — so migrating traefik to k3s
  # is what made a long-latent routing conflict fatal.
  #
  # The rule consults the main table before Tailscale's 5270 but ignores its default
  # route (SuppressPrefixLength=0). So every directly connected subnet wins, whatever
  # DHCP makes it, and everything else, including all 100.64.0.0/10 tailnet traffic and
  # the k3s control-plane link to pelargir, falls through untouched.
  #
  # ⛔ networkd must own it. It was an `ip rule add` in a oneshot unit until 2026-12-02,
  # when a networkd reload deleted it as foreign and took every public hostname down.
  #
  # ⛔ DO NOT "FIX" THIS UPSTREAM BY UNADVERTISING 10.0.1.0/24 ON PELARGIR. That
  # advertisement is deliberate: it is how tailnet clients reach site A's BMC through
  # pelargir's WireGuard lifeline (see pelargir/wireguard.nix — the wg0 peer carries
  # `allowedIPs = 10.0.1.0/24`, and its nftables forward rules scope the
  # tailscale0<->wg0 path to exactly that subnet). Removing it breaks BMC access for
  # every other tailnet client to fix a problem only this host has.
  #
  # ⛔ NOR can this host set `--accept-routes=false`: it needs pelargir's advertised
  # 10.42.0.0/24 pod CIDR for inter-node pod traffic, because the cluster's only
  # transport between sites is the tailnet. Accepting routes is required; preferring
  # the connected route for the LAN we are physically ON is the correct scope.
  #
  # ✅ CHECKED 2026-08-10: minas-tirith is the ONLY node directly attached to a subnet
  # that is advertised into the tailnet. pelargir is not on 10.0.1.0/24; osgiliath is
  # on 192.168.117.0/24. So this rule is complete, not one instance of a pattern — but
  # if a future node is added ON an advertised subnet, it needs the same rule.
  systemd.network.networks."10-lan" = {
    matchConfig.MACAddress = "a8:a1:59:c0:4e:73"; # was enp38s0
    # Address, default route and DNS all come from the lease.
    networkConfig = {
      DHCP = "ipv4";
      IPv6AcceptRA = true;
    };
    dhcpV4Config = {
      # Identify by MAC, as the initrd does (./boot.nix), so both stages get the
      # same lease and a router reservation matches.
      ClientIdentifier = "mac";
      # Keep the lease across reboots and the initrd handoff.
      SendRelease = false;
    };
    routingPolicyRules = [
      {
        Family = "ipv4";
        Priority = 5000;
        Table = "main";
        SuppressPrefixLength = 0;
      }
    ];
    linkConfig.RequiredForOnline = "routable";
  };

  # Second onboard NIC (a8:a1:59:c0:4e:72) is unused and unplugged. Declared so
  # boot does not wait on it.
  systemd.network.networks."20-lan-unused" = {
    matchConfig.MACAddress = "a8:a1:59:c0:4e:72";
    linkConfig.ActivationPolicy = "down";
    linkConfig.RequiredForOnline = "no";
  };

}
