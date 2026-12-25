# edoras install

edoras is installed from nardol with its NVMe in a USB enclosure, then moved
into the PC at the friend's house. It joins the tailnet on first power-on, so
the on-site work is hardware and firmware only. Everything here follows the
master-only rule in [`AGENTS.md`](../../../AGENTS.md): the change that declares
the host must be merged before any step below runs.

## 0. Hard stops

- `secrets/edoras.yaml` still decrypts to `PLACEHOLDER` for any value (section 1).
- The host key at `~/Development/secrets/edoras/ssh_host_ed25519_key.pub` does
  not derive to the `host_edoras` recipient in [`.sops.yaml`](../../../.sops.yaml).
- The device about to be handed to disko is not positively the Intel 660p NVMe
  (in its HIKSEMI enclosure) by size, model and serial (section 3). nardol also carries its own NVMe and four
  USB pool disks holding data; disko destroys whatever it is given.
- There is no wired ethernet where the PC will sit. A fresh install has no
  Wi-Fi passphrase (it is never in this repo or in sops; section 10), so first
  boot needs a cable.

## 1. Secrets gate (on the Mac)

The Tailscale auth key must be one-time, pre-approved and tagged `tag:fleet`.
Put it into the sops file straight from the clipboard, never through a terminal
or a chat:

```sh
cd ~/Development/nixos-config
ssh-to-age -private-key -i ~/.ssh/id_ed25519 -o /tmp/age.key
pbpaste | tr -d '\r\n' | SOPS_AGE_KEY_FILE=/tmp/age.key \
  sops set --value-stdin secrets/edoras.yaml '["tailscale_auth_key"]'
shred -u /tmp/age.key
```

Then decrypt through the consumer's path, edoras's own host key, and confirm no
value is a placeholder without printing any of them:

```sh
ssh-to-age -private-key -i ~/Development/secrets/edoras/ssh_host_ed25519_key -o /tmp/edoras.key
SOPS_AGE_KEY_FILE=/tmp/edoras.key sops -d --output-type json secrets/edoras.yaml |
  python3 -c 'import json,sys; d=json.load(sys.stdin); print({k: v != "PLACEHOLDER" for k, v in d.items()}); print("tskey prefix:", d["tailscale_auth_key"].startswith("tskey-auth-"))'
shred -u /tmp/edoras.key
```

## 2. Ship master to nardol and build

```sh
git fetch origin
git archive origin/master | ssh nardol 'rm -rf /tmp/edoras-src && mkdir /tmp/edoras-src && tar -x -C /tmp/edoras-src'
ssh nardol 'cd /tmp/edoras-src && nix build --no-link --print-out-paths .#nixosConfigurations.edoras.config.system.build.toplevel'
```

## 3. Identify the target, read-only

Plug the enclosure into a rear USB 3 port on nardol. Inside the enclosure the
by-id name is the bridge's, not the NVMe's; the pinned name in
[`disko.nix`](../../../hosts/nixos/edoras/disko.nix) only exists once the drive
is in the PC. So match the USB device by everything the bridge passes through:

```sh
ssh nardol 'lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN,FSTYPE,LABEL,MOUNTPOINTS'
ssh nardol 'sudo smartctl -i -d sntasmedia /dev/sdX'   # the HIKSEMI enclosure is an ASMedia bridge
```

Proceed only if exactly one device is the 1 TB `PSSD` on `usb`, the NVMe
identity behind it is `INTEL SSDPEKNW010T8` with the serial in `disko.nix`, and
nothing on it is mounted.

## 4. Install

Stage the host key in tmpfs on nardol, then install. `--disk root` points disko
at the USB device for this run only; the committed config keeps the in-PC name.

⛔ The staging directory must be **0755**, not 0700. `disko-install` copies it
with `cp -a`, which keeps its mode, so it becomes the installed `/etc/ssh`.
sshd reads `/etc/ssh/authorized_keys.d/<user>` with the user's own
privileges, so a 0700 `/etc/ssh` silently refuses every key. The first install
did exactly this, and it took a console login to fix.

```sh
ssh nardol 'sudo install -d -m 0755 /run/edoras-hostkeys/etc/ssh'
cat ~/Development/secrets/edoras/ssh_host_ed25519_key |
  ssh nardol 'sudo install -m 0600 /dev/stdin /run/edoras-hostkeys/etc/ssh/ssh_host_ed25519_key'
cat ~/Development/secrets/edoras/ssh_host_ed25519_key.pub |
  ssh nardol 'sudo install -m 0644 /dev/stdin /run/edoras-hostkeys/etc/ssh/ssh_host_ed25519_key.pub'
```

disko formats through `/dev/disk/by-partlabel/disk-root-ESP` and
`disk-root-root`. Confirm nothing on nardol already carries those labels, and
dry-run first:

```sh
ssh nardol 'ls /dev/disk/by-partlabel/ | grep -xE "disk-root-(ESP|root)" && echo STOP || echo clear'
ssh nardol 'cd /tmp/edoras-src && sudo nix run --inputs-from . disko#disko-install -- --dry-run \
  --flake .#edoras --disk root /dev/disk/by-id/usb-HIKSEMI_PSSD_<serial>-0:0 \
  --extra-files /run/edoras-hostkeys/etc/ssh /etc/ssh'
```

Then run it for real, the same command without `--dry-run`, as a transient
unit so an SSH drop cannot kill it halfway:

```sh
ssh nardol 'cd /tmp/edoras-src && sudo systemd-run --unit=edoras-install --working-directory=/tmp/edoras-src \
  /bin/sh -c "PATH=/run/current-system/sw/bin:\$PATH nix run --inputs-from . disko#disko-install -- \
  --flake .#edoras --disk root /dev/disk/by-id/usb-HIKSEMI_PSSD_<serial>-0:0 \
  --extra-files /run/edoras-hostkeys/etc/ssh /etc/ssh > /var/tmp/edoras-install.log 2>&1"'
```

Verify before unplugging, then remove the staged key:

```sh
ssh nardol 'sudo mount -o ro /dev/disk/by-partlabel/disk-root-root /mnt && sudo stat -c "%a %n" /mnt/etc/ssh && sudo ssh-keygen -lf /mnt/etc/ssh/ssh_host_ed25519_key.pub && sudo umount /mnt'
ssh nardol 'sudo mount -o ro /dev/disk/by-partlabel/disk-root-ESP /mnt && sudo ls /mnt/EFI/BOOT /mnt/loader/entries && sudo umount /mnt'
ssh nardol 'sudo rm -rf /run/edoras-hostkeys && sync && echo 1 | sudo tee /sys/block/sdX/device/delete'
```

`/etc/ssh` must be `755`, the fingerprint must match the Mac's copy, and
`EFI/BOOT/BOOTX64.EFI` must exist. Without an NVRAM entry the firmware boots
that file.

## 5. On site

The board is a Gigabyte Z590 AORUS ULTRA with a 10th-gen i9-10850K; the
inventory is in [`hardware-configuration.nix`](../../../hosts/nixos/edoras/hardware-configuration.nix).

1. Fit the NVMe in **M2M_SB**. M2A_CPU, the socket by the CPU, works only with
   11th-gen CPUs; M2P_SB also works but shares bandwidth with SATA port 1.
2. Fit the **3090 in PCIEX16** and the **A4000 in PCIEX4**, the bottom slot.
   Populating PCIEX8 drops the 3090 to x8, and a single-slot blower directly
   under a three-slot card starves its fans. x4 is ample for the A4000's work.
3. Power: the A4000 takes one 6-pin. Give each 3090 socket its own cable; if
   there are not enough, put a split cable's second head on the A4000, never on
   a second 3090 socket. Never use a cable or PSU port marked CPU/EPS.
4. Connect ethernet.
5. In the firmware setup (Gigabyte names):
   - **Boot → Secure Boot:** disabled (systemd-boot is unsigned);
   - **Boot → CSM Support:** disabled, so it boots UEFI only;
   - **Settings → IO Ports → Above 4G Decoding:** enabled, for two large-VRAM cards;
   - **Settings → Platform Power → AC BACK:** Always On;
   - the Intel NVMe first in boot order.
6. Plug the PC into the smart plug, then power on.

If it does not appear on the tailnet within five minutes, log in at the console
as `edgar` with the password in `~/Development/secrets/edoras/console_password`
and run `networkctl` and `journalctl -u tailscaled-autoconnect -b`.

## 6. First boot, from anywhere

Pin the host key on first contact rather than trusting whatever answers:

```sh
echo "edoras $(cut -d' ' -f1,2 ~/Development/secrets/edoras/ssh_host_ed25519_key.pub)" > /tmp/edoras_known_hosts
ssh -o UserKnownHostsFile=/tmp/edoras_known_hosts -o StrictHostKeyChecking=yes edoras 'hostname'
tailscale status | grep edoras          # tagged tag:fleet
ssh edoras 'nvidia-smi -L'              # both GPUs, with UUIDs
ssh edoras 'sudo wdctl; ls -l /dev/watchdog*'
ssh edoras 'journalctl -k -b --grep=gpu_unlock'   # one "unlocked" line, for the 3090 only (matched by device id; the A4000 is not touched)
ssh edoras 'sudo vram-temp'             # a plausible GDDR6X reading; needs iomem=relaxed
ssh edoras 'sudo nixos-generate-config --no-filesystems --show-hardware-config'
```

Record any hardware change in `hardware-configuration.nix`, including the GPU
UUIDs, as a follow-up change.

## 7. Burn-in

Both cards at full load together for at least 20 minutes is what proves the
PSU. Run it in two stages, the 3090 capped at 300 W for 5 minutes and then both
at their stock limits for 20, as transient units so an SSH drop does not end it
mid-run.

nixpkgs evaluates `gpu-burn` only in a CUDA-enabled package set:

```sh
ssh edoras 'nix build --impure --no-link --print-out-paths --expr \
  "with import (builtins.getFlake \"nixpkgs\") { config = { allowUnfree = true; cudaSupport = true; cudaCapabilities = [ \"8.6\" ]; }; }; gpu-burn"'
```

`gpu_burn` takes the duration as its last argument (`gpu_burn 1200`); `-d`
selects doubles and is not a duration. Log every 10 s:

```sh
nvidia-smi --query-gpu=timestamp,index,power.draw,power.limit,temperature.gpu,clocks.sm,fan.speed,clocks_event_reasons.active,pcie.link.gen.current,pcie.link.width.current --format=csv -l 10
sudo vram-temp                          # the 3090's GDDR6X junction; see modules/nixos/fleet/vram-temp.nix
```

Abort on each card's own limits, which `nvidia-smi -q -d TEMPERATURE` reports,
not on one shared number: the A4000's blower targets 90 C by design (maximum
operating 98 C), while the 3090 targets 83 C (maximum 93 C). Abort the 3090's
memory at about 104 C; GDDR6X throttles near 110 C.

Being held at the power limit (`clocks_event_reasons` `0x4`) is normal.
Thermal slowdown, any `Xid` in `journalctl -k`, a gpu-burn error count above
zero, or the host dropping off the network is a hardware finding to resolve
before any workload moves here.

## 8. Inference: the one-time model download

`docker-vllm` starts offline and is skipped until the checkpoint is on disk
(`ConditionPathIsDirectory` in
[`inference.nix`](../../../hosts/nixos/edoras/inference.nix)). Download it once,
with the same image, then start the unit:

```sh
ssh edoras 'sudo docker run --rm -v /srv/inference:/root/.cache/huggingface --entrypoint hf \
  vllm/vllm-openai@sha256:5f5e535216848d0c52159c8c13a0af04be5f6fe1a84e79914300610796f76d40 \
  download Qwen/Qwen3.5-9B'
ssh edoras 'sudo systemctl start docker-vllm && journalctl -u docker-vllm -f'
```

It is up when `/v1/models` answers through the tailnet, by name and on the
tailnet address's port 8000 (`vllm-tailnet-serve`):

```sh
curl -s https://edoras.<tailnet>.ts.net/v1/models
curl -s http://100.80.226.32:8000/v1/models
ssh edoras 'sudo ss -ltnp | grep :8000'
```

Port 8000 is Docker's on `127.0.0.1` and tailscaled's on the two tailnet
addresses (`100.80.226.32` and its `fd7a:` address), never `0.0.0.0`, `[::]`
or the LAN address.

## 9. Deploying once it is remote

Nobody at the house can pick a generation from the boot menu, so a change that
needs a reboot boots its new generation **once** and becomes the default only
after it proves itself. A bad generation then costs one power cycle (the smart
plug), not a trip.

From `origin/master`, as [`AGENTS.md`](../../../AGENTS.md) requires:

```sh
git archive origin/master | ssh edoras 'sudo rm -rf /var/tmp/edoras-src && sudo mkdir /var/tmp/edoras-src && sudo chown edgar /var/tmp/edoras-src && tar -x -C /var/tmp/edoras-src'
ssh edoras 'cd /var/tmp/edoras-src && nixos-rebuild build --flake /var/tmp/edoras-src#edoras && nix store diff-closures /run/current-system ./result'
```

If nothing in the diff needs a reboot, `sudo nixos-rebuild switch --flake
/var/tmp/edoras-src#edoras` and stop. Otherwise:

```sh
ssh edoras 'sudo nixos-rebuild boot --flake /var/tmp/edoras-src#edoras && sudo bootctl list'
ssh edoras 'sudo bootctl set-default nixos-generation-<old>.conf && sudo bootctl set-oneshot nixos-generation-<new>.conf && sudo systemctl reboot'
```

When it is back and healthy (`systemctl is-system-running`, the gpu-unlock
line, the 250 W cap, the 125 W CPU limit, `rtx3090-fan-curve` and
`cpu-cooler-watch` active, `docker-vllm` answering), drop
the override so the new generation is the default:

```sh
ssh edoras 'sudo bootctl set-default ""'
```

If it does not come back, power-cycle it with the smart plug: the firmware boots
the old default.

## 10. Wi-Fi

The radio (AX200, `wlp4s0`) can carry the box alone; while the cable is plugged
in, the cable wins on route metric. The configuration is in
[`wifi.nix`](../../../hosts/nixos/edoras/wifi.nix). The SSID and passphrase are
only in `/etc/wpa_supplicant.conf` on edoras, written over the tailnet by the
owner, never through a chat or a terminal that echoes it:

- `network={ ... }` blocks only. A `ctrl_interface=` or `ctrl_interface_group=`
  line makes the daemon exit at start; NixOS's generated file already sets both.
- Write it `root:root 600` (`sudo install -m 600 -o root -g root /dev/stdin
  /etc/wpa_supplicant.conf`). Each start of `wpa_supplicant.service` makes it
  `root:wpa_supplicant 640` so the unprivileged daemon can read it.
- The daemon reads it only at start. Restart it only while the cable is in:
  a wrong passphrase on a box running on Wi-Fi alone loses it.

Checks, read-only:

```sh
ssh edoras 'iw dev wlp4s0 link'                    # associated; signal in dBm
ssh edoras 'sudo wpa_cli status | grep -E "^(wpa_state|ssid|key_mgmt)="'
ssh edoras 'networkctl status wlp4s0 --no-pager; ip -4 route show default'
ssh edoras 'journalctl -u wifi-watchdog -b --no-pager'
```

`wifi-watchdog.timer` checks every minute that some default route's gateway
answers ping or ARP. After 5 minutes without one, it restarts
`wpa_supplicant` and `systemd-networkd` (and again every 5 minutes). After 30 it
reboots. A link test that takes the cable's interface down must bring it back
within 5 minutes, from a detached job started first, so a failure can't
strand the box and the watchdog never acts during the test.

## 11. Hardware errors

`rasdaemon` records every machine check (MCE) and PCIe AER error the kernel
reports, with a timestamp, in `/var/lib/rasdaemon/ras-mc_event.db` on the root
disk, so the records survive reboots. It is enabled in
[`recovery.nix`](../../../hosts/nixos/edoras/recovery.nix). Read it, read-only:

```sh
ssh edoras 'sudo ras-mc-ctl --summary'   # counts per error type
ssh edoras 'sudo ras-mc-ctl --errors'    # every record: time, CPU, bank, status
```

Two kinds of error it cannot show:

- **Memory errors.** The DIMMs are non-ECC, so the memory controller has
  nothing to report and no EDAC driver binds (`/sys/devices/system/edac/mc` is
  absent). A bad DIMM shows up only as crashes or corrupted data; an offline
  memory test is the way to check one.
- **A machine check that resets the box.** It is gone before rasdaemon runs.
  The next kernel prints it early in boot, so look in the kernel log of the
  boot after an unexplained reset:

```sh
ssh edoras 'journalctl -k -b --no-pager | grep -i "hardware error"'
```

## 12. CPU power limit

[`cpu-power-cap.nix`](../../../hosts/nixos/edoras/cpu-power-cap.nix) limits the
CPU package to 125 W at boot; the firmware's own setting is no limit at all.
Read what is set, read-only:

```sh
ssh edoras 'systemctl is-active cpu-power-cap; journalctl -b -u cpu-power-cap --no-pager'
ssh edoras 'grep . /sys/class/powercap/intel-rapl:0/constraint_[01]_power_limit_uw'   # 125000000 twice
```

The number in sysfs is what was asked for, not what the CPU does. To see that
it holds, load ten cores for 20 s and read the package's energy counter across
it. The result is about 115-120 W; without the limit it is over 200 W:

```sh
ssh edoras 'e=/sys/class/powercap/intel-rapl:0/energy_uj; for c in 0 1 2 3 4 5 6 7 8 9; do timeout 20 nice -n 19 taskset -c $c sha256sum /dev/zero >/dev/null & done; sleep 5; a=$(sudo cat $e); sleep 10; b=$(sudo cat $e); wait; echo "$(( (b - a) / 10000000 )) W"'
```

The limit bounds the heat the CPU makes. It does nothing for a cooler that has
stopped moving it: all ten cores near 100 C at a load of one or two threads is
that, and it shows on the Beszel hub's per-core temperatures.

## 13. CPU cooling

[`cooler-watch.nix`](../../../hosts/nixos/edoras/cooler-watch.nix) loads the
out-of-tree `it87` driver, which reads the cooler's two tachometers, and runs
`cpu-cooler-watch`, which writes one line a minute to the journal. Read them,
read-only:

```sh
ssh edoras 'journalctl -u cpu-cooler-watch -n 5 --no-pager'           # the record
ssh edoras 'journalctl -u cpu-cooler-watch -p warning --no-pager'     # the alarms only
ssh edoras 'grep . /sys/class/hwmon/hwmon*/name | grep it8'           # the driver bound to both chips
```

A record line reads `100 W, cores 55-88 C, dimm 33 C, fan1 3409 rpm, fan5
1415 rpm`. Both tachometers are on the `it8689` chip. `fan1` is taken to be
the pump and `fan5` the radiator fan; that comes from their speeds, not from
anyone looking at the cables. A value the sensor would not give is `?` or
`unreadable`, and the rest of the line is still written.

The driver loads at boot, not at a switch: `modprobe` reads the booted
system's modules. Until the first reboot after it is deployed the third
command shows `it87952` alone, the record ends `no fan or pump speed`, and the
journal carries one warning saying so each time the service starts. After a
reboot it shows `it8689` and `it87952`.

Which core temperature to read:

- The **hottest** core says how hard one core is working. Four busy threads
  hold it near 88 C with the cooler working as it should.
- The **coolest** core says how hot the cooler is. Under that same load it is
  in the 50s.

So the alarm is the coolest core at 90 C or more for five minutes: the cooler
has stopped moving heat, whatever the load. The other alarm is either
tachometer not turning, including one that is already stopped when the service
starts. Neither is delivered anywhere; they are lines in this host's journal.

When one fires, the record around it says which part failed: a speed that fell
or stopped, or both speeds normal with the heat still not leaving (flow or
coolant, not a motor). At the machine, the firmware's hardware monitor shows
the same two speeds, and the two tubes tell flow by touch: one warmer than the
other is coolant moving, both cool under a hot CPU is not.

