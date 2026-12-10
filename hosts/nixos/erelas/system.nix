# erelas — identity, networking and administrative access.
{ config, ... }:
{
  networking = {
    hostName = "erelas";
    useDHCP = false;
    useNetworkd = true;
  };
  systemd.network.enable = true;

  # DHCP on any wired interface, as on edoras: the name glob survives PCI
  # renumbering, and no MAC pin means a replaced NIC still comes up. `en*` and
  # not `Type=ether`, so networkd never runs DHCP on a container's veth links.
  systemd.network.networks."10-ethernet" = {
    matchConfig.Name = "en*";
    networkConfig.DHCP = "yes";
    linkConfig.RequiredForOnline = "routable";
  };
  # A board with two NICs and one cable must not hold boot on the other.
  systemd.network.wait-online.anyInterface = true;

  # The auth key is tagged tag:fleet and pre-approved, so first boot joins the
  # tailnet with no interactive login; tailscaled-autoconnect reads it once and
  # does nothing on later boots.
  services.tailscale = {
    enable = true;
    authKeyFile = config.sops.secrets.tailscale_auth_key.path;
    # 41641/udp, so peers can reach this node directly instead of through DERP.
    openFirewall = true;
  };

  # SSH on the tailnet AND the home LAN, as on nardol and minas-tirith: this box
  # sits in the owner's house, and the LAN path is the fallback when Tailscale
  # is not up (first boot, an expired key). Key-only; the base profile and
  # users/edgar set the rest.
  services.openssh = {
    openFirewall = true;
    ports = [ 22 ];
    hostKeys = [
      {
        path = "/etc/ssh/ssh_host_ed25519_key";
        type = "ed25519";
      }
    ];
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };

  security.sudo = {
    enable = true;
    wheelNeedsPassword = false;
  };

  # Never change this after the first build; it pins state-migration
  # behaviour, it is not a version to keep current.
  system.stateVersion = "26.05";
}
