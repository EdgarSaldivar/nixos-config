# minas-tirith — the media/storage host at the remote site (formerly raz-server).
#
# Rebuilt 2026-07-30 from the old QEMU-VM skeleton onto real hardware, after the
# openSUSE btrfs root failed unrecoverably (`parent transid verify failed` on
# both DUP metadata copies — lost writes from 100 unclean shutdowns on a
# consumer NVMe with no power-loss protection).
#
# ⚠️  READ ./disko.nix BEFORE TOUCHING ANYTHING DISK-RELATED.
#     Nine of this machine's ten drives are live ZFS pool members holding ~98 TB,
#     all behind one Adaptec SAS HBA. Only the NVMe may ever be partitioned.
{ ... }:
{
  imports = [
    ./hardware-configuration.nix
    ./disko.nix
    ./boot.nix
    ./base.nix
    ./networking.nix
    ./hardware-health.nix
    ./backup-root-data.nix
    ./household/backup
    ./zfs.nix
    ./power.nix
    ./containers.nix
    ./k3s.nix
    ./k3s-gpu.nix
    ./scrutiny.nix
    ./beszel-hub.nix
    ./pincollector-training.nix
    ./dungeon-scriber.nix
    ./monitoring.nix
    ./media-optimizer.nix
    ./traefik-routes.nix
    ./websites.nix
    ./secrets.nix
    ./backup-receiver.nix
    ../../../modules/nixos/fleet/disk-health.nix
    ../../../modules/nixos/fleet/log-retention.nix
    ../../../users/edgar/default.nix
  ];

  # PinCollector's privacy page promises 30 days; checks/log-retention.nix holds it.
  fleet.logRetention.enable = true;

  fleet.diskHealth = {
    enable = true;
    hostId = "minas-tirith";
  };

  fleet.metrics = {
    enable = true;
    extraFilesystems = [
      "/storage"
      "/storage2"
    ];
  };
}
