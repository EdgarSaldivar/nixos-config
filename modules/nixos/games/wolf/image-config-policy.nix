{
  config,
  lib,
  pkgs,
}:
let
  eglantine = config.fleet.games.eglantine;
  validEglantineImage =
    eglantine.image != null && builtins.match "[^@]+@sha256:[0-9a-f]{64}" eglantine.image != null;
  eglantineEnabled = eglantine.enable && validEglantineImage;
  eglantineFragment =
    if eglantineEnabled then
      builtins.replaceStrings [ "@EGLANTINE_IMAGE@" ] [ eglantine.image ] (
        builtins.readFile ../eglantine.template.toml
      )
    else
      "";
  parsedEglantine = builtins.fromTOML ("[[profiles]]\nid = 'user'\n" + eglantineFragment);
  eglantineApp =
    if eglantineEnabled then builtins.head ((builtins.head parsedEglantine.profiles).apps) else null;
  # Multi-architecture GoW manifests resolved on 2026-08-07; the Nardol Steam
  # toolbox was built, scanned, and attested on 2026-08-08. Update the
  # controller, template, and child pins together, then run a Moonlight smoke
  # test instead of letting any of these root-equivalent containers drift.
  wolfImage = "ghcr.io/games-on-whales/wolf@sha256:1e90e85a0527ea399e239efc9a1331d7fd702045c8540ec8cf0c816fdf090aa8";
  steamToolsTag = "ghcr.io/edgarsaldivar/nardol-steam-tools:git-7748332dbd21b6dcb3ec1aa553f2b3a9cca8e17e";
  steamToolsImage = "ghcr.io/edgarsaldivar/nardol-steam-tools@sha256:f503d58ab280159ae086cd966bfbb415053657f5808f1b0b51106949e53d69dc";
  upstreamSteamImage = "ghcr.io/games-on-whales/steam@sha256:ded0b1b47acd9adb8af9f068342f26ac31008904d9bbb91045d1a04e7d66a632";
  xfceVpnImage = import ./xfce-vpn-image.nix;
  wolfImagePins = {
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
    "ghcr.io/games-on-whales/pulseaudio:master" =
      "ghcr.io/games-on-whales/pulseaudio@sha256:5f05a7102bdb6c464a96cb33770eb10c7fb6ca0c007961e3edd5915907643bed";
    "ghcr.io/games-on-whales/retroarch:edge" =
      "ghcr.io/games-on-whales/retroarch@sha256:bbcf4523e589fc7177b522ce56ba9507c6530caaf1999e37b37062a189f18cf2";
    "${steamToolsTag}" = steamToolsImage;
    "ghcr.io/games-on-whales/wolf-ui:main" =
      "ghcr.io/games-on-whales/wolf-ui@sha256:cd6de1158b29068e4a4d4ce6312976067517239be97200a391be758a6ddfcf9b";
    "ghcr.io/games-on-whales/xfce:edge" =
      "ghcr.io/games-on-whales/xfce@sha256:2ce1db7432bcb60caf5b3da23ea0ad5a24f300f3e7f346045fd6ba74a477ebcd";
  };
  # Normalise older toolbox and upstream configs without rewriting unrelated app
  # state. These sources are migration inputs, not valid template identities.
  wolfImageMigrations = {
    "ghcr.io/edgarsaldivar/nardol-xfce-vpn@sha256:4252c70cfd61ec9f823ecf68bc04f208dccf1a818ff6ebcc3de39266656563b6" =
      xfceVpnImage;
    "ghcr.io/edgarsaldivar/nardol-steam-tools:git-214fce8091fc0524d64996a3b225ee3a98251c36" =
      steamToolsImage;
    "ghcr.io/edgarsaldivar/nardol-steam-tools@sha256:629951ab9461def4aa78424d45a5748c7a114b421a46c68a86609126cb1238d8" =
      steamToolsImage;
    "ghcr.io/games-on-whales/steam:edge" = steamToolsImage;
    "${upstreamSteamImage}" = steamToolsImage;
  }
  // lib.optionalAttrs eglantineEnabled {
    # Previously deployed Eglantine images are reviewed migration sources.
    "ghcr.io/edgarsaldivar/nardol-eglantine-wolf@sha256:4c2239f622b40685a48a3628969f2f26e639032695aa4bb472e3f44892d2d107" =
      eglantine.image;
    "ghcr.io/edgarsaldivar/nardol-eglantine-wolf@sha256:4a68643349a14c0b1baba497f0c0a514f90dc651e9dbfc4289256ad6daaa3022" =
      eglantine.image;
    "ghcr.io/edgarsaldivar/nardol-eglantine-wolf@sha256:5884b9425df8dec6bf0d45a6288ffd560116adfa508cbd2c9459eccfa73455e5" =
      eglantine.image;
    "ghcr.io/edgarsaldivar/nardol-eglantine-wolf@sha256:b46034472c56b56a7f7a06ec93de6af959383b6eadd97be440dfa92e24211a4b" =
      eglantine.image;
  };
  wolfPaths = import ../wolf-paths.nix;
  wolfImageTags = builtins.attrNames wolfImagePins;
  wolfConfigBase =
    builtins.replaceStrings
      [ "hostname = \"Wolf\"" ]
      [ "hostname = \"${config.fleet.games.streamName}\"" ]
      (builtins.readFile ../wolf-config.template.toml);
  guestMarker = "# Guest receives only the independently persisted Steam and desktop surfaces.";
  wolfConfigSource =
    if eglantineEnabled then
      builtins.replaceStrings [ guestMarker ] [ (eglantineFragment + "\n" + guestMarker) ] wolfConfigBase
    else
      wolfConfigBase;
  wolfConfigText = builtins.replaceStrings wolfImageTags (map (
    tag: wolfImagePins.${tag}
  ) wolfImageTags) wolfConfigSource;
  wolfConfigImageLines = builtins.filter (
    line: builtins.match "[[:space:]]*image[[:space:]]*=.*" line != null
  ) (lib.splitString "\n" wolfConfigText);
  wolfConfigData = builtins.fromTOML wolfConfigText;
  validateWolfConfig = import ../wolf-validator.nix {
    inherit lib;
    paths = wolfPaths;
    optionalApp = eglantineApp;
    ownerXfceImage = xfceVpnImage;
  };
  wolfConfigTemplate = pkgs.writeText "nardol-wolf-config.toml" wolfConfigText;
  wolfImageRewrites = wolfImagePins // wolfImageMigrations;
  wolfPathsJson = pkgs.writeText "nardol-wolf-paths.json" (builtins.toJSON wolfPaths);
  wolfImageRewritesJson = pkgs.writeText "nardol-wolf-image-rewrites.json" (
    builtins.toJSON wolfImageRewrites
  );
  wolfState = "/srv/wolf";
  wolfHostStatePath = "${wolfState}/data";
  wolfContainerStatePath = "/var/lib/wolf";
  wolfPython = pkgs.python3.withPackages (pythonPackages: [ pythonPackages.tomlkit ]);
  wolfConfigPolicy = pkgs.writeShellApplication {
    name = "nardol-wolf-config-policy";
    text = ''
      exec ${wolfPython}/bin/python ${../wolf-reconcile.py} \
        --template ${wolfConfigTemplate} \
        --config ${wolfHostStatePath}/cfg/config.toml \
        --paths-json ${wolfPathsJson} \
        --rewrites-json ${wolfImageRewritesJson}
    '';
  };
in
{
  inherit
    validateWolfConfig
    wolfConfigData
    wolfConfigImageLines
    wolfConfigPolicy
    wolfContainerStatePath
    wolfHostStatePath
    wolfImage
    wolfImagePins
    wolfImageRewrites
    ;

  configuration = {
    assertions = [
      {
        assertion = !eglantine.enable || validEglantineImage;
        message = "fleet.games.eglantine.image must be an actual digest-pinned registry image when enabled";
      }
    ];
    # Wolf derives both cfg/ (configuration, certificate, and pairing) and
    # profile-data/ from HOST_APPS_STATE_FOLDER, so keep that combined state on
    # the encrypted SSD and separate only the large shared game library.
    systemd.tmpfiles.rules = [
      "d /srv/games 0750 1000 1000 - -"
      "d ${wolfPaths.user.nonsteam} 0750 1000 1000 - -"
      "d ${wolfPaths.user.steamapps} 0750 1000 1000 - -"
      # Hardlink/atomic-rename deployers need staging inside the same container
      # mount as their game targets, not merely on the same host filesystem.
      "d ${wolfPaths.user.modStaging} 0750 1000 1000 - -"
      "d ${wolfPaths.user.mods} 0750 1000 1000 - -"
      "d ${wolfPaths.user.backups} 0750 1000 1000 - -"
      "d ${wolfPaths.user.downloads} 0750 1000 1000 - -"
      "d ${wolfPaths.user.logs} 0750 1000 1000 - -"
      "d ${wolfPaths.user.manifests} 0750 1000 1000 - -"
      "d ${wolfPaths.user.tools} 0750 1000 1000 - -"
      "d ${wolfPaths.guest.nonsteam} 0750 1000 1000 - -"
      "d ${wolfPaths.guest.steamapps} 0750 1000 1000 - -"
      "d ${wolfPaths.guest.modStaging} 0750 1000 1000 - -"
      "d ${wolfPaths.guest.mods} 0750 1000 1000 - -"
      "d ${wolfPaths.guest.backups} 0750 1000 1000 - -"
      "d ${wolfPaths.guest.downloads} 0750 1000 1000 - -"
      "d ${wolfPaths.guest.logs} 0750 1000 1000 - -"
      "d ${wolfPaths.guest.manifests} 0750 1000 1000 - -"
      "d ${wolfPaths.guest.tools} 0750 1000 1000 - -"
      "d ${wolfState} 0750 root root - -"
      "d ${wolfHostStatePath} 0750 1000 1000 - -"
      "d ${wolfHostStatePath}/xfce-vpn-netplan 0700 root root - -"
      "d /run/wolf 0755 root root - -"
    ]
    ++ lib.optionals eglantineEnabled [
      "d /srv/games/switch 0750 1000 1000 - -"
    ];
  };
}
