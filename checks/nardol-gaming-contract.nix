{
  lib,
  pkgs,
  nixosConfigurations,
  darwinConfigurations,
  ...
}:

# Headless gaming deliberately avoids a display manager/DE while
# keeping the exact GPU, input, persistent-state, and container
# contracts Wolf needs. Catch a future "cleanup" that silently puts
# Docker back on root or turns the pinned container privileged again.
let
  cfg = nixosConfigurations.nardol.config;
  nardolPkgs = nixosConfigurations.nardol.pkgs;
  nvidia = cfg.hardware.nvidia;
  # nardol pins NVIDIA production maintenance 595.99.02 (later than nixpkgs'
  # 595.71.05 production branch) for the Crimson Desert hang fix landed in
  # 595.84. The role source owns the pin; this contract only asserts the driver,
  # persistenced, and kernel-specific open modules all use that driver version.
  expectedNvidiaVersion = "595.99.02";
  wolf = cfg.virtualisation.oci-containers.containers.wolf;
  expectedWolfImage = "ghcr.io/games-on-whales/wolf@sha256:1e90e85a0527ea399e239efc9a1331d7fd702045c8540ec8cf0c816fdf090aa8";
  expectedPulseImage = "ghcr.io/games-on-whales/pulseaudio@sha256:5f05a7102bdb6c464a96cb33770eb10c7fb6ca0c007961e3edd5915907643bed";
  expectedEglVendorFiles = "/run/opengl-driver/share/glvnd/egl_vendor.d/10_nvidia.json:/usr/share/glvnd/egl_vendor.d/50_mesa.json";
  expectedNvrtcContainerPath = "/opt/nardol-nvrtc";
  expectedNvrtcMount = "${nardolPkgs.cudaPackages.cuda_nvrtc.lib}/lib:${expectedNvrtcContainerPath}:ro";
  expectedVbanClientAddress = "10.0.0.17";
  expectedVbanPort = 6980;
  expectedVbanStream = "Talkie";
  expectedMicSource = "nardol_client_mic";
  expectedMicMount = "/etc/nardol/wolf-client-mic.sh:/etc/cont-init.d/95-nardol-client-mic.sh:ro";
  expectedVbanFirewallSource = "-s ${expectedVbanClientAddress}/32";
  expectedVbanFirewallPort = "--dport ${toString expectedVbanPort}";
  vbanService = cfg.systemd.services."nardol-vban-microphone";
  vbanPackageText = builtins.readFile ../hosts/nixos/nardol/vban.nix;
  micInit = cfg.environment.etc."nardol/wolf-client-mic.sh";
  expectedGameFocusMount = "/etc/nardol/sway-game-focus.conf:/etc/sway/config.d/60-nardol-game-focus.conf:ro";
  expectedValheimMount = "/etc/nardol/valheim-launch:/etc/nardol/valheim-launch:ro";
  gameFocusRule = cfg.environment.etc."nardol/sway-game-focus.conf";
  wolfPaths = import ../modules/nixos/games/wolf-paths.nix;
  xfceVpnImage = import ../modules/nixos/games/wolf/xfce-vpn-image.nix;
  imagePins = {
    "ghcr.io/edgarsaldivar/nardol-xfce-vpn:staged" = xfceVpnImage;
    "ghcr.io/games-on-whales/es-de:edge" =
      "ghcr.io/games-on-whales/es-de@sha256:f5d1037e9dd6ff7406e190e00457152d0a9dcb4adbc32fe2132585cb5bbe7829";
    "ghcr.io/games-on-whales/firefox:edge" =
      "ghcr.io/games-on-whales/firefox@sha256:1ea7331934d31d346079fb67462b371586d65b5ebb792acee8c0e64e87c185b1";
    "ghcr.io/games-on-whales/kodi:edge" =
      "ghcr.io/games-on-whales/kodi@sha256:e3db2ca9492b85f98c253436c22d47c841009d278b7e8dc7f3f349aca2ebfe8a";
    "ghcr.io/games-on-whales/lutris:edge" =
      "ghcr.io/games-on-whales/lutris@sha256:207005d9e1a839814c7c2b91fa25190d40c388c7dc004eec593556bd807f99f2";
    "ghcr.io/games-on-whales/pegasus:edge" =
      "ghcr.io/games-on-whales/pegasus@sha256:29e7ab082f1c73a92ff25dff66983a83790d109ea49e0826cb0279b7fe5eacd8";
    "ghcr.io/games-on-whales/prismlauncher:edge" =
      "ghcr.io/games-on-whales/prismlauncher@sha256:e2c610f666b019a2e31482641cab6c3330a24add41fd88f939a15f327bf9dda0";
    "ghcr.io/games-on-whales/retroarch:edge" =
      "ghcr.io/games-on-whales/retroarch@sha256:bbcf4523e589fc7177b522ce56ba9507c6530caaf1999e37b37062a189f18cf2";
    "ghcr.io/games-on-whales/wolf-ui:main" =
      "ghcr.io/games-on-whales/wolf-ui@sha256:cd6de1158b29068e4a4d4ce6312976067517239be97200a391be758a6ddfcf9b";
    "ghcr.io/games-on-whales/xfce:edge" =
      "ghcr.io/games-on-whales/xfce@sha256:2ce1db7432bcb60caf5b3da23ea0ad5a24f300f3e7f346045fd6ba74a477ebcd";
    "ghcr.io/edgarsaldivar/nardol-steam-tools:git-7748332dbd21b6dcb3ec1aa553f2b3a9cca8e17e" =
      "ghcr.io/edgarsaldivar/nardol-steam-tools@sha256:f503d58ab280159ae086cd966bfbb415053657f5808f1b0b51106949e53d69dc";
  };
  imageTags = builtins.attrNames imagePins;
  wolfConfigText = builtins.replaceStrings imageTags (map (tag: imagePins.${tag}) imageTags) (
    builtins.readFile ../modules/nixos/games/wolf-config.template.toml
  );
  wolfConfig = builtins.fromTOML wolfConfigText;
  xfceApp =
    profileId:
    let
      profile = builtins.head (builtins.filter (item: item.id == profileId) wolfConfig.profiles);
    in
    builtins.head (builtins.filter (app: app.title == "Desktop (xfce)") profile.apps);
  ownerXfce = xfceApp "user";
  guestXfce = xfceApp "guest";
  ownerXfceHostConfig = (builtins.fromJSON ownerXfce.runner.base_create_json).HostConfig;
  steamApps = lib.concatMap (
    profile: builtins.filter (app: (app.title or null) == "Steam") (profile.apps or [ ])
  ) wolfConfig.profiles;
  validateWolfConfig = import ../modules/nixos/games/wolf-validator.nix {
    inherit lib;
    paths = wolfPaths;
    ownerXfceImage = xfceVpnImage;
  };
  mapProfile =
    profileId: operation: configValue:
    configValue
    // {
      profiles = map (
        profile: if profile.id == profileId then operation profile else profile
      ) configValue.profiles;
    };
  mapApp =
    profileId: title: operation:
    mapProfile profileId (
      profile:
      profile
      // {
        apps = map (app: if app.title == title then operation app else app) profile.apps;
      }
    );
  addMount =
    mount: app:
    app
    // {
      runner = app.runner // {
        mounts = app.runner.mounts ++ [ mount ];
      };
    };
  malformedFixtures = [
    (wolfConfig // { profiles = wolfConfig.profiles ++ [ (builtins.head wolfConfig.profiles) ]; })
    (mapProfile "guest" (
      profile: profile // { apps = profile.apps ++ [ (builtins.head profile.apps) ]; }
    ) wolfConfig)
    (mapApp "guest" "Steam" (
      app:
      app
      // {
        runner = app.runner // {
          mounts = map (
            mount: builtins.replaceStrings [ wolfPaths.guest.steamapps ] [ wolfPaths.user.steamapps ] mount
          ) app.runner.mounts;
        };
      }
    ) wolfConfig)
    (mapApp "guest" "Steam" (addMount wolfPaths.user.mounts.mods) wolfConfig)
    (mapApp "guest" "Steam" (addMount "guest-data:/guest:rw") wolfConfig)
    (mapApp "guest" "Steam" (addMount "lutris:/var/lutris/:rw") wolfConfig)
    (mapApp "moonlight-profile-id" "Test ball" (
      app:
      app
      // {
        runner = app.runner // {
          run_cmd = "sh -c arbitrary-root-command";
        };
      }
    ) wolfConfig)
    (mapApp "guest" "Steam" (
      app:
      app
      // {
        runner = app.runner // {
          type = "process";
        };
      }
    ) wolfConfig)
    (mapApp "guest" "Steam" (app: app // { start_virtual_compositor = false; }) wolfConfig)
    (mapApp "user" "Desktop (xfce)" (
      app:
      app
      // {
        runner = app.runner // {
          devices = [ ];
        };
      }
    ) wolfConfig)
    (mapApp "user" "Desktop (xfce)" (
      app:
      app
      // {
        runner = app.runner // {
          mounts = lib.remove "/srv/wolf/data/xfce-vpn-netplan:/etc/netplan:rw" app.runner.mounts;
        };
      }
    ) wolfConfig)
  ];
  expectedGamingDirectories = [
    "d ${wolfPaths.user.steamapps} 0750 1000 1000 - -"
    "d ${wolfPaths.user.nonsteam} 0750 1000 1000 - -"
    "d ${wolfPaths.user.modStaging} 0750 1000 1000 - -"
    "d ${wolfPaths.user.mods} 0750 1000 1000 - -"
    "d ${wolfPaths.user.backups} 0750 1000 1000 - -"
    "d ${wolfPaths.user.downloads} 0750 1000 1000 - -"
    "d ${wolfPaths.user.logs} 0750 1000 1000 - -"
    "d ${wolfPaths.user.manifests} 0750 1000 1000 - -"
    "d ${wolfPaths.user.tools} 0750 1000 1000 - -"
    "d ${wolfPaths.guest.steamapps} 0750 1000 1000 - -"
    "d ${wolfPaths.guest.nonsteam} 0750 1000 1000 - -"
    "d ${wolfPaths.guest.modStaging} 0750 1000 1000 - -"
    "d ${wolfPaths.guest.mods} 0750 1000 1000 - -"
    "d ${wolfPaths.guest.backups} 0750 1000 1000 - -"
    "d ${wolfPaths.guest.downloads} 0750 1000 1000 - -"
    "d ${wolfPaths.guest.logs} 0750 1000 1000 - -"
    "d ${wolfPaths.guest.manifests} 0750 1000 1000 - -"
    "d ${wolfPaths.guest.tools} 0750 1000 1000 - -"
    "d /srv/wolf/data/xfce-vpn-netplan 0700 root root - -"
  ];
  wolfPreStart = cfg.systemd.services.docker-wolf.serviceConfig.ExecStartPre or [ ];
  wakeLink = cfg.systemd.network.links."10-nardol-rtl8125-wake";
  gamingTarget = cfg.systemd.targets.nardol-gaming;
  handover = cfg.systemd.services.nardol-gpu-handover;
  restore = cfg.systemd.services.nardol-inference-restore;
  inferenceService = cfg.systemd.services.docker-ikllama;
  inferenceSource = builtins.readFile ../hosts/nixos/nardol/inference.nix;
  gateSource = builtins.readFile ../modules/nixos/games/inference-gaming-gate.sh;
  # Activation and Restart=on-failure both start inference without an operator.
  # A symmetric stop edge would turn either event into a dropped game. The
  # handover must claim the GPU before its stop, and retain that claim until
  # the target stops; the gate must reject both the claim and the target.
  arbitrationBroken =
    !(gamingTarget.unitConfig."X-OnlyManualStart" or false)
    || (gamingTarget.unitConfig."X-StopOnReconfiguration" or true)
    || lib.elem "docker-ikllama.service" (gamingTarget.conflicts or [ ])
    || lib.elem "nardol-gaming.target" (inferenceService.conflicts or [ ])
    || !lib.elem "nardol-gaming.target" handover.requiredBy
    || !lib.elem "nardol-gaming.target" handover.partOf
    || !lib.elem "nardol-gaming.target" handover.before
    || !lib.elem "nardol-inference-restore.service" handover.after
    || !(handover.serviceConfig.RemainAfterExit or false)
    || (handover.serviceConfig.TimeoutStartSec or "") != "1140s"
    # A switch that restarts either one ends gaming mode: the target requires
    # the handover, and a stop is passed on to whatever requires it.
    || handover.restartIfChanged
    || restore.restartIfChanged
    # And this one stops Wolf, which requires it.
    || cfg.systemd.services.nardol-gaming-readiness.restartIfChanged
    || !lib.hasInfix "systemctl stop docker-ikllama.service" handover.script
    # A game takes the card from training too: the run saves before the release
    # probe, and carries on when gaming ends. A model never loads over a run.
    || !lib.hasInfix "systemctl stop gpu-train-nardol-4090.service" handover.script
    || !lib.hasInfix "start --no-block \${trainUnit} || true" (
      builtins.readFile ../modules/nixos/games/handover.nix
    )
    || !lib.hasSuffix " nardol" (toString cfg.fleet.gpuServe.games.nardol-4090.gate)
    || cfg.fleet.gpuSeats.seats.nardol-4090.gamingUnit != "nardol-gaming.target"
    || !lib.hasInfix "seatctl nardol-4090 may-load" (
      toString (inferenceService.serviceConfig.ExecCondition or "")
    )
    || !lib.hasInfix "inference-gaming-gate.sh" (toString cfg.fleet.gpuServe.games.nardol-4090.gate)
    || !lib.hasInfix "= active ]; then" handover.script
    || !lib.elem "nardol-gaming.target" restore.partOf
    || !lib.elem "nardol-gaming.target" restore.wantedBy
    || !lib.elem "nardol-gaming.target" restore.before
    || !lib.hasInfix "inference-gaming-gate.sh" (
      toString (inferenceService.serviceConfig.ExecCondition or "")
    )
    || !lib.elem "multi-user.target" inferenceService.wantedBy
    || !lib.hasInfix ''for unit in "$name-gaming.target" "$name-gpu-handover.service"'' gateSource
    || !lib.hasInfix ''if [ "$state" != inactive ]; then'' gateSource
    || !lib.hasInfix "systemctl stop nardol-gpu-handover.service" inferenceSource;

  # ⛔ The readiness check LATCHES, so something must re-run it after resume.
  #
  # nardol-gaming-readiness is RemainAfterExit=true — required, because
  # docker-wolf Requires= it and that dependency only holds while it reports
  # active. The cost is that it validates once at boot and never again, while
  # every assertion it makes (render node binding, nvidia_drm modeset, the CDI
  # spec, nvidia-smi reachability) is invalidated by a sleep transition.
  #
  # Without the resume unit a bad resume leaves the unit active, Wolf answering
  # its port, and the GPU unable to encode, with nothing reporting a fault. Pin
  # the whole wiring rather than the unit's existence: an ExecStart that no
  # longer restarts the readiness service, or a WantedBy that no longer covers
  # the sleep targets, is the same silent failure wearing the unit's name.
  resumeUnit = cfg.systemd.services.nardol-gaming-readiness-resume or null;
  sleepTargets = [
    "suspend.target"
    "hibernate.target"
    "hybrid-sleep.target"
    "suspend-then-hibernate.target"
  ];
  # ⛔ nardol must never suspend itself.
  #
  # The idle-suspend loop put long unattended GPU jobs to sleep mid-run, and the
  # owner removed it (see hosts/nixos/nardol/default.nix). Two things could
  # bring automatic sleep back: that loop restored from history, which is
  # caught here by its unit names, and logind's own IdleAction, which NixOS
  # leaves at ignore and which must stay there. A manual suspend is still
  # allowed, which is why the resume wiring above is still pinned.
  autoSuspend =
    cfg.systemd.timers ? nardol-idle-suspend
    || cfg.systemd.services ? nardol-idle-suspend
    || (cfg.services.logind.settings.Login.IdleAction or "ignore") != "ignore";

  resumeExec = if resumeUnit == null then "" else (resumeUnit.serviceConfig.ExecStart or "");
  verifyUnit = cfg.systemd.services.nardol-gaming-verify or null;
  resumeUnitBroken =
    resumeUnit == null
    || verifyUnit == null
    || !lib.all (t: lib.elem t (resumeUnit.wantedBy or [ ])) sleepTargets
    || !lib.all (t: lib.elem t (resumeUnit.after or [ ])) sleepTargets
    # It must drive the standalone verifier...
    || !lib.hasInfix "nardol-gaming-verify" resumeExec
    # ...and must NOT restart the gate. docker-wolf Requires= the gate and
    # systemd propagates a stop across Requires, so restarting it tears Wolf
    # down — wasteful when idle, and it would kill a live session. This exact
    # mistake shipped on 2026-09-12; Wolf's PID moved 27205 -> 27831 the moment
    # the gate deactivated. Forbidden by name, not merely replaced.
    || lib.hasInfix "restart nardol-gaming-readiness" resumeExec
    # The verifier must fail closed, or a host that cannot encode keeps serving.
    || !lib.elem "nardol-gaming-halt-wolf.service" (verifyUnit.onFailure or [ ])
    # Nothing may depend on the verifier, or running it inherits the same
    # stop-propagation problem it exists to avoid.
    || lib.any (
      svc: lib.elem "nardol-gaming-verify.service" ((svc.requires or [ ]) ++ (svc.requisite or [ ]))
    ) (lib.attrValues cfg.systemd.services)
    || !cfg.systemd.services.nardol-gaming-readiness.serviceConfig.RemainAfterExit;
in
if autoSuspend then
  throw "nardol must never suspend itself: no nardol-idle-suspend timer or service, and logind IdleAction must stay ignore (a manual suspend is fine)"
else if resumeUnitBroken then
  throw "nardol-gaming-readiness latches (RemainAfterExit); nardol-gaming-readiness-resume must restart it on every sleep target, or a bad resume leaves the host reporting ready while unable to encode"
else if arbitrationBroken then
  throw "nardol gaming arbitration must stop inference only from the latched handover and skip unsolicited inference starts while gaming owns the GPU"
else if cfg.services.xserver.enable then
  throw "nardol must remain headless; the NVIDIA selector must not enable X11"
else if cfg.programs.steam.enable || !cfg.hardware.steam-hardware.enable then
  throw "nardol must keep only Steam hardware rules; the client belongs inside Wolf"
else if
  !nvidia.open
  || !nvidia.modesetting.enable
  || !nvidia.nvidiaPersistenced
  # ⛔ Suspend safety. powerManagement.enable is what installs
  # nvidia-suspend/resume/hibernate; without those units nothing drives
  # /proc/driver/nvidia/suspend and GPU state is not saved across S3. The
  # resulting failure is silent — nardol-gaming-readiness is
  # RemainAfterExit=true so it keeps reporting active from its boot-time run,
  # and Wolf keeps answering its port, on a host that cannot encode a frame.
  # Measured off on the live host 2026-09-12 while /proc/driver/nvidia/suspend
  # existed and went unused. finegrained must stay off: it is Optimus laptop
  # runtime-D3 and conflicts with nvidiaPersistenced.
  || !nvidia.powerManagement.enable
  || nvidia.powerManagement.finegrained
  || nvidia.nvidiaSettings
  || nvidia.package.version != expectedNvidiaVersion
  ||
    nvidia.package.open.version != "${expectedNvidiaVersion}-${cfg.boot.kernelPackages.kernel.version}"
  || nvidia.package.persistenced.version != expectedNvidiaVersion
then
  throw "nardol NVIDIA must use the headless open-module production-driver contract pinned to ${expectedNvidiaVersion}"
else if
  !cfg.hardware.nvidia-container-toolkit.enable
  || cfg.virtualisation.docker.enableNvidia
  || cfg.virtualisation.docker.daemon.settings.data-root != "/srv/docker"
  || !(cfg.virtualisation.docker.daemon.settings.runtimes ? nvidia)
  || !lib.elem "/srv/docker" cfg.systemd.services.docker.unitConfig.RequiresMountsFor
then
  throw "nardol Docker GPU/runtime or SN850X data-root contract changed"
else if
  wolf.image != expectedWolfImage
  || wolf.pull != "missing"
  || wolf.privileged
  || wolf.networks != [ "host" ]
  || wolf.environment.__EGL_VENDOR_LIBRARY_FILENAMES != expectedEglVendorFiles
  || wolf.environment.HOST_APPS_STATE_FOLDER != "/var/lib/wolf"
  || wolf.environment.LD_LIBRARY_PATH != expectedNvrtcContainerPath
  || wolf.environment.WOLF_PULSE_IMAGE != expectedPulseImage
  || wolf.environment.WOLF_USE_ZERO_COPY != "FALSE"
  || !lib.any (lib.hasInfix "nardol-wolf-config-policy") wolfPreStart
  || !lib.elem "/srv/wolf/data:/var/lib/wolf:rw" wolf.volumes
  || lib.elem "/srv/wolf/config:/etc/wolf:rw" wolf.volumes
  || !lib.elem expectedNvrtcMount wolf.volumes
  || !validateWolfConfig wolfConfig
  || !lib.all (fixture: !(validateWolfConfig fixture)) malformedFixtures
  || ownerXfce.runner.image != xfceVpnImage
  || ownerXfce.runner.devices != [ "/dev/net/tun:/dev/net/tun:rwm" ]
  || !lib.elem "/srv/wolf/data/xfce-vpn-netplan:/etc/netplan:rw" ownerXfce.runner.mounts
  || !lib.elem "NET_ADMIN" ownerXfceHostConfig.CapAdd
  || ownerXfceHostConfig.NetworkMode != "bridge"
  || guestXfce.runner.image != imagePins."ghcr.io/games-on-whales/xfce:edge"
  || guestXfce.runner.devices != [ ]
  || lib.elem "/srv/wolf/data/xfce-vpn-netplan:/etc/netplan:rw" guestXfce.runner.mounts
  || !lib.elem "/dev/uinput:/dev/uinput" wolf.devices
  || !lib.elem "/dev/uhid:/dev/uhid" wolf.devices
  || !lib.all (rule: lib.elem rule cfg.systemd.tmpfiles.rules) expectedGamingDirectories
then
  throw "nardol Wolf image policy, privilege, state, network, NVIDIA EGL/NVRTC/copy-path, or input contract changed"
else if
  builtins.length steamApps != 2
  || !lib.all (app: lib.elem expectedMicMount app.runner.mounts) steamApps
  ||
    micInit.text != ''
      # Sourced by the Games on Whales entrypoint before it starts Steam.
      export PULSE_SOURCE=${expectedMicSource}
    ''
  || micInit.mode != "0444"
  || !lib.elem "multi-user.target" vbanService.wantedBy
  || !lib.elem "docker-wolf.service" vbanService.requires
  || !lib.elem "docker-wolf.service" vbanService.after
  || !lib.elem "docker-wolf.service" vbanService.partOf
  || vbanService.serviceConfig.Restart != "on-failure"
  || !vbanService.serviceConfig.DynamicUser
  || !lib.hasInfix "nardol-vban-mic-prepare" vbanService.preStart
  || !lib.hasInfix "nardol-vban-mic-cleanup" vbanService.postStop
  || !lib.hasInfix "--ipaddress=${expectedVbanClientAddress}" vbanService.script
  || !lib.hasInfix "--port=${toString expectedVbanPort}" vbanService.script
  || !lib.hasInfix "--streamname=${expectedVbanStream}" vbanService.script
  || !lib.hasInfix "--backend=pulseaudio" vbanService.script
  || !lib.hasInfix "--device=nardol_client_mic_sink" vbanService.script
  || !lib.hasInfix "iptables -w -A nixos-fw" cfg.networking.firewall.extraCommands
  || !lib.hasInfix "-i eth0" cfg.networking.firewall.extraCommands
  # ⛔ The firewall rule above matches `-i eth0`, so the interface NAME is part of
  # this contract -- assert it is DECLARED rather than inherited.
  #
  # nardol has predictable naming enabled (no net.ifnames=0) and udev computes
  # enp9s0 for this card. It is eth0 only because a matching .link file with no
  # NamePolicy suppresses renaming. Without pinning Name here, adding a NamePolicy
  # to that link -- or deleting it -- renames the card and the VBAN rule stops
  # matching, silently: the microphone simply stops working, with no error anywhere.
  || (cfg.systemd.network.links."10-nardol-rtl8125-wake".linkConfig.Name or null) != "eth0"
  || !lib.hasInfix expectedVbanFirewallSource cfg.networking.firewall.extraCommands
  || !lib.hasInfix expectedVbanFirewallPort cfg.networking.firewall.extraCommands
  || !lib.hasInfix "-j nixos-fw-accept" cfg.networking.firewall.extraCommands
  || !lib.hasInfix "iptables -w -D nixos-fw" cfg.networking.firewall.extraStopCommands
  || !lib.hasInfix expectedVbanFirewallSource cfg.networking.firewall.extraStopCommands
  || !lib.hasInfix expectedVbanFirewallPort cfg.networking.firewall.extraStopCommands
  || lib.elem expectedVbanPort cfg.networking.firewall.allowedUDPPorts
  || cfg.networking.nftables.enable
  || !lib.hasInfix ''rev = "v''${finalAttrs.version}";'' vbanPackageText
  || !lib.hasInfix "sha256-Zt+n2ESKH2Q10kS7GyKGfDEMfVkAQDzvjhseTO/dbxs=" vbanPackageText
then
  throw "nardol VBAN microphone receiver, Pulse source, Steam mount, pin, or source-scoped firewall contract changed"
else if
  !lib.all (app: lib.elem expectedGameFocusMount app.runner.mounts) steamApps
  || gameFocusRule.source != ../modules/nixos/games/wolf/sway-game-focus.conf
  || gameFocusRule.mode != "0444"
  || !lib.all (app: lib.elem expectedValheimMount app.runner.mounts) steamApps
  ||
    cfg.environment.etc."nardol/valheim-launch".source != ../modules/nixos/games/wolf/valheim-launch.sh
  || cfg.environment.etc."nardol/valheim-launch".mode != "0555"
then
  # Without this rule native Linux games launch hidden behind fullscreen Big
  # Picture: audio plays but the stream shows only the Steam launcher.
  throw "nardol Steam sessions must mount the host-owned sway game-focus rule"
else if
  !cfg.hardware.uinput.enable
  || !lib.elem "uhid" cfg.boot.kernelModules
  || cfg.users.users.edgar.uid != 1000
  || cfg.users.groups.edgar.gid != 1000
  || wakeLink.matchConfig.MACAddress != "1c:86:0b:3f:08:53"
  || wakeLink.linkConfig.WakeOnLan != "magic"
  || !lib.elem nardolPkgs.ethtool cfg.environment.systemPackages
then
  throw "nardol Wolf input, persistent UID/GID, or headless wake contract changed"
else
  pkgs.runCommand "nardol-gaming-contract-ok"
    {
      GATE_SCRIPT = ../modules/nixos/games/inference-gaming-gate.sh;
      handover = builtins.unsafeDiscardStringContext handover.script;
      passAsFile = [ "handover" ];
      nativeBuildInputs = [ pkgs.gawk ];
    }
    ''
      bash ${./nardol-gaming-gate-test.sh}

      # The handover against a fake driver. Wolf keeps a CUDA context after its
      # first stream; anything else on the card must still refuse the game.
      mkdir bin
      printf '#!%s\n[ "$1 $2" = "-i ${
        (lib.findFirst (s: s.id == "nardol-4090") null (import ../lib/gpu-seats.nix).seats).uuid
      }" ] || exit 9\ncase "$*" in *compute-apps*) cat apps ;; *) cat used ;; esac\n' "$BASH" > bin/smi
      printf '#!%s\n[ "$1" != show ] || echo inactive\n' "$BASH" > bin/systemctl
      chmod +x bin/*
      sed -E -e "s|/nix/store/[^ ]*/nvidia-smi|$PWD/bin/smi|" -e "s|/nix/store/[^ ]*/systemctl|$PWD/bin/systemctl|g" \
        -e 's|/nix/store/[^ ]*/awk|awk|' -e 's|^( *)[^ ]*seatctl |\1true |' "$handoverPath" > handover
      ! grep -q /nix/store/ handover || { grep /nix/store/ handover; exit 1; }
      sleep() { :; }; export -f sleep
      hand() { printf '%b' "$1" > apps; echo "$2" > used; bash -e handover > out 2>&1; }
      bad() { echo "handover: $1"; cat out; exit 1; }
      hand "" 1 || bad "refused an empty card"
      hand '/wolf/wolf, 412\n' 777 || bad "Wolf's own context refuses the game"
      ! hand '/wolf/wolf, 412\npython3, 300\n' 1000 || bad "started over another program"
      ! hand 'python3, 300\n' 400 || bad "started over a small program"
      ! hand '/wolf/wolf, 412\n' 9000 || bad "started before the memory was back"
      touch $out
    ''
