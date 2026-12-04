# nardol — /srv/scratch: a 1 TB NVMe for AI models and job output.
#
# Samsung 970 EVO 1TB (S467NX0KC10934E), one ext4 partition labelled
# `nardol-scratch`, formatted by hand on 2026-12-03. Deliberately outside disko:
# disko.nix guards the WD_BLACK as its only target, so a reinstall never touches
# this drive.
#
# Not encrypted and not backed up. Keep only what can be downloaded or made again
# here; private data belongs on the encrypted root.
#
# ⛔ `nofail`: a missing drive costs the scratch space, never the boot. The
# filesystem's root directory is owned by edgar, while the mountpoint underneath
# is root's, so with the drive absent an unprivileged job gets "permission denied"
# instead of quietly filling the OS disk. Root (and Docker) is not stopped by that.
{
  fileSystems."/srv/scratch" = {
    device = "/dev/disk/by-label/nardol-scratch";
    fsType = "ext4";
    options = [
      "noatime"
      "nodev"
      "nosuid"
      "errors=remount-ro"
      "nofail"
      "x-systemd.device-timeout=10s"
    ];
  };

  fleet.metrics.extraFilesystems = [ "/srv/scratch" ];
}
