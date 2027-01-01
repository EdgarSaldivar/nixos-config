{
  config,
  lib,
  pkgs,
  name,
  title,
  docker,
  nvidiaAllocatorHostPath,
  nvidiaEglVendorFile,
  nvidiaSmi,
  nvrtcLib,
  renderNode,
  only,
  validateWolfConfig,
  wolfConfigData,
  wolfConfigImageLines,
  wolfConfigPolicy,
}:
let
  # The assertions, factored out so the boot gate and the on-demand verifier
  # run byte-identical checks. Two copies would drift, and the drift would be
  # invisible — the on-demand one is what a client trusts before streaming.
  gpuAssertions = ''
    test -c /dev/uinput
    test -r ${nvidiaAllocatorHostPath}
    test -c /dev/uhid
    test -c ${renderNode}
    test -r ${nvidiaEglVendorFile}
    test -r ${nvrtcLib}/lib/libnvrtc.so
    test "$(cat /sys/module/nvidia_drm/parameters/modeset)" = Y
    node=$(basename "$(readlink -f ${renderNode})")
    test "$(basename "$(readlink -f "/sys/class/drm/$node/device/driver")")" = nvidia
    test -s /var/run/cdi/nvidia-container-toolkit.json
    ${docker} info --format '{{json .Runtimes}}' | ${pkgs.gnugrep}/bin/grep -q '"nvidia"'
    ${nvidiaSmi} ${
      lib.optionalString (only != null) "-i ${only} "
    }--query-gpu=name,driver_version --format=csv,noheader
  ''
  # ⛔ With several cards, prove that this is the card with games. A new drive or
  # slot renumbers PCI, and the other card may be one that must never draw.
  + lib.optionalString (only != null) ''
    bus=$(${nvidiaSmi} -i ${only} --query-gpu=pci.bus_id --format=csv,noheader | tr A-F a-f)
    test "''${bus#0000}" = "$(basename "$(readlink -f "/sys/class/drm/$node/device")")"
  '';
in
{
  # The generated OCI service otherwise knows only about Docker/network-online.
  # Refuse to start it before encrypted state and GPU/input prerequisites exist.
  systemd.services.docker-wolf = {
    requires = [
      "${name}-gaming-readiness.service"
    ];
    after = [
      "${name}-gaming-readiness.service"
    ];
    serviceConfig.ExecStartPre = [ (lib.getExe wolfConfigPolicy) ];
  };

  # ⛔ THE READINESS CHECK LATCHES, AND A RESUMED GPU MUST RE-PROVE ITSELF.
  #
  # nardol-gaming-readiness is Type=oneshot with RemainAfterExit=true, which is
  # correct for boot ordering — docker-wolf Requires= it, so it must stay
  # "active" for the dependency to hold. The consequence is that it validates
  # ONCE, at boot, and then reports active forever.
  #
  # That is exactly wrong across a suspend. Every assertion it makes is about
  # state that a sleep transition can invalidate: the render node's driver
  # binding, nvidia_drm modeset, the CDI specification, whether nvidia-smi can
  # still talk to the card. A resume that brings the GPU back broken leaves this
  # unit reporting active from its boot-time run, Wolf still answering on its
  # port, and the host unable to encode a frame. Nothing would report a fault.
  #
  # This re-runs it after every resume. The After=/WantedBy= pairing on
  # suspend.target is the same idiom NixOS itself uses for post-resume work in
  # config/power-management.nix (its post-resume.service), so the ordering
  # semantics are the platform's rather than invented here.
  #
  # ⛔ IT STARTS THE VERIFIER; IT MUST NOT RESTART THE GATE.
  #
  # The obvious implementation — `systemctl restart nardol-gaming-readiness` —
  # was wrong and shipped briefly. docker-wolf has
  # Requires=nardol-gaming-readiness.service, and systemd propagates a STOP
  # across Requires, so restarting the gate tears Wolf down. Measured
  # 2026-09-12: Wolf's PID went 27205 -> 27831 immediately after
  # "nardol-gaming-readiness.service: Deactivated successfully", and the client
  # script reported "Wolf is not running". Merely wasteful on an idle host, and
  # destructive during a session — it would kill the stream that the
  # verification exists to protect.
  systemd.services."${name}-gaming-readiness-resume" = {
    description = "Re-verify ${title}'s GPU readiness after resume";
    after = [
      "suspend.target"
      "hibernate.target"
      "hybrid-sleep.target"
      "suspend-then-hibernate.target"
    ];
    wantedBy = [
      "suspend.target"
      "hibernate.target"
      "hybrid-sleep.target"
      "suspend-then-hibernate.target"
    ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.systemd}/bin/systemctl start --wait ${name}-gaming-verify.service";
    };
  };

  # The on-demand verifier: the same assertions, with NOTHING depending on it.
  #
  # That is the whole point. Because no unit Requires= this one, it can be run at
  # any moment — after a resume, or by a client about to stream — without
  # disturbing Wolf or an active session.
  systemd.services."${name}-gaming-verify" = {
    description = "Verify ${title}'s GPU is usable right now (safe to run any time)";
    after = [
      "nvidia-persistenced.service"
      "nvidia-container-toolkit-cdi-generator.service"
    ];
    # Fail closed. A host that cannot prove its GPU after a resume must stop
    # exporting Wolf rather than keep answering its port unable to encode.
    onFailure = [ "${name}-gaming-halt-wolf.service" ];
    serviceConfig.Type = "oneshot";
    script = gpuAssertions;
  };

  systemd.services."${name}-gaming-halt-wolf" = {
    description = "Stop Wolf because the GPU failed verification";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.systemd}/bin/systemctl stop docker-wolf.service";
    };
  };

  systemd.services."${name}-gaming-readiness" = {
    description = "Verify ${title}'s headless NVIDIA and Wolf prerequisites";
    wantedBy = [ "multi-user.target" ];
    requires = [
      "docker.service"
    ];
    after = [
      "docker.service"
      "nvidia-container-toolkit-cdi-generator.service"
      "nvidia-persistenced.service"
    ];
    # ⛔ A switch must never restart this gate: the stop reaches Wolf, which
    # requires it, and ends a stream, and nothing starts Wolf again. A changed
    # check applies here from the next boot, and in the verifier above at once.
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = gpuAssertions;
  };

  assertions = [
    {
      assertion =
        wolfConfigImageLines != [ ]
        && lib.all (
          line:
          builtins.match "[[:space:]]*image[[:space:]]*=[[:space:]]*[\"'][^@\"']+@sha256:[0-9a-f]{64}[\"'][[:space:]]*" line
          != null
        ) wolfConfigImageLines;
      message = "${name}: every Wolf template child image must have a registry digest.";
    }
    {
      assertion = validateWolfConfig wolfConfigData;
      message = "${name}: every Wolf profile and whole app identity must match the reviewed two-player policy.";
    }
    {
      assertion = config.hardware.nvidia-container-toolkit.enable;
      message = "${name}: Wolf requires the NVIDIA container toolkit.";
    }
    {
      assertion = config.hardware.nvidia.modesetting.enable && config.hardware.nvidia.open;
      message = "${name}: Wolf requires NVIDIA DRM modesetting and the selected open kernel modules.";
    }
  ];
}
