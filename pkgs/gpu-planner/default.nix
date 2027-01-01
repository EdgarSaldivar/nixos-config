{ buildGoModule, lib }:
buildGoModule {
  pname = "gpu-planner";
  version = "0.1.0";
  src = ./.;
  vendorHash = null; # stdlib only, deliberately
  meta = {
    description = "Says which GPU card could take over when another is busy";
    mainProgram = "gpu-planner";
    # Runs on Linux; darwin is listed so the Mac can build it and run its tests.
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
}
