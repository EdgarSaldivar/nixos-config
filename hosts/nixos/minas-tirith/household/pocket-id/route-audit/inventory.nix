# Evaluation only: use a local, already available nixpkgs lib. No flake lookup,
# derivations, imports from derivations, secret reads, or delivery module import.
{ libPath }:
let
  lib = import libPath;
  minas = ../../..;
  catalog = import (minas + /traefik-routes/catalog.nix) {
    pinCollectorRelease = import (minas + /pin-collector-release.nix);
    dungeonScriberRelease = import (minas + /dungeon-scriber-release.nix);
  };
  rendering = import (minas + /traefik-routes/render.nix) {
    inherit lib;
    inherit (catalog) authentikRollout legacyBasicAuthFallbackRoutes routes;
    # Capture exactly what production would pass to writeText. Do not duplicate
    # rule construction or infer middleware attachments from the rollout list.
    pkgs.writeText = name: text: { inherit name text; };
  };
  sources = [
    "traefik-routes/catalog.nix"
    "traefik-routes/render.nix"
    "pin-collector-release.nix"
    "pin-collector-server-release.nix"
    "dungeon-scriber-release.nix"
    "manifests/traefik.yaml"
    "household/pocket-id/route-audit/inventory.nix"
  ];
in
{
  schema = 1;
  libraryPath = toString libPath;
  inherit catalog;
  inherit (rendering) managedNames;
  files = map (entry: entry.file) rendering.rendered ++ [ rendering.authentikGateFile ];
  ingressManifest = builtins.readFile (minas + /manifests/traefik.yaml);
  sourceHashes = builtins.listToAttrs (
    map (name: {
      inherit name;
      value = builtins.hashFile "sha256" (minas + "/${name}");
    }) sources
  );
}
