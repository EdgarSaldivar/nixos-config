# erelas — hardware inventory.
#
# GPU 0 : RTX 3090, GA102, 24 GiB GDDR6X; default power limit 420 W.
# GPU 1 : RTX 3060 12 GiB, GA106, GDDR6.
#         Both full UUIDs are recorded at first boot.
# CPU   : AMD EPYC 7532 (Zen 2 "Rome", 32C/64T, 200 W TDP, SP3). Rome defaults
#         to NPS1, one NUMA node, so containers need no CPU pinning per GPU.
# Board : ASRock Rack EPYCD8 (SP3, PCIe 3.0, AST2500 BMC). Designed for EPYC
#         7001; its BIOS already boots this 7532 (owner, 2026-12-09). Its slots mix
#         x16 and x8 electrically: both GPUs belong in x16 ones (runbook
#         section 6 checks the link width). ECC memory, so amd64_edac reports
#         corrected errors and rasdaemon records them (./recovery.nix).
# RAM   : 256 GiB ECC, 4 x 64 GiB: 4 of the CPU's 8 channels, so half its
#         memory bandwidth. Irrelevant to GPU inference; it would matter for
#         CPU-offloaded MoE experts.
# PSU   : 850 W. At the ceilings in ./power-cap.nix the host peaks near 700 W;
#         both cards at stock under load would not fit (see that file).
# Root  : Toshiba XG5 NVMe, KXG50ZNV512G, serial Y75B53JQK5YS, 512 GB, TLC
#         with DRAM. The only disko-managed device; see ./disko.nix.
#         Pin workloads by UUID, never by index: PCI order can change.
#
# ⛔ PARTLY PROVISIONAL. The board model, BIOS, NICs, RAM and full GPU UUIDs
# are probed on first boot (`nixos-generate-config --no-filesystems
# --show-hardware-config`, lspci, dmidecode, `nvidia-smi -L`) and recorded here
# as a follow-up change, as edoras's was. Until then the initrd carries the
# generic storage and USB drivers. No kvm module: nothing here runs VMs.
{
  config,
  lib,
  modulesPath,
  ...
}:
{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  boot.initrd.availableKernelModules = [
    "xhci_pci"
    "ahci"
    "nvme"
    "usbhid"
    "usb_storage"
    "sd_mod"
  ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [ ];
  boot.extraModulePackages = [ ];

  hardware.enableRedistributableFirmware = true;
  hardware.cpu.amd.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

  swapDevices = [ ];
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
