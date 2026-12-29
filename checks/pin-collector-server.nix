{
  lib,
  pkgs,
  ...
}:

# PinCollector's Rust server beside the Python API. Two settings say who answers the collectors and who does the jobs; each
# must move all of it and nothing else, for half a switch is worse than none. And what the server reads has to be what the
# API reads: a setting or a key that only one of them has is a difference nobody would look for.
let
  api = import ../hosts/nixos/minas-tirith/pin-collector-release.nix;
  pin = import ../hosts/nixos/minas-tirith/pin-collector-server-release.nix;
  # The Services that the public routes lead to, as minas renders them.
  backends =
    pinCollectorServerRelease:
    lib.unique (
      lib.mapAttrsToList (_: route: route.serviceName) (
        lib.filterAttrs (_: route: route.namespace or "" == "pin-collector")
          (import ../hosts/nixos/minas-tirith/traefik-routes/catalog.nix {
            pinCollectorRelease = api // {
              enabled = true;
            };
            dungeonScriberRelease = import ../hosts/nixos/minas-tirith/dungeon-scriber-release.nix;
            inherit pinCollectorServerRelease;
          }).routes
      )
    );
  render =
    enabled: apiMaintenance: jobs:
    import ../hosts/nixos/pelargir/manifest-renderers.nix {
      inherit lib pkgs;
      pinCollectorReleaseSource = api // {
        inherit apiMaintenance;
      };
      pinCollectorServerReleaseSource = {
        inherit enabled jobs;
        visitors = "python";
        gitRevision = lib.concatStrings (lib.replicate 40 "a");
        image = "ghcr.io/edgarsaldivar/pin-collector-server@sha256:${lib.concatStrings (lib.replicate 64 "b")}";
      };
    };
  on = render true false "python";
  off = render false false "python";
  maintenance = render true true "rust";
  rustJobs = render true false "rust";
  refused = change: !(builtins.tryEval (render' change).pinCollectorServerManifest.drvPath).success;
  render' =
    change:
    import ../hosts/nixos/pelargir/manifest-renderers.nix {
      inherit lib pkgs;
      pinCollectorServerReleaseSource = pin // change;
    };
  pinned = import ../hosts/nixos/pelargir/manifest-renderers.nix { inherit lib pkgs; };
in
assert lib.assertMsg (
  backends (pin // { visitors = "python"; }) == [ "api" ]
  && backends (pin // { visitors = "rust"; }) == [ "server" ]
) "pin-collector-server: `visitors` does not move the public route";
assert lib.assertMsg (
  refused { visitors = "Rust"; }
  && refused { jobs = true; }
  && refused {
    enabled = false;
    visitors = "rust";
    jobs = "python";
  }
  && refused {
    enabled = false;
    visitors = "python";
    jobs = "rust";
  }
  && !refused { }
) "pin-collector-server: a setting it can't follow is taken";
pkgs.runCommand "pin-collector-server"
  {
    nativeBuildInputs = [ pkgs.yq-go ];
    server = on.pinCollectorServerManifest;
    offServer = off.pinCollectorServerManifest;
    maintenanceServer = maintenance.pinCollectorServerManifest;
    pinnedServer = pinned.pinCollectorServerManifest;
    api = on.pinCollectorManifest;
    traefik = on.minasTraefik;
    jobsServer = rustJobs.pinCollectorServerManifest;
    jobsApi = rustJobs.pinCollectorManifest;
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

    # One document of a kind and name, as JSON.
    one() { yq -N -o=json -I=0 "select(.kind == \"$1\" and .metadata.name == \"$2\") | $3" "$4"; }

    kinds=$(yq -N '.kind + " " + .metadata.namespace' "$server" | sort | uniq -c | tr -s ' ' | paste -sd, -)
    [ "$kinds" = " 2 Deployment pin-collector, 4 NetworkPolicy pin-collector, 1 Service pin-collector" ] || fail "other objects than expected:$kinds"
    [ "$(d .spec.replicas server "$server")" = 1 ] || fail "on, but no replica"
    [ "$(d .spec.replicas server "$offServer")" = 0 ] || fail "off, but a replica"
    [ "$(d .spec.replicas server "$maintenanceServer")" = 0 ] || fail "a replica during the API's maintenance"
    ! grep -E '@[A-Za-z]+@' "$pinnedServer" || fail "a placeholder is left"

    # Nobody but the API's Pods and Traefik gets in, Traefik only where the collectors ask. The one route that may name it
    # is minas' own (`visitors`, above): no ingress does.
    [ "$(yq -N -o=json -I=0 'select(.kind == "NetworkPolicy" and .metadata.name == "server-ingress") | .spec' "$server")" \
      = '{"podSelector":{"matchLabels":{"app":"pin-collector-server"}},"policyTypes":["Ingress"],"ingress":[{"from":[{"podSelector":{"matchLabels":{"app":"pin-collector-api"}}}],"ports":[{"protocol":"TCP","port":8000},{"protocol":"TCP","port":9100}]},{"from":[{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"traefik"}},"podSelector":{"matchLabels":{"app":"traefik"}}}],"ports":[{"protocol":"TCP","port":8000}]}]}' ] \
      || fail "others than the API's Pods and Traefik get in"
    policy() { yq -N -o=json -I=0 "select(.kind == \"NetworkPolicy\" and .metadata.name == \"$1-ingress-from-server\") | .spec" "$server"; }
    for to in postgres:5432 garage:3900 model-service:8000; do
      [ "$(policy "''${to%:*}")" = '{"podSelector":{"matchLabels":{"app":"pin-collector-'"''${to%:*}"'"}},"policyTypes":["Ingress"],"ingress":[{"from":[{"podSelector":{"matchExpressions":[{"key":"app","operator":"In","values":["pin-collector-server","pin-collector-work"]}]}}],"ports":[{"protocol":"TCP","port":'"''${to#*:}"'}]}]}' ] \
        || fail "more than the server gets in to ''${to%:*}"
    done
    for f in $ingresses $(find "$manifests" -name '*.yaml'); do
      ! yq -N -o=json -I=0 'select(.kind == "Ingress" or .kind == "IngressRoute" or .kind == "HTTPRoute") | select(.metadata.namespace == "pin-collector") | .spec' "$f" \
        | grep -E '"name":"server"' || fail "a route leads to it in $f"
    done

    # The same settings and keys as the API's.
    for part in '.spec.template.spec.containers[0].envFrom' '.spec.template.spec.volumes[] | select(.name == "runtime-secret")' '.spec.template.spec.securityContext' '.spec.template.spec.nodeSelector'; do
      a=$(d "$part" api "$api")
      for one in server work; do
        [ -n "$a" ] && [ "$a" = "$(d "$part" $one "$server")" ] || fail "$one: not the API's: $part"
      done
    done
    gates() { d '.spec.template.metadata.annotations | del(.["pin-collector.saldivar.io/expected-image-revision"])' "$@"; }
    for one in server work; do
      [ "$(gates api "$api")" = "$(gates $one "$server")" ] || fail "a switch that restarts the API would not restart $one"
    done
    [ "$(d '.spec.template.spec.containers[0].env[].name' server "$server" | paste -sd' ' -)" = '"PIN_COLLECTOR_RS_METRICS_BIND" "PIN_COLLECTOR_RS_DB_CONNECTIONS" "FORWARDED_ALLOW_IPS"' ] \
      || fail "other settings of its own than its three"

    # Who does the jobs. Python's: no `work`, and the API and the CronJobs as they are without the Rust server.
    loops() { d '.spec.template.spec.containers[0].env // [] | map(.name + "=" + .value)' "$@"; }
    cron() { one CronJob "$1" "$2" "$3"; }
    c='.spec.jobTemplate.spec.template.spec.containers[0]'
    [ "$(d .spec.replicas work "$server")" = 0 ] || fail "Python does the jobs, and so does work"
    [ "$(loops api "$api")" = '[]' ] || fail "Python does the jobs, but a loop of its own is off"
    [ "$(cron send-notifications .spec.suspend "$api")" = false ] || fail "nobody sends pushes"
    [ "$(cron training-pull "$c.args" "$api")$(cron release-import "$c.args" "$api")$(cron news-import "$c.args" "$api")" \
      = '["python","-m","app.maintenance.training_pull"]["python","-m","app.maintenance.release_import","--write"]["python","-m","app.maintenance.news_import","--write"]' ] \
      || fail "Python does the jobs, but a CronJob runs something else"
    # Rust's: `work`, every loop of the API off, the push sender's CronJob suspended, the other three on Rust's image.
    [ "$(d .spec.replicas work "$jobsServer")" = 1 ] || fail "Rust does the jobs, but there is no work"
    [ "$(d .spec.replicas work "$maintenanceServer")" = 0 ] || fail "work runs during the API's maintenance"
    [ "$(d '.spec.template.spec.containers[0].args' work "$jobsServer")" = '["work"]' ] || fail "work does something else"
    off=$(for l in FEEDBACK_PRUNE APP_DIAGNOSTICS_PRUNE DETAIL_LOOKUP_PRUNE SIGHTINGS_PRUNE PEOPLE_REPORTS_SWEEP FIRST_PHOTO_AUTO_TICK ART_COPY_WARM PICTURE_THUMBS; do
      printf '"PIN_COLLECTOR_%s_INTERVAL_SECONDS=0",' "$l"
    done)
    [ "$(loops api "$jobsApi")" = "[''${off%,}]" ] || fail "Rust does the jobs, but these loops of the API are what is off: $(loops api "$jobsApi")"
    ! yq -N 'select(.kind == "ConfigMap") | .data | keys | .[]' "$jobsApi" | grep '_INTERVAL_SECONDS$' | grep -v ORPHANED_BLOB_REAPER \
      || fail "an interval in a ConfigMap: work reads the API's, and would have it too"
    [ "$(d '.spec.template.spec.containers[0].env[].name' work "$jobsServer")" = '"PIN_COLLECTOR_RS_DB_CONNECTIONS"' ] || fail "work has other settings of its own"
    [ "$(cron send-notifications .spec.suspend "$jobsApi")" = true ] || fail "two send pushes"
    for job in 'training-pull ["pull-training"]' 'release-import ["job","import-sheets"]' 'news-import ["job","import-news"]'; do
      name=''${job%% *}
      [ "$(cron $name "$c.args" "$jobsApi")" = "''${job#* }" ] || fail "$name runs $(cron $name "$c.args" "$jobsApi")"
      [ "$(cron $name "$c.image" "$jobsApi")" = "$(d '.spec.template.spec.containers[0].image' server "$jobsServer")" ] || fail "$name: not Rust's image"
      [ "$(cron $name .spec.suspend "$jobsApi")" = "$(cron $name .spec.suspend "$api")" ] || fail "$name: another schedule than Python's"
      # Nothing else of it moved: when it runs, what it reads, what it may write.
      same="del($c.image, $c.args, .metadata.annotations, .spec.jobTemplate.spec.template.metadata.annotations)"
      [ "$(cron $name "$same" "$jobsApi")" = "$(cron $name "$same" "$api")" ] || fail "$name: more than its program changed"
    done
    # Moving the jobs touches those four CronJobs and the API's loops, nothing else: no migration runs for it.
    rest() {
      yq -N -o=json -I=0 'select(.kind != "CronJob" or (.metadata.name | test("^(training-pull|release-import|news-import|send-notifications)$") | not))
        | select(.kind != "Deployment" or .metadata.name != "api")' "$1"
    }
    [ "$(rest "$jobsApi")" = "$(rest "$api")" ] || fail "moving the jobs changes something else of the API's manifest"
    [ "$(d 'del(.spec.template.spec.containers[0].env)' api "$jobsApi")" = "$(d . api "$api")" ] || fail "moving the jobs changes more of the API than its loops"

    # What the route needs of the Service, and the Pods of what is outside them.
    [ "$(one Service server '.spec.selector' "$server")$(one Service server '.spec.ports[0]' "$server")" \
      = '{"app":"pin-collector-server"}{"name":"http","port":8000,"targetPort":"http"}' ] || fail "the route's Service leads nowhere"
    [ "$(d '.spec.template.spec.containers[0].env[] | select(.name == "FORWARDED_ALLOW_IPS") | .value' server "$server")" = '"10.42.1.0/24"' ] \
      || fail "believes others than minas' Pods about addresses"
    [ "$(d '.spec.strategy' server "$server")" = '{"type":"RollingUpdate","rollingUpdate":{"maxUnavailable":0,"maxSurge":1}}' ] \
      || fail "a release interrupts the collectors"
    [ "$(d '.spec.template.spec.terminationGracePeriodSeconds' server "$server")" -ge 35 ] || fail "requests under way are cut off"
    for one in server work; do
      [ "$(d '.spec.template.spec.containers[0].volumeMounts[0]' $one "$server")" = "$(d '.spec.template.spec.containers[0].volumeMounts[0]' api "$api")" ] \
        || fail "$one doesn't mount its secrets as the API does"
      [ "$(d '.spec.template.spec.containers[0].securityContext | del(.readOnlyRootFilesystem)' $one "$server")" \
        = "$(d '.spec.template.spec.containers[0].securityContext' api "$api")" ] || fail "$one: the namespace refuses its Pod"
      case "$(d '.spec.template.spec.containers[0].resources.limits.memory' $one "$server")" in
        '"4Gi"' | '"6Gi"') ;;
        *) fail "$one: a few large photos at once would end it" ;;
      esac
    done
    for probe in startupProbe readinessProbe livenessProbe; do
      [ "$(d ".spec.template.spec.containers[0].$probe" server "$server")" = "$(d ".spec.template.spec.containers[0].$probe" api "$api")" ] \
        || fail "$probe: not the API's"
    done
    [ "$(yq -N -o=json -I=0 'select(.kind == "Deployment") | .metadata.namespace + "/" + .spec.template.metadata.labels.app' "$traefik")" = '"traefik/traefik"' ] \
      || fail "server-ingress names other Pods than Traefik's"
    touch $out
  ''
