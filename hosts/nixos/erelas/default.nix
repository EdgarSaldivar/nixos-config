# erelas — Dungeon Scriber's GPU host, on the home LAN: RTX 3090 + RTX 3060,
# the owner's own cards.
#
# Named for the fourth beacon of Gondor, the one that takes up Nardol's fire:
# nardol's 4090 has carried Dungeon Scriber's GPU work for development and
# testing, and erelas takes over the always-on part of it.
#
# Planned role: the DS processing worker (job leasing from the DS API over the
# tailnet, ADR 0010) and one fixed vLLM profile, each on its own card and
# pinned by UUID. This is the foundation only: identity, network, recovery,
# the NVIDIA driver and the GPU optimizations that need no UUID (gpu-unlock and
# the power ceilings find the cards by device id and model name). The UUIDs
# exist only once the cards sit in this board, so the workloads arrive in
# follow-up changes, as on edoras.
#
# ⛔ NO DISK ENCRYPTION, by owner decision (2026-12-09); see ./secrets.nix.
#
# Not a k3s node, like edoras: a GPU endpoint needs no scheduling, and the DS
# worker reaches its API by leasing, not through the cluster.
{ pkgs, ... }:
{
  imports = [
    ./hardware-configuration.nix
    ./disko.nix
    ./boot.nix
    ./system.nix
    ./recovery.nix
    ./secrets.nix
    ./gpu-unlock.nix
    ./skip-bad-core.nix
    ./power-cap.nix
    ../../../modules/nixos/fleet/nvidia-headless.nix
    ../../../modules/nixos/fleet/gpu-seats.nix
    ../../../modules/nixos/fleet/gpu-serve.nix
    ../../../modules/nixos/fleet/disk-health.nix
    ../../../modules/nixos/fleet/vram-temp.nix
    ../../../modules/nixos/fleet/rtx3090-fan-curve.nix
    # Games on the 3060 (`games` in lib/gpu-seats.nix). Never on the 3090: its
    # bad core is hidden from CUDA alone (./skip-bad-core.nix).
    ../../../modules/nixos/games
    ../../../users/edgar
  ];

  fleet.nvidiaHeadless.enable = true;

  fleet.games = {
    renderNode = "/dev/dri/by-path/pci-0000:81:00.0-render";
    streamName = "Erelas";
  };

  # The RTX 3090's GDDR6X junction temperature, which NVML does not report.
  # Needed from the first boot: it is what the burn-in watches
  # (docs/runbooks/erelas/install.md), and the power cap is set from it.
  fleet.vramTemp.enable = true;

  # Quieter fans while the 3090 works. Below 60 C the driver keeps them, and it
  # stops them on an idle card; a model is always loaded here, so without that
  # they would never stop.
  fleet.rtx3090FanCurve = {
    enable = true;
    restBelow = 60;
  };

  # The Beszel agent (tailscale0 only), plus btop with NVML, nvtop and glances.
  # The hub on minas-tirith starts polling erelas only once it is named in
  # hosts/nixos/minas-tirith/beszel-systems.nix, after the install.
  fleet.metrics.enable = true;

  # Both cards' state for the Amon Dîn menu (lib/gpu-seats.nix), read-only.
  fleet.gpuSeats.enable = true;

  # The 3090's model server, switchable from that menu (lib/seat-models.nix).
  fleet.gpuServe = {
    enable = true;
    modelRoot = "/srv/vlm-temp/models";
    after = [ "rtx3090-power-cap.service" ];
  };

  # SMART into the fleet's Scrutiny on minas-tirith over the tailnet.
  fleet.diskHealth = {
    enable = true;
    hostId = "erelas";
  };

  environment.systemPackages = with pkgs; [
    ethtool
    nvme-cli
    smartmontools
    # The BMC, in-band (./recovery.nix loads ipmi_devintf); minas carries both.
    ipmitool
    freeipmi
  ];

  # Generic container runtime, not tied to any workload: GPU containers
  # (inference, the Stash VLM test rig) pin by UUID, as edoras does, so a
  # second card added later cannot be grabbed by accident.
  virtualisation.docker = {
    enable = true;
    daemon.settings.log-driver = "journald";
    autoPrune = {
      enable = true;
      dates = "weekly";
      flags = [ "--filter=until=720h" ];
    };
  };
  hardware.nvidia-container-toolkit.device-name-strategy = "uuid";
  users.users.edgar.extraGroups = [ "docker" ];
}
