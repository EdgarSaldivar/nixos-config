{ buildGoModule, lib }:
buildGoModule {
  pname = "gpu-seatd";
  version = "0.1.0";
  src = ./.;
  vendorHash = null; # stdlib only, deliberately
  meta = {
    description = "Read-only status of every GPU on a host";
    mainProgram = "gpu-seatd";
    # Runs on Linux; darwin is listed so the Mac can build it and run its tests.
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
}
