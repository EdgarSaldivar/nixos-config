{ buildGoModule, lib }:
buildGoModule {
  pname = "gpu-router";
  version = "1.0.0";
  src = ./.;
  # Standard library only, and deliberately so: this is in the path of every
  # voice command.
  vendorHash = null;
  meta = {
    description = "One address for the models on every GPU card";
    mainProgram = "gpu-router";
    platforms = lib.platforms.unix;
  };
}
