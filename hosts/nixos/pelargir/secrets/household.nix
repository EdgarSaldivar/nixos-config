# Shared production runtime secrets for sops.nix and k3s-apply-secrets.nix.
# Import with the same gates in both callers; merge `secrets` into sops.secrets
# and append `script` after the applier's API readiness check. The script expects
# its existing set -euo pipefail, KUBECONFIG and k3s/coreutils PATH.
#
# Both gates default off: secrets = { }; script = "". No household.yaml or
# config.sops.secrets paths are evaluated in that case. Before enabling a gate,
# provision its prefixed top-level keys in secrets/household.yaml and deliver its
# namespace. This helper neither creates namespaces nor enables workloads.
{
  lib,
  config ? { },
  bookorbitEnabled ? false,
  pocketIdEnabled ? false,
}:
assert builtins.isBool bookorbitEnabled;
assert builtins.isBool pocketIdEnabled;
let
  # Kubernetes keys use hyphens; SOPS keys and declaration names use underscores.
  # Prefixes isolate the two applications within the shared SOPS document.
  applications =
    lib.optional bookorbitEnabled {
      namespace = "bookorbit";
      name = "bookorbit-runtime";
      prefix = "bookorbit";
      keys = [
        "postgres-password"
        "jwt-secret"
        "setup-bootstrap-token"
      ];
    }
    ++ lib.optional pocketIdEnabled {
      namespace = "pocket-id";
      name = "pocket-id-runtime";
      prefix = "pocket_id";
      keys = [ "encryption-key" ];
    };
  secretName = app: key: "${app.prefix}_${lib.replaceStrings [ "-" ] [ "_" ] key}";
  secretPath = app: key: config.sops.secrets.${secretName app key}.path;
in
{
  # Construct declarations only for enabled applications. No readFile/pathExists
  # probe is needed; sops-nix validates the document when these are integrated.
  secrets = lib.listToAttrs (
    lib.concatMap (
      app:
      map (
        key:
        lib.nameValuePair (secretName app key) {
          sopsFile = ../../../../secrets/household.yaml;
          key = secretName app key;
          restartUnits = [ "k3s-apply-secrets.service" ];
        }
      ) app.keys
    ) applications
  );

  # Only paths enter the generated script. --from-file preserves secret bytes;
  # the generated YAML goes directly to the API without a persistent staging file.
  script = lib.concatMapStrings (
    app:
    let
      sources = lib.concatMapStringsSep " " (key: lib.escapeShellArg (secretPath app key)) app.keys;
      files = lib.concatMapStrings (
        key: "\n  --from-file=${lib.escapeShellArg "${key}=${secretPath app key}"} \\"
      ) app.keys;
    in
    ''
      for src in ${sources}; do
        if [ ! -f "$src" ]; then
          echo "required tmpfs secret source missing at $src" >&2
          exit 1
        fi
      done
      for i in $(seq 1 60); do
        if k3s kubectl get namespace ${app.namespace} >/dev/null 2>&1; then break; fi
        sleep 2
      done
      if ! k3s kubectl get namespace ${app.namespace} >/dev/null 2>&1; then
        echo "${app.namespace} namespace not ready after 2m — not applying its Secret" >&2
        exit 1
      fi
      k3s kubectl create secret generic ${app.name} \
        --namespace ${app.namespace} \
        --type=Opaque \${files}
        --dry-run=client -o yaml \
        | k3s kubectl apply -f -
    ''
  ) applications;
}
