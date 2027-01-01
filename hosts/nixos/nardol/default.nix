# nardol — Ryzen 9 5950X, 125GB RAM, RTX 4090, ASRock X570 Taichi.
# Primary: headless game streaming. A future cluster role, if a concrete batch
# workload justifies it, is a tainted on-demand k3s agent. This intermittently
# powered host must not become a control-plane or datastore quorum member.
#
# Named for the beacon of Gondor; siblings would be amon-din, eilenach,
# erelas, min-rimmon, calenhad, halifirien.
{
  config,
  pkgs,
  inputs,
  ...
}:
{
  imports = [
    ./disko.nix
    ./hardware-configuration.nix
    ./boot.nix
    ./disk-guard.nix
    # Hardware watchdog, reboot on panic or hard lockup, machine-check records.
    ./recovery.nix
    # Cores stay out of their deepest idle state; a workaround for idle freezes.
    ./cpu-idle.nix
    # Games on the 4090 (`games` in lib/gpu-seats.nix), and the Mac's microphone in them.
    ../../../modules/nixos/games
    ./client-microphone.nix

    ../../../modules/nixos/roles/game-streaming-docker.nix
    ../../../modules/nixos/fleet/disk-health.nix
    # ⛔ NO AUTOMATIC SLEEP. nardol never suspends itself; the owner decided it.
    #
    # The idle-suspend loop was switched off on 2026-09-26 after it suspended
    # long unattended GPU jobs mid-run, and removed for good on 2026-10-29.
    # Long training runs and the runtime GPU unlock (applied by hand, gone
    # after a power-off) need the box to stay up, and a few idle watts are not
    # worth a lost run. checks/nardol-gaming-contract.nix keeps it gone. A
    # manual `systemctl suspend` still works, so the resume wiring and
    # wake-on-LAN below stay.
    ./inference.nix
    ./fan-curve.nix
    ./inference-lease.nix
    ../../../modules/nixos/fleet/gpu-seats.nix
    ../../../modules/nixos/fleet/gpu-serve.nix
    # Holds off a sleep while the model answers someone.
    ./inference-inhibit.nix
    # Off unless nardol.dungeonScriberWorker.enable; see its header.
    ./dungeon-scriber-worker.nix
    # The archive enclosure and its SMB share; optional to the boot.
    ./archive.nix
    # A 1 TB NVMe for models and job output; also optional to the boot.
    ./scratch.nix
    # The archive's two organisers, over the same pool. Private modules from
    # the nardol-tools input (its README documents the fetch setup); their
    # secrets materialise out of band at /run/secrets-stash, because nardol
    # has no sops.
    inputs.nardol-tools.nixosModules.stash
    inputs.nardol-tools.nixosModules.jellyfin
    ../../../modules/nixos/fleet/nvidia-headless.nix
    # Full-rate tensor cores on the 4090: loads gpu_unlock in the initrd before
    # NVIDIA binds the card. Non-fatal; a power-off reverts to stock.
    ./gpu-unlock.nix

    ../../../users/edgar
  ];

  # 32-bit graphics userspace for Steam/Proton under Wolf.
  fleet.nvidiaHeadless = {
    enable = true;
    enable32Bit = true;
  };

  fleet.games.eglantine = {
    enable = true;
    image = "ghcr.io/edgarsaldivar/nardol-eglantine-wolf@sha256:8cbd038f81b10aed4a60584bf6a300d13ad4df901330b3d14e4a376f88f7a17f";
  };

  assertions = [
    {
      assertion =
        config.fileSystems."/".device == "/dev/mapper/nardol-root" && !(config.fileSystems ? "/srv");
      message = "nardol: Wolf state under /srv requires the encrypted root filesystem.";
    }
  ];

  networking.hostName = "nardol";
  networking.useNetworkd = true;
  networking.useDHCP = true;

  # Disk telemetry is Nardol's only fleet role. This does not enable k3s; the
  # first activation requires one interactive `sudo tailscale up` login.
  # Inference on the 4090. Swapping models is `model` + `quantization` here;
  # everything else in hosts/nixos/nardol/inference.nix is derived.
  nardol.inference = {
    enable = true;
    # The engine is per profile now: lib/inference-profiles.nix.
  };

  # The card's state for the Amon Dîn menu (lib/gpu-seats.nix), read-only.
  fleet.gpuSeats = {
    enable = true;
    seats.nardol-4090 = {
      inferenceUnit = "docker-${config.nardol.inference.containerName}.service";
      healthUrl = "http://127.0.0.1:${toString config.nardol.inference.port}/health";
      servingFile = "/run/nardol-inference/serving";
      gamingUnit = "nardol-gaming.target";
    };
  };

  # The card's training queue. It stops the model for a run and waits for games;
  # modules/nixos/games stops it, after it has saved, when a game starts.
  fleet.gpuServe = {
    enable = true;
    external.nardol-4090 = {
      unit = "docker-${config.nardol.inference.containerName}";
      publish = toString config.nardol.inference.port;
      # By its installed path: it calls seatctl, so each cannot hold the other's.
      switch = "/run/current-system/sw/bin/nardol-model";
      default = (import ../../../lib/inference-profiles.nix).default;
      inherit (config.fleet.games) gate;
    };
  };

  # Quieter fans, programmed into the Super I/O chip so nothing has to run to
  # keep them that way. Measured 2026-09-17: 40% off the CPU cooler and half off
  # the case fans for two degrees. See ./fan-curve.nix for why the stock curve
  # was loud — it chased a 50 C target on a CPU that idles at 51 C.
  nardol.fanCurve.enable = true;

  # Disabled by the owner until explicitly re-enabled (2026-10-12). Keeping
  # this in the host config removes the worker and its resume timer on deploy,
  # so neither a reboot nor a later switch brings it back. Its host files in
  # ~/dungeon-scriber-worker remain available for re-enabling.
  nardol.dungeonScriberWorker.enable = false;

  fleet.diskHealth = {
    enable = true;
    hostId = "nardol";
  };
  fleet.metrics.enable = true;
  # The RTL8125 supports magic-packet wakeup, but firmware enablement alone does
  # not guarantee that the driver leaves it armed at shutdown. Match the same
  # immutable MAC used by the initrd instead of relying on a predictable name.
  # ⛔ THIS SETTING ALONE DOES NOT MAKE THE MACHINE WAKE, AND IT LOOKS LIKE IT DOES.
  #
  # `WakeOnLan = "magic"` arms the NIC *while Linux is running*. Whether the board
  # keeps standby power on the PCIe bus after poweroff is a FIRMWARE decision this
  # file cannot reach. Verified from two independent senders on 2026-09-12 — a
  # Wi-Fi host broadcasting to 10.0.0.255:9 and 255.255.255.255:9/7, and pelargir
  # wired on the same L2 segment — that a powered-off nardol does not respond to a
  # magic packet at all: its neighbour entry goes STALE and arp-scan finds nothing.
  #
  # Nothing in the repository could have caught that. The option is set here, and
  # checks/nardol-gaming-contract.nix pins it, and the mutation harness proves that
  # check throws when it is removed. All of that is true and none of it reaches the
  # BIOS. Configuration correctness is not hardware enablement.
  #
  # Before depending on wake-on-LAN, confirm in firmware:
  #   ErP Ready / ErP Mode          -> Disabled   (cuts PCIe standby power in S5)
  #   Power On By PCI-E / Wake on PCIe -> Enabled
  #   Deep Sleep / Deep S5          -> Disabled
  # and on a running system that the driver actually armed it:
  #   ethtool eth0 | grep Wake-on    -> must be `g`, not `d`
  #
  # ⚠️ S3 and S5 wake are DIFFERENT firmware paths. ErP typically disables the S5
  # path while leaving S3 working, so proving one proves nothing about the other.
  # Test both. Switching the machine off at the PSU or a smart plug removes standby
  # power entirely and defeats wake-on-LAN regardless of every setting above.
  systemd.network.links."10-nardol-rtl8125-wake" = {
    matchConfig.MACAddress = "1c:86:0b:3f:08:53";
    linkConfig = {
      WakeOnLan = "magic";

      # ⛔ Name is DECLARED here, not inherited by accident.
      #
      # nardol does not set net.ifnames=0, so predictable naming is on and udev
      # computes ID_NET_NAME_PATH=enp9s0 for this card. The interface is
      # nevertheless `eth0`, for a subtle reason: a matching .link file with no
      # NamePolicy means NO renaming, so the kernel name survives. This file was
      # written for WakeOnLan and was silently deciding the interface name as a
      # side effect.
      #
      # ⚠️ That matters because the VBAN firewall rule in client-microphone.nix matches
      # `-i eth0`. Adding a NamePolicy here, or deleting this link, renames the card
      # to enp9s0 and that rule stops matching -- silently: iptables accepts the
      # rule, it simply never fires, VBAN packets fall through to
      # nixos-fw-log-refuse, and the microphone just does not work.
      #
      # Cross-review flagged that rule as already broken on 2026-08-22. It is not --
      # verified on the live host, eth0 carries the expected MAC -- but it was
      # relying on an undeclared side effect. Now it is declared.
      Name = "eth0";
    };
  };
  environment.systemPackages = with pkgs; [
    ethtool
    nvme-cli
    smartmontools
  ];

  # Match Triforce and Wolf's existing UID/GID contract so selectively restored
  # saves remain writable and future persistent service data never depends on
  # allocator order.
  users.groups.edgar.gid = 1000;
  users.users.edgar = {
    uid = 1000;
    group = "edgar";
    extraGroups = [
      "docker"
      "uinput"
    ];
  };

  boot.loader.systemd-boot = {
    enable = true;
    configurationLimit = 10;
    editor = false;
  };
  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.efi.efiSysMountPoint = "/boot";

  # (decision made — see below)
  #
  # users/edgar sets `mutableUsers = false` and no password, so edgar can log
  # in over SSH by key but cannot run sudo — there is no password to enter.
  # Pick one:
  #
  #   a) set users.users.edgar.hashedPasswordFile from sops (preferred), or
  #   b) uncomment the line below to drop the sudo password requirement.
  #
  # RESOLVED 2026-07-30, option (b). nardol has no sops secret, so edgar had no
  # password and `wheelNeedsPassword = true` meant sudo was IMPOSSIBLE — the host
  # was exported in a state where its only user could log in and then do nothing.
  # This matches minas-tirith, where access is key-only and sudo is passwordless.
  # If nardol ever gets a sops password, prefer option (a) and drop this.
  security.sudo.wheelNeedsPassword = false;

  # Never change this after the first build; it pins state-migration
  # behaviour, it is not a version to keep current.
  system.stateVersion = "26.05";
}
