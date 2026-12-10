# erelas — destructive layout for its one NVMe only.
#
# `device` is the name the NVMe has once it sits in erelas's M.2 slot. The
# install runs on nardol with the drive in a USB enclosure, where that name
# does not exist, so docs/runbooks/erelas/install.md overrides it for that one
# run (`disko-install --disk root /dev/disk/by-id/usb-...`) after matching the
# USB device by size, model and serial.
#
# That override is why the pin is enforced by checks/erelas-disko-targets.nix,
# which evaluates the committed config, rather than by an assertion here: an
# assertion on `device` would also reject the runbook's override.
#
# The drive: Toshiba XG5, KXG50ZNV512G, serial Y75B53JQK5YS, 512 GB, read
# through the enclosure's ASMedia bridge on nardol on 2026-12-09
# (`smartctl -i -d sntasmedia`; runbook section 1). The enclosure itself
# reports a generic serial, AAAABBBB0013, which proves nothing. The in-PC
# by-id name is udev's model-and-serial form; boot mounts by partlabel, so a
# difference there could not stop a boot, and first boot confirms it
# (`ls /dev/disk/by-id/ | grep nvme-`).
#
# No LUKS: owner decision 2026-12-09 (see ./secrets.nix).
{ config, ... }:
let
  rootDisk = "/dev/disk/by-id/nvme-KXG50ZNV512G_TOSHIBA_Y75B53JQK5YS";
in
{
  disko.devices.disk.root = {
    device = rootDisk;
    type = "disk";
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          priority = 1;
          name = "ESP";
          size = "2G";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };

        root = {
          priority = 2;
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            extraArgs = [
              "-L"
              "nixos-root"
              "-m"
              "1"
            ];
            mountpoint = "/";
            mountOptions = [
              "noatime"
              "errors=remount-ro"
              "nodiscard"
            ];
          };
        };
      };
    };
  };

  assertions = [
    {
      assertion = builtins.attrNames config.disko.devices.disk == [ "root" ];
      message = "erelas: disko must declare exactly its one NVMe as disk.root";
    }
    {
      assertion = !(config.disko.devices ? zpool) || config.disko.devices.zpool == { };
      message = "erelas: disko must not declare a zpool";
    }
  ];
}
