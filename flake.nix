{
  description = "Edgar's NixOS and nix-darwin configurations";

  # nixos-raspberrypi 67616c2 publishes its matched vendor kernels in its own
  # Cachix. Retain nix-community for the rest of this flake; INSTALL-RUNBOOK
  # must mirror both trusts before a fresh installer evaluates the flake.
  nixConfig = {
    extra-substituters = [
      "https://nix-community.cachix.org"
      "https://nixos-raspberrypi.cachix.org"
    ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "nixos-raspberrypi.cachix.org-1:4iMO9LXa8BqhU+Rpg6LQKiGa2lsNh/j2oiYLNOQ5sPI="
    ];
  };

  inputs = {
    # Current release. New and ported hosts track this.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

    # Darwin needs the nixpkgs-*-darwin branch, NOT nixos-*. Mixing the two
    # is what previously broke the Linux hosts: every host was pointed at
    # nixpkgs-24.11-darwin to make dol-amroth work.
    #
    # Kept ALIGNED with the Linux release (26.05). Darwin sat on 24.11 while
    # Linux moved to 26.05, which meant the two halves of this flake were 18
    # months apart and dol-amroth was quietly running an unmaintained release.
    nixpkgs-darwin.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";

    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/nix-darwin-26.05";
      inputs.nixpkgs.follows = "nixpkgs-darwin";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixos-raspberrypi = {
      # Pin the 2026-08-01 default-branch tip: 67616c2 makes the matched Pi
      # vendor kernel/firmware bundle default to 6.18.39. A full rev keeps the
      # direct-NVMe boot contract reviewable instead of drifting with upstream.
      url = "github:nvmd/nixos-raspberrypi/67616c24ed74573750f4864abfc358296a077466";
    };

    # nardol's private tooling: the Stash and Jellyfin modules (plus the phasher
    # package) live there because their secrets are out of band — nardol has no
    # sops, and the values sit in that repository's stash/secrets/, materialised
    # to /run at boot. Fetched over SSH, so every fetcher needs read access:
    #   - the Mac uses the operator's account key (gh auth, ssh protocol);
    #   - nardol and CI use a read-only deploy key for that repository
    #     (nardol: ~/.ssh/nardol-tools_deploy; CI: NARDOOL_TOOLS_DEPLOY_KEY,
    #     loaded in .github/workflows/flake-check.yml).
    # See the nardol-tools README and its docs/runbook-stash-jellyfin.md.
    nardol-tools.url = "git+ssh://git@github.com/EdgarSaldivar/nardol-tools";
  };

  outputs =
    inputs@{ nixpkgs, nix-darwin, ... }:
    let
      inherit (import ./lib/mkHost.nix { inherit inputs; }) mkNixos;
      lib = nixpkgs.lib;

      # The Mac this is usually driven from. `nix fmt` and local runs use it.
      devSystem = "aarch64-darwin";
      devPkgs = nixpkgs.legacyPackages.${devSystem};

      # ⛔ The check suite MUST be exposed for every system CI runs on.
      #
      # `nix flake check` only checks the CURRENT system's outputs. For most of
      # this repository's life the suite existed solely under aarch64-darwin, so
      # a Linux CI job would have requested `checks.x86_64-linux`, found nothing,
      # and reported green having run no invariant at all. That is worse than no
      # CI, because it manufactures confidence — exactly the trap this parity
      # check was added to prevent.
      #
      # The .github/workflows/flake-check.yml `parity` job asserts both systems
      # expose the SAME check names, so a contract cannot be added to one
      # platform and silently skipped on the other.
      checkSystems = [
        "aarch64-darwin"
        "x86_64-linux"
      ];
      forAllCheckSystems = lib.genAttrs checkSystems;
    in
    rec {
      nixosConfigurations = {
        nardol = mkNixos {
          system = "x86_64-linux";
          modules = [ ./hosts/nixos/nardol ];
        };

        # Ported to 26.05 on 2026-07-30 as part of the raz-server -> NixOS
        # rebuild. Real hardware (ASRock Rack X570D4U / 5950X), not the old VM
        # skeleton. See hosts/nixos/minas-tirith/disko.nix before any disk work:
        # nine of its ten drives are live ZFS pool members.
        minas-tirith = mkNixos {
          system = "x86_64-linux";
          modules = [ ./hosts/nixos/minas-tirith ];
        };

        # GMKtec NucBox G10 Frigate host. The internal AirDisk NVMe is the sole
        # install target; its external Sabrent recording SSD is mount-only.
        osgiliath = mkNixos {
          system = "x86_64-linux";
          modules = [ ./hosts/nixos/osgiliath ];
        };

        # A friend's PC at his house (RTX 3090 + RTX A4000), managed entirely
        # from here: the fleet's always-on inference host. The Intel 660p NVMe is
        # its sole install target; see hosts/nixos/edoras/disko.nix.
        edoras = mkNixos {
          system = "x86_64-linux";
          modules = [ ./hosts/nixos/edoras ];
        };

        # Dungeon Scriber's GPU host on the home LAN (RTX 3090 + RTX 3060). Its
        # one NVMe is the sole install target; see hosts/nixos/erelas/disko.nix.
        erelas = mkNixos {
          system = "x86_64-linux";
          modules = [ ./hosts/nixos/erelas ];
        };

        # Raspberry Pi 5. Built through nixos-raspberrypi's OWN `nixosSystem`
        # wrapper (see lib/mkHost.nix `builder`): its board modules only
        # evaluate with the overlays that wrapper injects, and it sets
        # `hostPlatform` itself, so no `system` is passed here.
        #
        # Consequence, stated plainly: this host's package set comes from the
        # framework's nixpkgs pin, NOT this flake's 26.05. That is the only
        # combination upstream tests and binary-caches, and matches what the
        # NixOS-on-Pi-5 wiki independently recommends. pelargir is a
        # single-purpose appliance, so the divergence is contained here.
        pelargir = mkNixos {
          builder = inputs.nixos-raspberrypi.lib.nixosSystem;
          modules = [ ./hosts/nixos/pelargir ];
        };
      };

      darwinConfigurations = {
        dol-amroth = nix-darwin.lib.darwinSystem {
          system = "aarch64-darwin";
          modules = [
            inputs.home-manager.darwinModules.home-manager
            ./hosts/darwin/dol-amroth
          ];
        };
      };

      # -----------------------------------------------------------------------
      # Exports for host flakes that live outside this repository.
      # -----------------------------------------------------------------------
      # The modules are the shared fleet pieces such a host imports by reference
      # instead of by copy. `lib.mkHost` is exported below, outside this `rec`
      # set, where an attribute named `lib` would shadow nixpkgs' lib.
      nixosModules = {
        fleet-disk-health = ./modules/nixos/fleet/disk-health.nix;
        user-edgar = ./users/edgar/default.nix;
      };

      formatter.${devSystem} = devPkgs.nixfmt-rfc-style;

      # -----------------------------------------------------------------------
      # checks — invariants that must hold on EVERY change. `nix flake check`.
      # -----------------------------------------------------------------------
      # These exist because the most dangerous things in this repo were verified
      # by hand, repeatedly, and a hand check is only as good as the last person
      # who remembered to run it. These checks encode a mistake that was
      # actually made here.
      checks = forAllCheckSystems (
        system:
        import ./checks {
          inherit lib nixosConfigurations darwinConfigurations;
          pkgs = nixpkgs.legacyPackages.${system};
        }
      );

      # -----------------------------------------------------------------------
      # packages — artifacts an OPERATOR renders and applies by hand.
      # -----------------------------------------------------------------------
      # `traefik-canary` is the ingress-maintenance canary from
      # docs/runbooks/minas-tirith/ingress-maintenance.md. It is deliberately NOT in
      # the k3s auto-deploy list, so nothing else would keep it current -- and it
      # duly drifted, carrying its own hand-copied Cloudflare range list until
      # 2026-08-16. Rendering it from the same expression that renders production is
      # what stops a canary from testing something production is not doing.
      packages = forAllCheckSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          traefik-canary =
            (import ./hosts/nixos/pelargir/minas-traefik-manifest.nix { inherit lib pkgs; }).canary;
        }
        # Amon Dîn ships as packages, not only as a nix-darwin module, so it can
        # be installed with `nix profile install` or run with `nix run` on a Mac
        # that does not run nix-darwin — which is dol-amroth's actual state, its
        # last activation being 2025-04-05 on nixpkgs 24.11. See pkgs/amon-din.nix.
        // lib.optionalAttrs (lib.hasSuffix "darwin" system) (import ./pkgs/amon-din.nix { inherit pkgs; })
      );
    }
    // {
      # lib/mkHost.nix itself: a consumer passes its OWN inputs, so `inputs.self`
      # (and therefore system.configurationRevision) names the consumer's
      # revision, not this one.
      lib.mkHost = import ./lib/mkHost.nix;
    };
}
