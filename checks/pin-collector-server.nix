{
  lib,
  pkgs,
  ...
}:

# PinCollector's Rust server beside the Python API. While Python answers the collectors, nothing may lead visitors to it,
# and what it reads has to be what the API reads: a setting or a key that only one of them has is a difference nobody
# would look for. A change that sends it traffic edits this check in the same commit.
let
  api = import ../hosts/nixos/minas-tirith/pin-collector-release.nix;
  # The public routes, as minas renders them.
  catalog = import ../hosts/nixos/minas-tirith/traefik-routes/catalog.nix {
    pinCollectorRelease = api // {
      enabled = true;
    };
    dungeonScriberRelease = import ../hosts/nixos/minas-tirith/dungeon-scriber-release.nix;
  };
  toServer = lib.attrNames (
    lib.filterAttrs (
      _: route: route.namespace or "" == "pin-collector" && route.serviceName or "" != "api"
    ) catalog.routes
  );
  render =
    enabled: apiMaintenance:
    import ../hosts/nixos/pelargir/manifest-renderers.nix {
      inherit lib pkgs;
      pinCollectorReleaseSource = api // {
        inherit apiMaintenance;
      };
      pinCollectorServerReleaseSource = {
        inherit enabled;
        gitRevision = lib.concatStrings (lib.replicate 40 "a");
        image = "ghcr.io/edgarsaldivar/pin-collector-server@sha256:${lib.concatStrings (lib.replicate 64 "b")}";
      };
    };
  on = render true false;
  off = render false false;
  maintenance = render true true;
  pinned = import ../hosts/nixos/pelargir/manifest-renderers.nix { inherit lib pkgs; };
in
assert lib.assertMsg (
  toServer == [ ]
) "pin-collector-server: a public route leads past the API: ${toString toServer}";
pkgs.runCommand "pin-collector-server"
  {
    nativeBuildInputs = [ pkgs.yq-go ];
    server = on.pinCollectorServerManifest;
    offServer = off.pinCollectorServerManifest;
    maintenanceServer = maintenance.pinCollectorServerManifest;
    pinnedServer = pinned.pinCollectorServerManifest;
    api = on.pinCollectorManifest;
    ingresses = [
      on.minasTraefik
      on.pinCollectorManifest
      on.pinCollectorGarageManifest
      on.pinCollectorServerManifest
    ];
    manifests = ../hosts/nixos/minas-tirith/manifests;
  }
  ''
    set -euo pipefail
    fail() { echo "pin-collector-server: $*" >&2; exit 1; }
    d() { yq -N -o=json -I=0 "select(.kind == \"Deployment\" and .metadata.name == \"$2\") | $1" "$3"; }

    kinds=$(yq -N '.kind + " " + .metadata.namespace' "$server" | sort | uniq -c | tr -s ' ' | paste -sd, -)
    [ "$kinds" = " 1 Deployment pin-collector, 3 NetworkPolicy pin-collector, 1 Service pin-collector" ] || fail "other objects than expected:$kinds"
    [ "$(d .spec.replicas server "$server")" = 1 ] || fail "on, but no replica"
    [ "$(d .spec.replicas server "$offServer")" = 0 ] || fail "off, but a replica"
    [ "$(d .spec.replicas server "$maintenanceServer")" = 0 ] || fail "a replica during the API's maintenance"
    ! grep -E '@[A-Za-z]+@' "$pinnedServer" || fail "a placeholder is left"

    # Nobody but the API's Pods gets in, and no route names it.
    [ "$(yq -N -o=json -I=0 'select(.kind == "NetworkPolicy" and .metadata.name == "server-ingress") | .spec' "$server")" \
      = '{"podSelector":{"matchLabels":{"app":"pin-collector-server"}},"policyTypes":["Ingress"],"ingress":[{"from":[{"podSelector":{"matchLabels":{"app":"pin-collector-api"}}}],"ports":[{"protocol":"TCP","port":8000},{"protocol":"TCP","port":9100}]}]}' ] \
      || fail "others than the API's Pods get in"
    policy() { yq -N -o=json -I=0 "select(.kind == \"NetworkPolicy\" and .metadata.name == \"$1-ingress-from-server\") | .spec" "$server"; }
    for to in postgres:5432 garage:3900; do
      [ "$(policy "''${to%:*}")" = '{"podSelector":{"matchLabels":{"app":"pin-collector-'"''${to%:*}"'"}},"policyTypes":["Ingress"],"ingress":[{"from":[{"podSelector":{"matchLabels":{"app":"pin-collector-server"}}}],"ports":[{"protocol":"TCP","port":'"''${to#*:}"'}]}]}' ] \
        || fail "more than the server gets in to ''${to%:*}"
    done
    for f in $ingresses $(find "$manifests" -name '*.yaml'); do
      ! yq -N -o=json -I=0 'select(.kind == "Ingress" or .kind == "IngressRoute" or .kind == "HTTPRoute") | select(.metadata.namespace == "pin-collector") | .spec' "$f" \
        | grep -E '"name":"server"' || fail "a route leads to it in $f"
    done

    # The same settings and keys as the API's.
    for part in '.spec.template.spec.containers[0].envFrom' '.spec.template.spec.volumes[] | select(.name == "runtime-secret")' '.spec.template.spec.securityContext' '.spec.template.spec.nodeSelector'; do
      a=$(d "$part" api "$api"); [ -n "$a" ] && [ "$a" = "$(d "$part" server "$server")" ] || fail "not the API's: $part"
    done
    gates() { d '.spec.template.metadata.annotations | del(.["pin-collector.saldivar.io/expected-image-revision"])' "$@"; }
    [ "$(gates api "$api")" = "$(gates server "$server")" ] || fail "a switch that restarts the API would not restart it"
    [ "$(d '.spec.template.spec.containers[0].env[].name' server "$server" | paste -sd' ' -)" = '"PIN_COLLECTOR_RS_METRICS_BIND" "PIN_COLLECTOR_RS_DB_CONNECTIONS"' ] \
      || fail "other settings of its own than its two"
    touch $out
  ''
