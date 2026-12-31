{ pkgs, lib, ... }:

# The helper that makes a training loop pausable (pkgs/seat-run), against real
# PyTorch: a fake would hide exactly what matters, how torch keeps its state.
# Linux only. That is where runs happen, and torch is over a gigabyte.
let
  onLinux = pkgs.stdenv.hostPlatform.isLinux;
in
pkgs.runCommand "seat-run-ok"
  {
    nativeBuildInputs = [
      pkgs.shellcheck
      (if onLinux then pkgs.python3.withPackages (p: [ p.torch ]) else pkgs.python3)
    ];
  }
  ''
    shellcheck ${../pkgs/seat-run/run.sh} ${../pkgs/seat-run/try.sh}
    cp ${../pkgs/seat-run}/*.py .
    python3 -m py_compile *.py
    python3 test_prove.py
    ${lib.optionalString onLinux "HOME=$PWD USER=test python3 test_seat_run.py"}
    touch $out
  ''
