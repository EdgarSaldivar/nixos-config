# nardol's Docker, which its games and models share. It assumes nardol's layout,
# where /srv is a directory on the encrypted root. Another machine with games
# (modules/nixos/games) keeps the Docker it has.

{
  virtualisation.docker = {
    enable = true;

    daemon.settings = {
      # /srv is a directory on nardol's single encrypted root. Image layers and
      # build cache are the host's heaviest write load and live with the rest
      # of its data under /srv.
      data-root = "/srv/docker";
    };

    autoPrune = {
      enable = true;
      dates = "weekly";
      flags = [ "--filter=until=720h" ];
    };
  };

  systemd.tmpfiles.rules = [ "d /srv/docker 0710 root docker - -" ];

  # The contract in checks/nardol-gaming-contract.nix keeps this ordering, which
  # resolves to the root mount now that /srv is a plain directory.
  systemd.services.docker.unitConfig.RequiresMountsFor = [ "/srv/docker" ];
}
