# The decisions of edoras's RTX 3090 fan curve (hosts/nixos/edoras/fan-curve.nix):
# the two curves, every reason the driver gets the fans back, the fail-safe on a
# missing GDDR6X reading, and the yield to a hand-started copy. No GPU needed:
# importing pynvml loads no library until nvmlInit, which the tests never call.
{ pkgs, ... }:
let
  python = pkgs.python3.withPackages (ps: [
    ps.pytest
    ps.nvidia-ml-py
  ]);
in
pkgs.runCommand "edoras-fan-curve-tests" { nativeBuildInputs = [ python ]; } ''
  export HOME="$TMPDIR/home"
  mkdir -p "$HOME"
  export PYTHONPYCACHEPREFIX="$TMPDIR/pycache"
  # The whole edoras directory, because the tests import ../scripts/ (see
  # checks/wolf-reconciler.nix for the same lesson).
  python -m pytest -q -p no:cacheprovider ${../hosts/nixos/edoras}/tests
  touch "$out"
''
