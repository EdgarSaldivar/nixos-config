# erelas install

erelas is installed from nardol with its NVMe in a USB enclosure, then moved
into the PC on the home LAN. It joins the tailnet on first power-on. The
method is edoras's ([`../edoras/install.md`](../edoras/install.md)); what
differs here is the order: the NVMe's identity is read first, because the
change that declares the host must carry it and be merged before anything is
written (the master-only rule in [`AGENTS.md`](../../../AGENTS.md)).

## 0. Hard stops

- `secrets/erelas.yaml` still decrypts to `PLACEHOLDER` for any value (section 2).
- The host key at `~/Development/secrets/erelas/ssh_host_ed25519_key.pub` does
  not derive to the `host_erelas` recipient in [`.sops.yaml`](../../../.sops.yaml).
- [`disko.nix`](../../../hosts/nixos/erelas/disko.nix) still targets
  `nvme-SERIAL_NOT_RECORDED`, or the device about to be handed to disko is not
  positively that NVMe by size, model and serial (sections 1 and 4). nardol
  also carries its own LUKS NVMe, the 1 TB `/srv/scratch` NVMe and the archive
  pool's USB disks; disko destroys whatever it is given.
- `nardol-gaming.target` is active, or a Wolf session is open. The build and
  the install are heavy on nardol's CPU and disks; wait for the game to end.
  Nothing here switches nardol, and nothing may.

## 1. Read the NVMe's identity on nardol, read-only

Plug the enclosure into a rear USB 3 port on nardol. Inside the enclosure the
by-id name is the bridge's, not the NVMe's, so read what the bridge passes
through:

```sh
ssh nardol 'lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN,FSTYPE,LABEL,MOUNTPOINTS'
ssh nardol 'ls -l /dev/disk/by-id/ | grep usb-'
ssh nardol 'sudo smartctl -i -d sntasmedia /dev/sdX'   # the HIKSEMI enclosure is an ASMedia bridge
```

Exactly one new device on `usb`, nothing on it mounted. Record from `smartctl`
the NVMe's model and serial, and form the name the drive will have in the PC:
`/dev/disk/by-id/nvme-<model with spaces as _>_<serial>` (compare edoras's
`nvme-INTEL_SSDPEKNW010T8_BTNH10350EER1P0B`). Put it in `rootDisk` in
`hosts/nixos/erelas/disko.nix`, replace the placeholder in
`checks/erelas-disko-targets.nix` with it, and fill in the drive's line in
`hardware-configuration.nix`. In the check, replace the value in `expected`,
not the `placeholder` binding; it refuses anything that is not an `nvme-` name.

Also note the bridge's own by-id name (`usb-..._<serial>-0:0`); section 4 hands
it to disko. A bridge often reports its own or a generic serial, so that name is
not proof of anything until it is resolved:

```sh
ssh nardol 'readlink -f /dev/disk/by-id/usb-<bridge>_<serial>-0:0'   # must print exactly /dev/sdX
ssh nardol 'ls -l /dev/disk/by-id/ | grep -c "usb-<bridge>_<serial>-0:0"'   # must be 1
```

Then the usual sequence: PR, local checks green (both systems), merge.

## 2. Secrets gate (on the Mac)

The Tailscale auth key must be one-time, pre-approved and tagged `tag:fleet`.
Put it into the sops file straight from the clipboard, never through a terminal
or a chat:

```sh
cd ~/Development/nixos-config
K=$(mktemp) && nix run nixpkgs#ssh-to-age -- -private-key -i ~/.ssh/id_ed25519 -o "$K" &&
  SOPS_AGE_KEY_FILE="$K" sops -d --output-type json secrets/erelas.yaml |
  python3 -c 'import json,subprocess,sys; d=json.load(sys.stdin); v=subprocess.run(["pbpaste"],capture_output=True,text=True).stdout.strip(); v.startswith("tskey-auth-") or sys.exit("clipboard does not hold a tskey-auth- key"); d["tailscale_auth_key"]=v; print(json.dumps(d))' |
  sops --encrypt --input-type json --output-type yaml --filename-override secrets/erelas.yaml /dev/stdin > secrets/erelas.yaml.new &&
  mv secrets/erelas.yaml.new secrets/erelas.yaml && pbcopy </dev/null; rm -P "$K"; rm -f secrets/erelas.yaml.new
```

Not `sops set --value-stdin`: that flag is newer than the Mac's sops (3.9) and
the one nixpkgs pins. Here the plaintext moves only through pipes, the key
never appears in a command line, a clipboard without a `tskey-auth-` key
leaves the file untouched, and the clipboard is cleared only on success.
`ssh-to-age` is not installed on the Mac; `nix run` supplies it.
That edit is a commit of its own, merged like any other.

Then decrypt through the consumer's path, erelas's own host key, and confirm no
value is a placeholder without printing any of them:

```sh
ssh-to-age -private-key -i ~/Development/secrets/erelas/ssh_host_ed25519_key -o /tmp/erelas.key
SOPS_AGE_KEY_FILE=/tmp/erelas.key sops -d --output-type json secrets/erelas.yaml |
  python3 -c 'import json,sys; d=json.load(sys.stdin); print({k: v != "PLACEHOLDER" for k, v in d.items()}); print("tskey prefix:", d["tailscale_auth_key"].startswith("tskey-auth-"))'
shred -u /tmp/erelas.key
```

## 3. Ship master to nardol and build

```sh
git fetch origin
git archive origin/master | ssh nardol 'rm -rf /tmp/erelas-src && mkdir /tmp/erelas-src && tar -x -C /tmp/erelas-src'
ssh nardol 'cd /tmp/erelas-src && nix build --no-link --print-out-paths .#nixosConfigurations.erelas.config.system.build.toplevel'
```

## 4. Install

Re-run section 1's `lsblk`, `smartctl` and `readlink -f` checks, now against
the by-id link itself (`sudo smartctl -i <link>`): the same single USB device,
the same NVMe model and serial, nothing mounted. The link is what disko
destroys, so it is the thing that must be proven.

Stage the host key in tmpfs on nardol, then install. `--disk root` points disko
at the USB device for this run only; the committed config keeps the in-PC name.

⛔ The staging directory must be **0755**, not 0700. `disko-install` copies it
with `cp -a`, which keeps its mode, so it becomes the installed `/etc/ssh`.
sshd reads `/etc/ssh/authorized_keys.d/<user>` with the user's own
privileges, so a 0700 `/etc/ssh` silently refuses every key (edoras's first
install did exactly this).

```sh
ssh nardol 'sudo install -d -m 0755 /run/erelas-hostkeys/etc/ssh'
cat ~/Development/secrets/erelas/ssh_host_ed25519_key |
  ssh nardol 'sudo install -m 0600 /dev/stdin /run/erelas-hostkeys/etc/ssh/ssh_host_ed25519_key'
cat ~/Development/secrets/erelas/ssh_host_ed25519_key.pub |
  ssh nardol 'sudo install -m 0644 /dev/stdin /run/erelas-hostkeys/etc/ssh/ssh_host_ed25519_key.pub'
```

disko formats through `/dev/disk/by-partlabel/disk-root-ESP` and
`disk-root-root`. Confirm nothing on nardol already carries those labels, and
dry-run first:

```sh
ssh nardol 'ls /dev/disk/by-partlabel/ | grep -xE "disk-root-(ESP|root)" && echo STOP || echo clear'
ssh nardol 'cd /tmp/erelas-src && sudo nix run --inputs-from . disko#disko-install -- --dry-run \
  --flake .#erelas --disk root /dev/disk/by-id/usb-<bridge>_<serial>-0:0 \
  --extra-files /run/erelas-hostkeys/etc/ssh /etc/ssh'
```

Then run it for real, the same command without `--dry-run`, as a transient
unit so an SSH drop cannot kill it halfway:

```sh
ssh nardol 'cd /tmp/erelas-src && sudo systemd-run --unit=erelas-install --working-directory=/tmp/erelas-src \
  /bin/sh -c "PATH=/run/current-system/sw/bin:\$PATH nix run --inputs-from . disko#disko-install -- \
  --flake .#erelas --disk root /dev/disk/by-id/usb-<bridge>_<serial>-0:0 \
  --extra-files /run/erelas-hostkeys/etc/ssh /etc/ssh > /var/tmp/erelas-install.log 2>&1"'
```

Verify before unplugging, then remove the staged key:

```sh
ssh nardol 'sudo mount -o ro /dev/disk/by-partlabel/disk-root-root /mnt && sudo stat -c "%a %n" /mnt/etc/ssh && sudo ssh-keygen -lf /mnt/etc/ssh/ssh_host_ed25519_key.pub && sudo umount /mnt'
ssh nardol 'sudo mount -o ro /dev/disk/by-partlabel/disk-root-ESP /mnt && sudo ls /mnt/EFI/BOOT /mnt/loader/entries && sudo umount /mnt'
ssh nardol 'sudo rm -rf /run/erelas-hostkeys && sync && echo 1 | sudo tee /sys/block/sdX/device/delete'
```

`/etc/ssh` must be `755`, the fingerprint must match the Mac's copy
(`ssh-keygen -lf ~/Development/secrets/erelas/ssh_host_ed25519_key.pub`), and
`EFI/BOOT/BOOTX64.EFI` must exist. Without an NVRAM entry the firmware boots
that file.

## 5. Hardware and firmware

The board is an ASRock Rack EPYCD8 (SP3, PCIe 3.0, AST2500 BMC); the CPU an
EPYC 7532 (200 W). The EPYCD8 was designed for EPYC 7001: a 7532 needs a BIOS
release with Rome support, which the BMC can flash. Every slot is wired to the
CPU, but they mix x16 and x8 electrically; the board manual's slot table says
which are which.

1. Fit the NVMe in the M.2 slot.
2. Fit the **3090 in an x16 slot** with an empty slot (or more) below it, and
   the **3060 in another x16 slot** where it does not sit in the 3090's intake.
3. Power: the PSU is 850 W. At the ceilings in `power-cap.nix` (3090 280 W,
   3060 130 W) plus the 200 W CPU and the board, the host peaks near 700 W;
   both cards at stock under load (about 880 W) would exceed it, which is why
   the burn-in never runs them at stock. Give each GPU socket its own PSU cable
   where the PSU allows; never a cable or port marked CPU/EPS.
4. Connect ethernet, and the BMC's dedicated management port.
5. BMC, from its web UI on the home LAN:
   - change the factory password; keep the new one at
     `~/Development/secrets/erelas/bmc_password` on the Mac, never in this repo;
   - give it a fixed address (a DHCP reservation) and nothing that forwards it
     past the router;
   - note its firmware version for `hardware-configuration.nix`.
6. Firmware setup (reachable through the BMC's iKVM):
   - Secure Boot disabled (systemd-boot is unsigned);
   - CSM disabled, so it boots UEFI only (server boards often ship with legacy
     boot on);
   - **onboard (ASPEED) video as the primary display**, not the GPUs. That is
     what the iKVM shows; on minas a BIOS update once made a discrete GPU
     primary and left a live console nobody could see;
   - Above 4G Decoding enabled, for two large-VRAM cards;
   - restore on AC power loss: Power On;
   - the NVMe first in boot order (since 2026-12-28 the wake SSD, section 11);
   - idle power (a Rome I/O die draws a lot when it is not allowed to sleep):
     Global C-state Control **Enabled**, Power Supply Idle Control **Low
     Current Idle**, Determinism Slider **Power**, APBDIS left at **Auto** so
     the fabric can clock down;
   - in the BMC, a fan mode quieter than full speed if the chassis allows it.

A gpu-unlock that hangs is cut off after 90 s and the boot continues with the
cards stock, so a first boot that pauses there for a minute and a half is the
unlock failing, not the box failing.

If it does not appear on the tailnet within five minutes, open the BMC's
iKVM, log in at the console as `edgar` with the password in `~/Development/secrets/erelas/console_password`
and run `networkctl` and `journalctl -u tailscaled-autoconnect -b`. SSH also
answers on the home LAN.

## 6. First boot

Pin the host key on first contact rather than trusting whatever answers:

```sh
echo "erelas $(cut -d' ' -f1,2 ~/Development/secrets/erelas/ssh_host_ed25519_key.pub)" > /tmp/erelas_known_hosts
ssh -o UserKnownHostsFile=/tmp/erelas_known_hosts -o StrictHostKeyChecking=yes erelas 'hostname'
tailscale status | grep erelas          # tagged tag:fleet
ssh erelas 'nvidia-smi -L'              # both GPUs, with full UUIDs
ssh erelas 'journalctl -k -b --grep=gpu_unlock'   # an "unlocked" line for EACH card
ssh erelas 'sudo wdctl; ls -l /dev/watchdog*'   # sp5100_tco or ipmi_watchdog claimed watchdog0
ssh erelas 'sudo ipmitool mc info; sudo ipmitool sel elist | tail'   # the BMC in-band, and its event log
ssh erelas 'sudo ras-mc-ctl --status; ls /sys/devices/system/edac/mc'   # ECC reporting: amd64_edac bound
ssh erelas 'lscpu | grep -E "Model name|NUMA node\(s\)"'                # EPYC 7532, 1 NUMA node (NPS1)
ssh erelas 'sudo dmidecode -t memory | grep -E "Locator: |Size: |Speed: " | paste - - - - | grep -v "No Module"'   # 4 x 64 GiB in the manual's 4-DIMM slots
ssh erelas 'cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor'   # acpi-cpufreq or amd-pstate
ssh erelas 'sudo ipmitool dcmi power reading'   # idle wall power, before and after the firmware idle settings
ssh erelas 'nvidia-smi --query-gpu=name,pcie.link.gen.max,pcie.link.width.max,power.limit --format=csv'   # x16 both; 280 W and 130 W
ssh erelas 'journalctl -b -u rtx3090-power-cap -u rtx3060-power-cap --no-pager | head'   # each found its card by name (no 3060 fitted: its service is skipped)
ssh erelas 'sudo vram-temp'             # a plausible GDDR6X reading for the 3090
ssh erelas 'sudo nixos-generate-config --no-filesystems --show-hardware-config'
ssh erelas 'sudo dmidecode -t baseboard -t processor | grep -E "Manufacturer|Product|Version"; lspci -nn | grep -iE "vga|3d|ethernet|nvme"'
```

Record all of it in `hardware-configuration.nix` as a follow-up change: board,
CPU (and its kvm module and microcode), NIC, both full GPU UUIDs and PCI
addresses, the board model and BIOS, and the BMC firmware. No watchdog device
means neither driver bound: stop and fix that before the box serves anything.
The BMC's serial-over-LAN port (ttyS0 or ttyS1, found by writing a marker to
each with a SOL session attached, as on minas) goes into `boot.kernelParams` as
a `console=` in the same follow-up.

## 7. Burn-in

Both cards at full load together for at least 20 minutes is what proves the
PSU and the seating after the move. Run each stage as a transient unit so an
SSH drop does not end it.

⛔ Never stop the ceiling services for a run with both cards loaded: at stock
(420 W + 170 W) the host would draw about 880 W, past the 850 W PSU.

1. **20 minutes at the configured ceilings** (`power-cap.nix`: 3090 280 W,
   3060 130 W), the condition the host actually serves in. Its GDDR6X plateau
   decides whether 280 W stays: a junction at or above 96 C (the monitor's
   "hot" line) means 250 W, as on edoras.
2. **The last 5 of those 20 minutes with the CPU loaded too** (`nix shell
   nixpkgs#stress-ng -c stress-ng --cpu 64 --timeout 300`): the host's real
   worst case, about 700 W, and the PSU's proof. Read the wall power from the
   BMC if it reports it (`sudo ipmitool dcmi power reading`).
3. **The 3060's knee.** Its 130 W is an estimate. With the 3090 and the CPU
   idle (so this stays well inside the PSU), run `gpu_burn -tc 120` on the
   3060 alone at 170, 150, 130 and 115 W
   (`systemctl stop rtx3060-power-cap` first, start it after) and record the
   reported Gflop/s at each. Keep the lowest limit before the loss per watt
   saved turns steep; if that is not 130 W, change `watts` in `power-cap.nix`.

nixpkgs evaluates `gpu-burn` only in a CUDA-enabled package set:

```sh
ssh erelas 'nix build --impure --no-link --print-out-paths --expr \
  "with import (builtins.getFlake \"nixpkgs\") { config = { allowUnfree = true; cudaSupport = true; cudaCapabilities = [ \"8.6\" ]; }; }; gpu-burn"'
```

`gpu_burn 1200` runs 20 minutes (`-d` selects doubles; it is not a duration).
Log every 10 s:

```sh
nvidia-smi --query-gpu=timestamp,index,power.draw,power.limit,temperature.gpu,clocks.sm,fan.speed,clocks_event_reasons.active,pcie.link.gen.current,pcie.link.width.current --format=csv -l 10
journalctl -u vram-temp-monitor -f      # the 3090's GDDR6X junction
```

Abort the 3090 at a 104 C GDDR6X junction (edoras's reached it in 3 minutes at
420 W), and each core on its own limit from `nvidia-smi -q -d TEMPERATURE`.
Thermal slowdown, any `Xid` in `journalctl -k`, a gpu-burn error count above
zero, AER records in `ras-mc-ctl --errors`, or the host dropping off the
network is a hardware finding to resolve before any workload moves here.
The burn-in's numbers decide the power cap in the follow-up change.

## 8. After the install

Each of these is its own change, merged before it is deployed:

- the hardware inventory and GPU UUIDs from section 6;
- the 3090's quiet fan curve, as edoras's `fan-curve.nix`, if its fans are
  loud under work; and the 3090's ceiling moved to 250 W if the burn-in says so;
- erelas in [`beszel-systems.nix`](../../../hosts/nixos/minas-tirith/beszel-systems.nix)
  so the hub polls it (a minas-tirith deploy);
- the workloads: the Dungeon Scriber processing worker on one card and one
  fixed vLLM profile on the other, each pinned by UUID, loopback-published and
  served on the tailnet the way edoras's `inference.nix` is.

## 9. Deploying

From `origin/master`, as [`AGENTS.md`](../../../AGENTS.md) requires:

```sh
git archive origin/master | ssh erelas 'sudo rm -rf /var/tmp/erelas-src && sudo mkdir /var/tmp/erelas-src && sudo chown edgar /var/tmp/erelas-src && tar -x -C /var/tmp/erelas-src'
ssh erelas 'cd /var/tmp/erelas-src && nixos-rebuild build --flake /var/tmp/erelas-src#erelas && nix store diff-closures /run/current-system ./result'
ssh erelas 'sudo nixos-rebuild switch --flake /var/tmp/erelas-src#erelas'
```

A change that needs a reboot (the kernel, the driver, gpu-unlock) is
`nixos-rebuild boot` and a reboot; the box is at home, so a bad generation is
picked back at the systemd-boot menu.

## 10. The bad core

One of the RTX 3090's 82 cores is faulty: GPC 5, TPC 2, SM 1.
[`skip-bad-core.nix`](../../../hosts/nixos/erelas/skip-bad-core.nix) builds a mask
into this host's `libcuda.so` ([`pkgs/skipcore`](../../../pkgs/skipcore)), so every
CUDA program, OptiX render and container skips it, with nothing to set. A job
that cannot be masked ends with a `skipcore:` line and exit code 3.

- Vulkan, OpenGL and OpenCL do not go through `libcuda` and are **not** masked. Do
  not run heavy work through them on this card.
- Only one hook can hold the driver's callbacks, so profilers that use CUPTI
  callbacks do not work here, nor does preloading another copy of the mask.

After any deploy that touches the driver, on the host and in a container:

```sh
ssh erelas skipcore-check      # OK: every core ran except the masked pair
ssh erelas 'docker run --rm --network none --device nvidia.com/gpu=all -v $(readlink -f $(which skipcore-check)):/check:ro --entrypoint /check nvidia/cuda:12.4.1-base-ubuntu22.04'
```

After a new driver version, card or slot, the pair may have a new number. Ask the
driver (read-only):

```sh
ssh erelas 'nix shell nixpkgs#python3 --command python3 -' < pkgs/skipcore/where.py
```

On the `GPC 5` line, `T2S0` and `T2S1` read `(gN,...)`: the mask is `1 << N`, in hex.
`g11` gives `0x800`. Correct the mask and the checked version in
`skip-bad-core.nix` together.

## 11. The wake SSD

The boot NVMe sometimes hangs at power-on. The firmware then does not list it and
stops in setup. A PCIe function-level reset brings it back.

A 240 GB SATA SSD, first in boot order (`erelas wake`), does that without anyone
present. Its 1 GiB EFI partition (`ERELASWAKE`) holds GRUB and a small Linux in
`/EFI/wake`, with GRUB again at `/EFI/BOOT/BOOTX64.EFI`:

- the firmware sees the NVMe: GRUB starts its systemd-boot, as usual;
- it does not: the small Linux resets the drive, reads the default entry from its
  `loader.conf` and starts that generation with kexec. Deploys need no change here.

It is not part of the NixOS configuration, and nothing mounts it. The rest of the
SSD is an empty ext4 partition, `erelas-storage`.

- Which way did it start? `nvme_core.default_ps_max_latency_us=0` in
  `/proc/cmdline` means the drive was woken.
- To force the wake path once, as a test, create `/EFI/wake/force` on that
  partition, reboot, and delete it.
- A kexec start skips the systemd-boot menu. To pick an older generation then, use
  the emergency rollback in [`AGENTS.md`](../../../AGENTS.md).

Replacing the NVMe is the real repair.
