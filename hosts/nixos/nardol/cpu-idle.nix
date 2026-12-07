# nardol — keep the CPU cores out of their deepest idle state.
#
# Works around silent whole-machine freezes after long idle (see recovery.nix).
# Cores held at C1 keep the chip out of its deepest package sleep, which these
# freezes are tied to. Cost: a little more power at idle.
#
# Remove once the BIOS option "Power Supply Idle Control" is set to "Typical
# Current Idle" and the freezes are confirmed gone.
{ ... }:
{
  systemd.services.cpu-idle-shallow = {
    description = "Disable CPU idle states deeper than C1";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    # A glob that matches nothing is skipped and a failed write is ignored, so
    # this never fails the boot.
    script = ''
      shopt -s nullglob
      for f in /sys/devices/system/cpu/cpu*/cpuidle/state[2-9]/disable; do
        echo 1 > "$f" || true
      done
    '';
  };
}
