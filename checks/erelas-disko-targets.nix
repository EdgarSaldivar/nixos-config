{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:

# erelas's only disk is its one NVMe, pinned by the name it has in the PC. The
# install runs with the drive in a USB enclosure on nardol and overrides the
# device for that one run (docs/runbooks/erelas/install.md), so the pin lives
# here, against the committed config, rather than as an assertion in
# hosts/nixos/erelas/disko.nix that the override would also trip.
#
# `expected` stays the placeholder until the runbook's read-only section 1 has
# read the model and serial through the enclosure; the placeholder itself is
# refused, so the host cannot merge with a disk nobody identified. Replace the
# value in `expected`, not the `placeholder` binding. The name must also have
# the in-PC form: an `nvme-` by-id name, never the enclosure's `usb-` one.
let
  disks = nixosConfigurations.erelas.config.disko.devices.disk;
  devices = lib.mapAttrsToList (_: d: d.device) disks;
  placeholder = "/dev/disk/by-id/nvme-SERIAL_NOT_RECORDED";
  expected = [ "/dev/disk/by-id/nvme-KXG50ZNV512G_TOSHIBA_Y75B53JQK5YS" ];
  zpools = nixosConfigurations.erelas.config.disko.devices.zpool or { };
in
if lib.elem placeholder devices then
  throw "erelas disko still targets ${placeholder}: record the NVMe's model and serial (docs/runbooks/erelas/install.md, section 1) in hosts/nixos/erelas/disko.nix and here"
else if lib.any (d: !lib.hasPrefix "/dev/disk/by-id/nvme-" d) devices then
  throw "erelas disko must name the NVMe as it appears in the PC (/dev/disk/by-id/nvme-<model>_<serial>), not ${toString devices}"
else if devices != expected then
  throw "erelas disko would touch ${toString devices} — expected exactly ${toString expected}"
else if zpools != { } then
  throw "erelas declares disko.devices.zpool (${toString (builtins.attrNames zpools)}) — this host has no ZFS"
else
  pkgs.runCommand "erelas-disko-targets-ok" { } "touch $out"
