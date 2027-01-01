# Stream games from one GPU of this machine (Wolf, from Games on Whales).
#
# Import this on a machine and give one of its cards `games = true` in
# lib/gpu-seats.nix. Play then works on that card from Amon Dîn, whatever else
# it serves or trains: ./handover.nix stops that for a game and brings it back.
#
# ⛔ ONE CARD PER MACHINE. Wolf listens on fixed ports of the host's own network,
# so a machine runs one Wolf, and that one draws and encodes on one card.
#
# Units are named after the machine (nardol-gaming.target). Images, and the
# files under /etc/nardol that the app list mounts, keep nardol's name
# everywhere: both are part of the reviewed app list (./wolf-validator.nix).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet.games;
  imageConfigPolicy = import ./wolf/image-config-policy.nix {
    inherit config lib pkgs;
  };
  containerGpuRuntime = import ./wolf/container-gpu-runtime.nix {
    inherit config lib pkgs;
    inherit (cfg) renderNode;
    inherit only;
    inherit (imageConfigPolicy)
      wolfContainerStatePath
      wolfHostStatePath
      wolfImage
      wolfImagePins
      ;
  };
  here =
    lib.filter (s: s.host == config.networking.hostName)
      (import ../../../lib/gpu-seats.nix).seats;
  playing = lib.filter (s: s.games or false) here;
  seat = lib.findFirst (s: s.id == cfg.card) null here;
  # Wolf asks for every NVIDIA card when it starts a game, so on a machine with
  # more than one, its container runtime is told what "every" means there.
  only = if lib.length here > 1 && seat != null then seat.uuid else null;
in
{
  imports = [
    ../fleet/gpu-seats.nix
    ../fleet/gpu-serve.nix
    ../fleet/nvidia-headless.nix
    ../roles/game-streaming.nix
    ./handover.nix
  ];

  options.fleet.games = {
    name = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = config.networking.hostName;
      defaultText = lib.literalMD "the machine's name";
      description = "What this machine's gaming units start with.";
    };
    title = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default =
        lib.toUpper (lib.substring 0 1 cfg.name) + lib.substring 1 (lib.stringLength cfg.name) cfg.name;
      defaultText = lib.literalMD "the machine's name with a capital";
      description = "The same, for descriptions.";
    };
    card = lib.mkOption {
      type = lib.types.str;
      default = (lib.head (playing ++ [ { id = ""; } ])).id;
      defaultText = lib.literalMD "this machine's card with `games = true` in lib/gpu-seats.nix";
      description = "The card games run on.";
    };
    renderNode = lib.mkOption {
      type = lib.types.str;
      default = "/dev/dri/renderD128";
      example = "/dev/dri/by-path/pci-0000:81:00.0-render";
      description = ''
        That card's graphics device. With more than one card, name it by its PCI address:
        the numbers do not follow the order of the cards, and can change.
      '';
    };
    streamName = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9 -]+";
      default = "Wolf";
      description = ''
        What Moonlight calls this machine. Read when Wolf's settings are first
        made; a name already there is kept.
      '';
    };
    gate = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      default = [
        "${pkgs.bash}/bin/bash"
        "${./inference-gaming-gate.sh}"
        "${pkgs.systemd}/bin/systemctl"
        cfg.name
      ];
      defaultText = lib.literalMD "a command that fails while a game has the card";
      description = "For a model server's ExecCondition: fails while a game has or is taking the card.";
    };
    eglantine = {
      enable = lib.mkEnableOption "the dedicated Eglantine Wolf app";
      image = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "ghcr.io/example/nardol-eglantine@sha256:<64 hex digits>";
        description = "Reviewed, published image digest. No default artifact is assumed.";
      };
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = seat != null && lib.length playing <= 1;
          message = "fleet.games: exactly one card of ${cfg.name} needs `games = true` in lib/gpu-seats.nix";
        }
        {
          assertion = seat == null || !(seat ? noGames);
          message = "fleet.games: no games on ${cfg.card}: ${seat.noGames or ""}";
        }
        {
          assertion = only == null || lib.hasPrefix "/dev/dri/by-path/" cfg.renderNode;
          message = "fleet.games: with more than one card, name the card's graphics device by its PCI address (renderNode)";
        }
        {
          assertion = only == null || config.hardware.nvidia-container-toolkit.device-name-strategy == "uuid";
          message = "fleet.games: with more than one card, containers must name them by UUID (device-name-strategy)";
        }
      ];

      # Steam and Proton need the 32-bit graphics userspace.
      fleet.nvidiaHeadless.enable32Bit = true;

      # What the card's other modules need to know about its games.
      fleet.gpuSeats.seats.${cfg.card}.gamingUnit = "${cfg.name}-gaming.target";
      fleet.gpuServe.games.${cfg.card} = { inherit (cfg) name gate; };

      environment.etc."nardol/valheim-launch" = {
        source = ./wolf/valheim-launch.sh;
        mode = "0555";
      };
      environment.etc."nardol/sway-game-focus.conf" = {
        source = ./wolf/sway-game-focus.conf;
        mode = "0444";
      };
      # Mounted into Steam everywhere. A machine that takes a client's
      # microphone says here which source that is.
      environment.etc."nardol/wolf-client-mic.sh" = {
        text = lib.mkDefault "# No client microphone on this machine.\n";
        mode = "0444";
      };

      # Wolf uses host networking. Expose only its documented GameStream ports;
      # there is no blanket trusted interface or Docker-published-port bypass.
      networking.firewall = {
        allowedTCPPorts = [
          47984 # HTTPS
          47989 # HTTP / pairing
          48010 # RTSP
        ];
        allowedUDPPorts = [
          47999 # control
          48100 # video
          48200 # audio
        ];
      };
    }
    imageConfigPolicy.configuration
    containerGpuRuntime.configuration
    (import ./wolf/readiness-assertions.nix {
      inherit config lib pkgs;
      inherit (cfg) name title renderNode;
      inherit only;
      inherit (containerGpuRuntime)
        docker
        nvidiaAllocatorHostPath
        nvidiaEglVendorFile
        nvidiaSmi
        nvrtcLib
        ;
      inherit (imageConfigPolicy)
        validateWolfConfig
        wolfConfigData
        wolfConfigImageLines
        wolfConfigPolicy
        ;
    })
  ];
}
