# What each GPU on this host is doing, as read-only JSON for the Amon Dîn menu.
#
# The cards themselves are data in lib/gpu-seats.nix; a host adds what runs on
# them through `fleet.gpuSeats.seats.<id>`. A card with nothing added still
# reports free, a held job lock, or whatever program is using it.
#
# ⛔ TAILNET ONLY, AND READ ONLY. The port has no login, so it opens on
# tailscale0 alone and the service has no endpoint that changes anything.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet.gpuSeats;
  data = import ../../../lib/gpu-seats.nix;
  here = lib.filter (s: s.host == config.networking.hostName) data.seats;
  ids = map (s: s.id) here;
  seatd = pkgs.callPackage ../../../pkgs/gpu-seatd { };
  dataRoot = config.virtualisation.docker.daemon.settings.data-root or "/var/lib/docker";
  seatsFile = pkgs.writeText "gpu-seats.json" (
    builtins.toJSON {
      host = config.networking.hostName;
      dockerRoot = dataRoot;
      inherit (cfg) historyFile;
      seats = map (
        s:
        {
          inherit (s)
            id
            card
            uuid
            locks
            ;
        }
        // lib.filterAttrs (_: v: v != null) (cfg.seats.${s.id} or { })
      ) here;
    }
  );
  text =
    description:
    lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      inherit description;
    };
in
{
  options.fleet.gpuSeats = {
    enable = lib.mkEnableOption "the read-only GPU status service";
    historyFile = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Where changes to this host's cards are noted, one per line.";
    };
    seats = lib.mkOption {
      default = { };
      description = "What this host runs on each of its cards, by id from lib/gpu-seats.nix.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            inferenceUnit = text "The systemd unit that serves a model on this card.";
            healthUrl = text "Answers 200 once that model is ready.";
            profile = text "The profile that unit always serves.";
            servingFile = text "Where the unit's launcher records the profile it started, when it can vary.";
            choiceFile = text "Where the card's choice is kept, with what it replaced and when it ends beside it.";
            trainFile = text "Where the training queue records the run that has this card.";
            trainDir = text "The training queue's own folder, for what is waiting or paused.";
            runsDir = text "Folders with a run.sh, offered in the menu to start.";
            gamingUnit = text "The systemd unit that is active while games own this card.";
          };
        }
      );
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = here != [ ];
        message = "fleet.gpuSeats: ${config.networking.hostName} has no card in lib/gpu-seats.nix";
      }
      {
        assertion = lib.all (id: lib.elem id ids) (lib.attrNames cfg.seats);
        message = "fleet.gpuSeats.seats names a card that is not this host's in lib/gpu-seats.nix";
      }
    ];

    systemd.services.gpu-seatd = {
      description = "Read-only GPU status for Amon Dîn";
      wantedBy = [ "multi-user.target" ];
      after = [
        "network.target"
        "nvidia-persistenced.service"
      ];
      path = [ config.systemd.package ];
      serviceConfig = {
        ExecStart = lib.escapeShellArgs [
          "${seatd}/bin/gpu-seatd"
          "--listen"
          "0.0.0.0:${toString data.port}"
          "--config"
          "${seatsFile}"
          "--nvidia-smi"
          "${config.hardware.nvidia.package.bin}/bin/nvidia-smi"
        ];
        Restart = "always";
        RestartSec = "10s";
        # Root, because lock files sit in a 0700 home and container names under
        # Docker's root-only state. Everything it can reach is read-only, and
        # /tmp is the real one because one job lock lives there.
        ProtectSystem = "strict";
        ProtectHome = "read-only";
        NoNewPrivileges = true;
        CapabilityBoundingSet = [
          "CAP_DAC_READ_SEARCH"
          "CAP_SYS_PTRACE"
        ];
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        SystemCallArchitectures = "native";
        MemoryMax = "256M";
      };
    };

    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ data.port ];
  };
}
