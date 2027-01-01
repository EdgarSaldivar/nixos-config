# erelas — GPU power ceilings: RTX 3090 at 280 W (stock 420 W), RTX 3060 at
# 130 W (stock 170 W), held while running.
#
# Chosen 2026-12-09 from edoras's measurements on the same generation (Ampere),
# ~/dndaudio/work/adapters/throughput/fan-quiet-findings.md and
# ../edoras/power-cap.nix:
#
#   3090 limit   bf16 GEMM   copy bandwidth   GDDR6X junction
#   300 W        97.5 TF     843 GB/s         86-88 C plateau under gpu-burn
#   270 W        -15 %       0 %
#   250 W        -27 %       0 %              peak 88 C in training
#   220 W        -42 %       0 %
#   280 W                                     90 C in 15 min of training
#   310-320 W                                 92-96 C under inference
#
# Token generation is memory-bound: copy bandwidth, and decode, did not move
# down to 220 W. Prefill and training are compute-bound and pay roughly 1.5 %
# per 1 % of power below 300 W, so compute per watt gets worse, not better.
# What bounds the 3090 is its GDDR6X junction (104 C abort, ~110 C throttle),
# which NVML does not show (modules/nixos/fleet/vram-temp.nix does).
#
# 3090, 280 W: Dungeon Scriber's notes model reads whole session transcripts,
# so prefill matters here more than on edoras. 280 W keeps about 90 % of 300 W
# compute, all of decode, and stays under the temperatures that made edoras
# come down. edoras sits at 250 W for quiet fans; that is the fallback if the
# burn-in (docs/runbooks/erelas/install.md, section 7) or a "hot" line in
# `journalctl -u vram-temp-monitor` under real work says 280 W runs too warm.
#
# 3060, 130 W (owner, 2026-12-09): about a quarter under stock. GeForce cards
# ship far up their voltage curve, and the first quarter of power comes off
# cheaply: edoras's 3090 lost 19 % of tensor throughput from 420 to 300 W for
# 29 % less power, and only below 300 W did each watt cost more than it saved.
# (The A4000 is the opposite case: a workstation card that ships at its
# efficient point, so every cut there cost at least 20 % of compute for ~10 %
# of power. It is not the model for a GeForce 3060.) The 3060's workload, the
# DS worker's speech-to-text, is light and bursty and runs far faster than real
# time, so its peak rate matters less than the heat it adds beside the 3090.
# 130 W is an estimate, not a fleet measurement: no 3060 has been measured here.
# The burn-in's sweep (runbook section 7) checks it, and moves it if the knee
# sits elsewhere.
#
# ⛔ THE CEILINGS ARE ALSO THE PSU BUDGET. The PSU is 850 W. At these limits the
# host peaks near 700 W (280 + 130 + the 200 W EPYC + ~80 W board, RAM, fans,
# disk); with both cards at stock (420 + 170) a full load is about 880 W,
# past the PSU's rating, and Ampere's millisecond spikes sit on top of that.
# Raising either `watts` is therefore a PSU question as well as a thermal one.
#
# ⛔ CEILINGS, NOT BOOT DEFAULTS, as on edoras: each service sets the cap at
# start, then checks every 30 s and brings a higher limit back down, logging
# what it found. A lower limit set while it runs is left alone; a (re)start of
# the service, at boot or after a crash, sets the ceiling again. To run above
# it, change `watts`.
#
# ⛔ SELECTED BY EXACT MODEL NAME, NOT INDEX. erelas has exactly one card of
# each model, so the name is unambiguous and survives PCI renumbering; the
# UUIDs are not known until first boot. If the count is ever not exactly one
# (a card fell off the bus, or a second 3090 arrived) the service fails and
# retries every 30 s rather than capping the wrong card. "NVIDIA GeForce RTX
# 3060" does not match a 3060 Ti, whose name carries the suffix.
#
# THE 3060 IS OPTIONAL HERE: it was out of the machine for a while. Without it
# its service is skipped, not failed; before this it retried every 30 s for good
# and made each switch exit 4. ⚠️ Games on it are not: before pulling the card,
# drop its `games` in lib/gpu-seats.nix and ../../../modules/nixos/games here. The entry stays because of the PSU
# budget above: a 3060 that is put back is capped from its first boot. The 3090
# is not optional, so one that falls off the bus still shows as a failure.
#
# Not graduated with ../edoras/power-cap.nix into a fleet module: that one
# selects by UUID and must stay byte-identical. Revisit when this host's
# UUIDs are recorded.
#
# Workloads that start on these cards order After= their cap.
# Watch: journalctl -u rtx3090-power-cap -u rtx3060-power-cap
{
  config,
  lib,
  pkgs,
  ...
}:
let
  nvidiaSmi = "${config.hardware.nvidia.package.bin}/bin/nvidia-smi";

  cards = {
    rtx3090 = {
      model = "NVIDIA GeForce RTX 3090";
      watts = 280;
    };
    rtx3060 = {
      model = "NVIDIA GeForce RTX 3060";
      watts = 130;
      optional = true;
    };
  };

  # Exit 1, "skip this service", only when the driver answers and lists no such
  # card. A driver that does not answer lets the service start, fail and retry.
  isPresent =
    name: card:
    pkgs.writeShellApplication {
      name = "${name}-is-present";
      runtimeInputs = [ pkgs.gnugrep ];
      text = ''
        names="$(${nvidiaSmi} --query-gpu=name --format=csv,noheader)" || exit 0
        grep -qxF ${lib.escapeShellArg card.model} <<<"$names" && exit 0
        echo "<6>no ${card.model} in this machine; nothing to cap"
        exit 1
      '';
    };

  holdCap =
    name: card:
    pkgs.writeShellApplication {
      name = "${name}-hold-power-cap";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.gawk
      ];
      text = ''
        model=${lib.escapeShellArg card.model}
        watts=${toString card.watts}

        # The card by exact model name; there must be exactly one.
        mapfile -t uuids < <(
          ${nvidiaSmi} --query-gpu=uuid,name --format=csv,noheader |
            awk -F', ' -v m="$model" '$2 == m { print $1 }'
        )
        if [ "''${#uuids[@]}" -ne 1 ]; then
          echo "<3>expected exactly one $model, found ''${#uuids[@]}; capping nothing"
          exit 1
        fi
        uuid="''${uuids[0]}"

        echo "<6>$model is $uuid; holding it at or below $watts W"
        ${nvidiaSmi} -i "$uuid" -pl "$watts"
        while sleep 30; do
          # "350.00" -> 350. A driver that will not answer ends the script, and
          # systemd starts it again.
          now="$(${nvidiaSmi} -i "$uuid" --query-gpu=power.limit --format=csv,noheader,nounits)"
          if [ "''${now%%.*}" -gt "$watts" ]; then
            echo "<4>found a $now W limit on $model; back to $watts W"
            ${nvidiaSmi} -i "$uuid" -pl "$watts"
          fi
        done
      '';
    };
in
{
  systemd.services = lib.mapAttrs' (
    name: card:
    lib.nameValuePair "${name}-power-cap" {
      description = "Hold the ${card.model} at ${toString card.watts} W or less";
      wantedBy = [ "multi-user.target" ];
      wants = [ "nvidia-persistenced.service" ];
      after = [ "nvidia-persistenced.service" ];
      serviceConfig = {
        ExecStart = lib.getExe (holdCap name card);
        Restart = "always";
        RestartSec = 30;
        SyslogLevelPrefix = true;
      }
      // lib.optionalAttrs (card.optional or false) {
        ExecCondition = lib.getExe (isPresent name card);
      };
    }
  ) cards;
}
