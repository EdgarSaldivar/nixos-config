# edoras — a friend's PC at his house, run entirely by the fleet owner: RTX 3090
# + RTX A4000. Planned role: the fleet's always-on inference host (Pinstellation
# readers and recognition, a fleet chat endpoint, the Dungeon Scriber worker).
#
# This is the foundation only: identity, network, remote recovery and the
# NVIDIA driver. No workload runs here yet; each one arrives in its own change.
#
# ⛔ NOBODY ON SITE CAN HELP. The owner of the hardware is not technical and has
# no access, and there is no BMC. Every choice below assumes the box must come
# back by itself: no disk encryption (nothing could answer a passphrase
# prompt), a watchdog, reboot on panic, and BIOS power-on after AC loss. See
# docs/runbooks/edoras/install.md for the on-site checklist.
#
# Not a k3s node: an endpoint needs no scheduling, and an agent at a third site
# would make pelargir, the only control plane, reach into someone else's house.
{ pkgs, ... }:
{
  imports = [
    ./hardware-configuration.nix
    ./disko.nix
    ./boot.nix
    ./system.nix
    ./wifi.nix
    ./recovery.nix
    ./secrets.nix
    # Where ./vram-temp.nix sat before it graduated: import order is kernel
    # parameter order, and moving it reorders the boot entry.
    ../../../modules/nixos/fleet/vram-temp.nix
    ./gpu-unlock.nix
    ./power-cap.nix
    ./cpu-power-cap.nix
    ./cooler-watch.nix
    ../../../modules/nixos/fleet/rtx3090-fan-curve.nix
    ./rgb-off.nix
    ./inference.nix
    ../../../modules/nixos/fleet/nvidia-headless.nix
    ../../../modules/nixos/fleet/gpu-seats.nix
    ../../../modules/nixos/fleet/gpu-serve.nix
    ../../../modules/nixos/fleet/disk-health.nix
    ../../../users/edgar
  ];

  # Inference only, no games: the 32-bit graphics userspace stays off.
  fleet.nvidiaHeadless.enable = true;

  # The RTX 3090's GDDR6X junction temperature, which NVML does not report;
  # ./power-cap.nix and the fan curve are set from it.
  fleet.vramTemp.enable = true;
  fleet.rtx3090FanCurve.enable = true;

  # The Beszel agent for the hub on minas-tirith (tailscale0 only), plus btop
  # with NVML, nvtop and glances: the same diagnostics every fleet host has.
  fleet.metrics.enable = true;

  # Both cards' state for the Amon Dîn menu (lib/gpu-seats.nix), read-only.
  fleet.gpuSeats.enable = true;

  # Both cards' models and the 3090's training queue (lib/seat-models.nix).
  fleet.gpuServe = {
    enable = true;
    modelRoot = "/srv/inference";
    after = [ "rtx3090-power-cap.service" ];
  };

  # SMART into the fleet's Scrutiny on minas-tirith over the tailnet, as nardol
  # does: the 660p is QLC and its wear should be visible from home.
  fleet.diskHealth = {
    enable = true;
    hostId = "edoras";
  };

  # Hardware tools nardol carries, for a box nobody can look at in person.
  environment.systemPackages = with pkgs; [
    ethtool
    nvme-cli
    smartmontools
  ];
}
