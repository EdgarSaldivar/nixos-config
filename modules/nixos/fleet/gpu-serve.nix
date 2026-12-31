# Serve one chosen model on each GPU of this host, switchable while it runs.
#
# The cards are lib/gpu-seats.nix, what each may serve is lib/seat-models.nix,
# and how an engine starts is lib/engines. A card's choice is one word in
# /var/lib/gpu-seats/<id>: a model, or `free`. It survives reboots.
#
#   sudo seatctl                              the cards and their choices
#   sudo seatctl erelas-3090 serve <model>
#   sudo seatctl erelas-3090 free             stop, and stay empty after a reboot
#   sudo seatctl erelas-3090 restore          back to the default model
#
# ⛔ IT NEVER TAKES A CARD FROM ANYTHING ELSE. A held job lock, or a program that
# is not ours with more than 1.5 GB on the card, stops both the command and the
# unit's own start (at boot, after a deploy, after a crash). It says who, and
# nothing is stopped to make room.
#
# nardol keeps its own module (hosts/nixos/nardol/inference.nix): it also hands
# its card to games, which this does not know about.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet.gpuServe;
  models = import ../../../lib/seat-models.nix;
  seats = lib.filter (s: s.host == config.networking.hostName && models ? ${s.id}) (
    (import ../../../lib/gpu-seats.nix).seats
  );
  engines = {
    ninfer = import ../../../lib/engines/ninfer.nix;
    qengine = import ../../../lib/engines/qengine.nix;
    seppia = import ../../../lib/engines/seppia.nix;
  };
  stateDir = "/var/lib/gpu-seats";
  unitOf = s: "gpu-seat-${s.id}";
  nvidiaSmi = "${config.hardware.nvidia.package.bin}/bin/nvidia-smi";

  # The full `docker run` for one model on one card. Published on loopback only;
  # the tailnet reaches it through `tailscale serve` below.
  runArgs =
    s: m:
    [
      "run"
      "--name=${unitOf s}"
      "--log-driver=journald"
      "--rm"
      "--pull"
      "missing"
      "--device=nvidia.com/gpu=${s.uuid}"
      "--cap-drop"
      "ALL"
      "--security-opt"
      "no-new-privileges"
    ]
    ++ engines.${m.engine}.containerArgs {
      publish = "127.0.0.1:${toString models.${s.id}.port}";
      inherit (cfg) modelRoot;
    } m;

  launcher =
    s:
    let
      mine = models.${s.id};
    in
    ''
      choice=$(cat ${stateDir}/${s.id} 2>/dev/null || true)
      fell=0
      case "''${choice:=${mine.default}}" in
        ${lib.concatStringsSep " | " (lib.attrNames mine.models)}) ;;
        *)
          # A model can leave the list while its name is still saved, after a
          # rollback for one. Serving the default beats serving nothing.
          echo "gpu-seat: unknown model '$choice'; serving ${mine.default}" >&2
          choice=${mine.default}
          fell=1
          ;;
      esac
      case "$choice" in
      ${lib.concatStringsSep "\n" (
        lib.mapAttrsToList (name: m: ''
          ${name})
            echo "gpu-seat: serving ${name} on ${m.engine}" >&2
            printf 'profile=%s\nengine=%s\nstarted=%(%s)T\nfallback=%s\n' ${name} ${m.engine} -1 "$fell" > "$RUNTIME_DIRECTORY/serving"
            exec docker ${lib.escapeShellArgs (runArgs s m)}
            ;;'') mine.models
      )}
      esac
    '';

  seatctl = pkgs.writeShellApplication {
    name = "seatctl";
    runtimeInputs = with pkgs; [
      config.systemd.package
      coreutils
      curl
      gawk
      gnused
      util-linux
    ];
    text = ''
      STATE=${stateDir}
      SEATS="${lib.concatMapStringsSep " " (s: s.id) seats}"
      load() {
        locks=()
        case "$1" in
        ${lib.concatMapStringsSep "\n" (s: ''
          ${s.id})
            uuid=${s.uuid}
            port=${toString models.${s.id}.port}
            default=${models.${s.id}.default}
            models="${lib.concatStringsSep " " (lib.attrNames models.${s.id}.models)}"
            locks=(${lib.escapeShellArgs s.locks})
            ;;'') seats}
          *) echo "no card '$1' here that can serve; this host has: $SEATS" >&2; exit 2 ;;
        esac
        seat=$1
        unit=gpu-seat-$1
      }
      chosen() { local c; c=$(cat "$STATE/$seat" 2>/dev/null || true); echo "''${c:-$default}"; }
      save() { mkdir -p "$STATE"; echo "$1" > "$STATE/$seat"; }
      serving() { sed -n "s/^$1=//p" "/run/$unit/serving" 2>/dev/null || true; }

      # Who else has this card, or nothing. Our own server is not "else".
      other_user() {
        local l pid
        for l in "''${locks[@]}"; do
          # Shared and instant: it fails only while a job holds the lock. Never
          # on a missing file, which flock would create as root's.
          if [ -e "$l" ] && ! flock -n -s "$l" true; then
            echo "a job holds $(basename "$(dirname "$l")")/$(basename "$l")"
            return
          fi
        done
        [ "$(systemctl show -P ActiveState "$unit")" = active ] && return
        pid=$(${nvidiaSmi} --query-compute-apps=gpu_uuid,pid,used_memory --format=csv,noheader,nounits 2>/dev/null |
          awk -F', *' -v u="$uuid" '$1 == u && $3 + 0 >= 1536 { print $2; exit }') || true
        [ -z "$pid" ] || echo "another program is using it: $(cat "/proc/$pid/comm" 2>/dev/null || echo unknown) (pid $pid)"
      }

      wait_ready() {
        local state
        for _ in $(seq 300); do
          state=$(systemctl show -P ActiveState "$unit")
          case "$state" in failed | inactive) break ;; esac
          if [ "$state" = active ] && curl -fsS -m 2 "http://127.0.0.1:$port/v1/models" >/dev/null 2>&1; then
            echo "$seat: serving $(serving profile)"
            return 0
          fi
          sleep 2
        done
        echo "$seat: $1 did not start; see: journalctl -u $unit" >&2
        return 1
      }

      if [ $# = 0 ]; then
        for s in $SEATS; do
          load "$s"
          echo "$seat: $(chosen) ($(systemctl show -P ActiveState "$unit"))"
          for m in $models; do echo "  $m"; done
        done
        exit 0
      fi

      load "$1"
      verb=''${2:-}
      want=''${3:-}
      [ "$verb" != restore ] || { verb=serve; want=$default; }
      case "$verb" in
        serve)
          case " $models " in
            *" $want "*) [ -n "$want" ] ;;
            *) echo "$seat cannot serve '$want'; it has: $models" >&2; exit 2 ;;
          esac
          who=$(other_user)
          if [ -n "$who" ]; then echo "$seat is busy: $who. Nothing was changed." >&2; exit 1; fi
          if [ "$(systemctl show -P ActiveState "$unit")" = active ] && [ "$(serving profile)" = "$want" ]; then
            save "$want"
            echo "$seat: already serving $want"
            exit 0
          fi
          save "$want"
          # A unit that hit its restart limit refuses every start until this.
          systemctl reset-failed "$unit" 2>/dev/null || true
          systemctl restart "$unit"
          wait_ready "$want"
          ;;
        free)
          save free
          systemctl stop "$unit"
          systemctl reset-failed "$unit" 2>/dev/null || true
          echo "$seat: free"
          ;;
        may-start)
          # The unit's ExecCondition: 1 skips the start without failing it.
          if [ "$(chosen)" = free ]; then echo "$seat is set to free"; exit 1; fi
          who=$(other_user)
          if [ -n "$who" ]; then echo "not starting $seat: $who"; exit 1; fi
          ;;
        *) echo "usage: seatctl [<card> serve <model> | free | restore]" >&2; exit 2 ;;
      esac
    '';
  };
in
{
  options.fleet.gpuServe = {
    enable = lib.mkEnableOption "switchable model serving on this host's GPUs";
    modelRoot = lib.mkOption {
      type = lib.types.str;
      example = "/srv/models";
      description = "The host folder every model path in lib/seat-models.nix is relative to.";
    };
    after = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Units a server starts after, such as the card's power cap.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = seats != [ ];
        message = "fleet.gpuServe: ${config.networking.hostName} has no card in lib/seat-models.nix";
      }
    ];

    environment.systemPackages = [ seatctl ];

    systemd.services =
      lib.listToAttrs (
        map (
          s:
          lib.nameValuePair (unitOf s) {
            description = "Model server on the ${s.card}";
            wantedBy = [ "multi-user.target" ];
            wants = [ "network-online.target" ];
            requires = [ "docker.service" ];
            after = [
              "docker.service"
              "docker.socket"
              "network-online.target"
              "nvidia-persistenced.service"
              "nvidia-container-toolkit-cdi-generator.service"
            ]
            ++ cfg.after;
            path = [
              config.virtualisation.docker.package
              pkgs.coreutils
            ];
            preStart = "docker rm -f ${unitOf s} || true";
            script = launcher s;
            preStop = "docker stop ${unitOf s} || true";
            postStop = "docker rm -f ${unitOf s} || true";
            # [Unit] options, not serviceConfig: see nardol's inference.nix.
            startLimitBurst = 5;
            startLimitIntervalSec = 600;
            serviceConfig = {
              ExecCondition = "${seatctl}/bin/seatctl ${s.id} may-start";
              Restart = "on-failure";
              RestartSec = "30s";
              TimeoutStartSec = 0;
              TimeoutStopSec = 120;
              RuntimeDirectory = unitOf s;
              # SIGTERM and SIGKILL on a requested stop are clean exits.
              SuccessExitStatus = "143 137";
            };
          }
        ) seats
      )
      // {
        # The same shape as edoras's vllm-tailnet-serve: plain HTTP inside
        # WireGuard, on the tailnet addresses only. The engines have no login.
        gpu-serve-tailnet = {
          description = "Offer this host's model servers to the tailnet";
          wantedBy = [ "multi-user.target" ];
          requires = [ "tailscaled.service" ];
          after = [ "tailscaled.service" ];
          partOf = [ "tailscaled.service" ];
          path = [ pkgs.tailscale ];
          script = lib.concatMapStringsSep "\n" (
            s:
            let
              port = toString models.${s.id}.port;
            in
            "tailscale serve --bg --tcp=${port} tcp://127.0.0.1:${port}"
          ) seats;
          preStop = lib.concatMapStringsSep "\n" (
            s: "tailscale serve --tcp=${toString models.${s.id}.port} off || true"
          ) seats;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            Restart = "on-failure";
            RestartSec = "10s";
          };
        };
      };

    fleet.gpuSeats.seats = lib.listToAttrs (
      map (
        s:
        lib.nameValuePair s.id {
          inferenceUnit = "${unitOf s}.service";
          healthUrl = "http://127.0.0.1:${toString models.${s.id}.port}/v1/models";
          servingFile = "/run/${unitOf s}/serving";
        }
      ) seats
    );
  };
}
