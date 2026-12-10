# erelas — UEFI boot through systemd-boot. Secure Boot must be OFF in the
# firmware (systemd-boot is unsigned); docs/runbooks/erelas/install.md says so.
{ ... }:
{
  boot.loader = {
    systemd-boot = {
      enable = true;
      configurationLimit = 10;
      editor = false;
    };
    efi = {
      # ⛔ FALSE ON PURPOSE, as on edoras. The install runs on nardol with this
      # NVMe in a USB enclosure, and nardol's NVRAM is the one efibootmgr would
      # write. Without an NVRAM entry the firmware falls back to
      # \EFI\BOOT\BOOTX64.EFI, which bootctl installs as well, so erelas boots
      # from its own disk with no firmware setup beyond the boot order.
      canTouchEfiVariables = false;
      efiSysMountPoint = "/boot";
    };
  };

  boot.tmp.cleanOnBoot = true;
}
