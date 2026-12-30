# pelargir — apply rendered Kubernetes Secrets from tmpfs.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  household = import ./household.nix {
    inherit lib config;
    inherit (import ../../minas-tirith/household/release.nix) bookorbitEnabled pocketIdEnabled;
    komgaOidcEnabled = (import ../../minas-tirith/household/release.nix).komgaOidcEnabled or false;
  };
  pinCollectorRelease = import ../../minas-tirith/pin-collector-release.nix;
  # Suggest details' outside lookups (PinCollector Step 3). Off, these add nothing: the
  # script renders byte for byte as without them.
  pinCollectorSuggestDetailsKeys = pinCollectorRelease.suggestDetailsKeys or false;
  pinCollectorSuggestDetailsSrcs = lib.optionalString pinCollectorSuggestDetailsKeys "\n  ${config.sops.secrets.pin_collector_serpapi_api_key.path}\n  ${config.sops.secrets.pin_collector_searchapi_api_key.path}\n  ${config.sops.secrets.pin_collector_detail_reader_api_key.path}";
  pinCollectorSuggestDetailsFiles = lib.optionalString pinCollectorSuggestDetailsKeys "\n  --from-file=serpapi-api-key=${config.sops.secrets.pin_collector_serpapi_api_key.path} \\\n  --from-file=searchapi-api-key=${config.sops.secrets.pin_collector_searchapi_api_key.path} \\\n  --from-file=detail-reader-api-key=${config.sops.secrets.pin_collector_detail_reader_api_key.path} \\";
  # Account mail's Resend key and Sign in with Apple's key, each behind its own release gate;
  # off, each adds nothing.
  pinCollectorAccountMail = pinCollectorRelease.accountMail or false;
  pinCollectorAppleSignInKey = pinCollectorRelease.appleSignInKey or false;
  pinCollectorAccountSrcs =
    lib.optionalString pinCollectorAccountMail "\n  ${config.sops.secrets.pin_collector_resend_api_key.path}"
    + lib.optionalString pinCollectorAppleSignInKey "\n  ${config.sops.secrets.pin_collector_apple_sign_in_key.path}";
  pinCollectorAccountFiles =
    lib.optionalString pinCollectorAccountMail "\n  --from-file=resend-api-key=${config.sops.secrets.pin_collector_resend_api_key.path} \\"
    + lib.optionalString pinCollectorAppleSignInKey "\n  --from-file=apple-sign-in-key=${config.sops.secrets.pin_collector_apple_sign_in_key.path} \\";
  # Photo screening's OpenAI key and the People reports alert's ping URL, each behind its own
  # release gate; off, each adds nothing.
  pinCollectorPhotoScreeningKey = pinCollectorRelease.photoScreeningKey or false;
  pinCollectorPeopleReportsAlert = pinCollectorRelease.peopleReportsAlert or false;
  pinCollectorScreeningSrcs =
    lib.optionalString pinCollectorPhotoScreeningKey "\n  ${config.sops.secrets.pin_collector_openai_api_key.path}"
    + lib.optionalString pinCollectorPeopleReportsAlert "\n  ${config.sops.secrets.pin_collector_people_reports_alert_url.path}";
  pinCollectorScreeningFiles =
    lib.optionalString pinCollectorPhotoScreeningKey "\n  --from-file=openai-api-key=${config.sops.secrets.pin_collector_openai_api_key.path} \\"
    + lib.optionalString pinCollectorPeopleReportsAlert "\n  --from-file=people-reports-alert-url=${config.sops.secrets.pin_collector_people_reports_alert_url.path} \\";
  dungeonScriberRelease = import ../../minas-tirith/dungeon-scriber-release.nix;
  # Dungeon Scriber's Sign in with Apple key and the key that seals Apple's refresh tokens,
  # both behind api.appleKeyId; off, they add nothing.
  dungeonScriberApple = (dungeonScriberRelease.api.appleKeyId or null) != null;
  dungeonScriberAppleSrcs = lib.optionalString dungeonScriberApple " \\\n  ${config.sops.secrets.dungeon_scriber_apple_sign_in_private_key.path} \\\n  ${config.sops.secrets.dungeon_scriber_apple_sign_in_sealing_key.path}";
  dungeonScriberAppleFiles = lib.optionalString dungeonScriberApple "\n  --from-file=apple-sign-in-private-key=${config.sops.secrets.dungeon_scriber_apple_sign_in_private_key.path} \\\n  --from-file=apple-sign-in-sealing-key=${config.sops.secrets.dungeon_scriber_apple_sign_in_sealing_key.path} \\";
  # Shared with sops.nix: the same list decides what is decrypted and what is applied.
  bigcapitalKeys = (import ./bigcapital-keys.nix { inherit lib; }).keys;
  bigcapitalSrcs = lib.concatMapStringsSep " " (
    k: config.sops.secrets.${k.secret}.path
  ) bigcapitalKeys;
  bigcapitalFiles = lib.concatMapStrings (
    k: "\n  --from-file=${k.key}=${config.sops.secrets.${k.secret}.path} \\"
  ) bigcapitalKeys;
in
{
  # ---------------------------------------------------------------------------
  #  Apply Secret manifests from /run — never from persistent disk
  # ---------------------------------------------------------------------------
  # Previously the rendered manifest was copied into
  # /var/lib/rancher/k3s/server/manifests/, which left four Secrets — mosquitto
  # password, Zigbee network key, Cloudflare API token — as CLEARTEXT on a disk with
  # no full-disk encryption. Enabling encryption at rest (P1B) protected the
  # datastore and did nothing for that file sitting one directory above it; anyone
  # holding the SD card or NVMe could read all three.
  #
  # So the rendered file stays on tmpfs and is applied from there.
  #
  # This is NOT a bootstrap dependency. The Secrets already live in the datastore, so
  # if this unit is slow or fails the cluster keeps working with the values it has —
  # this only pushes UPDATES. That is why it may retry quietly and why its failure is
  # not allowed to block activation.
  systemd.services.k3s-apply-secrets = {
    description = "Apply rendered Kubernetes Secret manifests from /run";
    after = [ "k3s.service" ];
    wants = [ "k3s.service" ];
    wantedBy = [ "multi-user.target" ];
    # ⛔ WITHOUT THIS, ADDING A SECRET SILENTLY DOES NOTHING.
    #
    # This unit is `Type=oneshot` with `RemainAfterExit=true`, so once it has run it
    # stays `active` forever. A rebuild that changes the rendered manifest therefore
    # re-renders the file to tmpfs and NEVER APPLIES IT — the unit is already "active",
    # so systemd has no reason to touch it.
    #
    # Found on 2026-08-08 adding tracearr's Secret: the template rendered correctly and
    # `kubectl get secret tracearr` said NotFound, with nothing anywhere reporting a
    # problem. The workload would then have failed to start on a missing secretKeyRef,
    # pointing at the Pod rather than at this.
    #
    # The template content carries only PLACEHOLDERS, never secret values, so hashing it
    # into the unit definition puts nothing sensitive in the store.
    #
    # ⚠️ LIMIT, stated rather than papered over: this catches STRUCTURAL changes — a
    # secret added, removed or renamed. It does NOT catch a value-only ROTATION, because
    # re-encrypting a value in sops leaves the template text identical.
    #
    # That gap is now covered elsewhere, so no hand restart is needed: every secret and
    # template this unit reads carries `restartUnits = [ "k3s-apply-secrets.service" ]`
    # (see sops.nix), which keys off the DECRYPTED value rather than
    # the unit definition. `flake.nix`'s `secret-applier-contract` enforces that wiring
    # for anything the script reads, and fails closed if the script ever stops
    # interpolating sops paths at all.
    #
    # This was not always true. A rotated value used to reach the host and stop there,
    # because a `oneshot` with `RemainAfterExit` is skipped on activation unless
    # something names it — the rebuild passed, sops reported the new value, and the
    # cluster kept serving the old one. That stranded a broken GHCR credential for two
    # hours on 2026-08-15.
    restartTriggers = [
      config.sops.templates."authentik-secrets.yaml".content
      config.sops.templates."cluster-apps-secrets.yaml".content
      config.sops.templates."pelargir-home-secrets.yaml".content
    ];
    # The ONLY PATH this script gets. A missing binary here fails at runtime while
    # the unit can still look like it did something, which this repo has been bitten
    # by before.
    path = with pkgs; [
      k3s
      coreutils
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # Bounded: if the API never comes back this must not retry forever and bury the
      # real failure in a restart loop.
      Restart = "on-failure";
      RestartSec = "20s";
      StartLimitBurst = 5;
      TimeoutStartSec = "5m";
    };
    environment.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
    script = ''
      set -euo pipefail
      # Every rendered Secret manifest, listed explicitly rather than globbed: /run also
      # holds rendered files that are NOT manifests (k3s-vpn-auth), and applying those
      # would fail confusingly.
      existing_srcs="${config.sops.templates."pelargir-home-secrets.yaml".path} ${
        config.sops.templates."cluster-apps-secrets.yaml".path
      }"
      authentik_src="${config.sops.templates."authentik-secrets.yaml".path}"
      pin_collector_runtime_srcs="
        ${config.sops.secrets.pin_collector_postgres_password.path}
        ${config.sops.secrets.pin_collector_database_url.path}
        ${config.sops.secrets.pin_collector_owner_api_token.path}
        ${config.sops.secrets.pin_collector_admin_api_token.path}
        ${config.sops.secrets.pin_collector_bootstrap_admin_email.path}
        ${config.sops.secrets.pin_collector_bootstrap_admin_password.path}
        ${config.sops.secrets.pin_collector_hf_token.path}
        ${config.sops.secrets.pin_collector_garage_rpc_secret.path}
        ${config.sops.secrets.pin_collector_garage_admin_token.path}
        ${config.sops.secrets.pin_collector_garage_app_key_id.path}
        ${config.sops.secrets.pin_collector_garage_app_secret.path}
        ${config.sops.secrets.pin_collector_garage_backup_key_id.path}
        ${config.sops.secrets.pin_collector_garage_backup_secret.path}
        ${config.sops.secrets.pin_collector_backup_restic_password.path}
        ${config.sops.secrets.pin_collector_collector_link_key.path}${pinCollectorSuggestDetailsSrcs}${pinCollectorAccountSrcs}${pinCollectorScreeningSrcs}
      "

      for src in $existing_srcs $authentik_src $pin_collector_runtime_srcs; do
        if [ ! -f "$src" ]; then
          echo "required tmpfs secret source missing at $src" >&2
          exit 1
        fi
      done
      ${lib.optionalString pinCollectorRelease.registryPullSecretReady ''
        registry_src="${config.sops.secrets.pin_collector_ghcr_dockerconfigjson.path}"
        if [ ! -f "$registry_src" ]; then
          echo "required tmpfs registry secret source missing at $registry_src" >&2
          exit 1
        fi
      ''}

      # Wait for the API rather than assuming it. after=k3s.service only orders unit
      # START, and k3s reports started long before the apiserver serves requests.
      for i in $(seq 1 60); do
        if k3s kubectl get --raw /readyz >/dev/null 2>&1; then break; fi
        sleep 5
      done
      if ! k3s kubectl get --raw /readyz >/dev/null 2>&1; then
        echo "k3s API not ready after 5m — not applying" >&2
        exit 1
      fi

      # Do not let a first-deploy race with k3s's namespace AddOn make the already-live
      # Secret refresh fail. Existing manifests apply first; the new Secret waits for
      # its namespace, which is delivered by minas-namespaces.yaml in the same rebuild.
      for src in $existing_srcs; do
        k3s kubectl apply -f "$src"
      done
      for i in $(seq 1 60); do
        if k3s kubectl get namespace authentik >/dev/null 2>&1; then break; fi
        sleep 2
      done
      if ! k3s kubectl get namespace authentik >/dev/null 2>&1; then
        echo "authentik namespace not ready after 2m — not applying its Secret" >&2
        exit 1
      fi
      k3s kubectl apply -f "$authentik_src"
      for i in $(seq 1 60); do
        if k3s kubectl get namespace pin-collector >/dev/null 2>&1; then break; fi
        sleep 2
      done
      if ! k3s kubectl get namespace pin-collector >/dev/null 2>&1; then
        echo "pin-collector namespace not ready after 2m — not applying its Secret" >&2
        exit 1
      fi
      # Build the Kubernetes Secret from the individual sops-nix tmpfs files.
      # `--from-file` preserves every byte and puts only file paths in argv. The
      # generated YAML flows through an anonymous pipe straight into the API;
      # it is never interpolated into Nix, logged, or written to persistent disk.
      k3s kubectl create secret generic pin-collector-runtime \
        --namespace pin-collector \
        --type=Opaque \
        --from-file=postgres-password=${config.sops.secrets.pin_collector_postgres_password.path} \
        --from-file=database-url=${config.sops.secrets.pin_collector_database_url.path} \
        --from-file=owner-api-token=${config.sops.secrets.pin_collector_owner_api_token.path} \
        --from-file=admin-api-token=${config.sops.secrets.pin_collector_admin_api_token.path} \
        --from-file=bootstrap-admin-email=${config.sops.secrets.pin_collector_bootstrap_admin_email.path} \
        --from-file=bootstrap-admin-password=${config.sops.secrets.pin_collector_bootstrap_admin_password.path} \
        --from-file=hf-token=${config.sops.secrets.pin_collector_hf_token.path} \
        --from-file=garage-rpc-secret=${config.sops.secrets.pin_collector_garage_rpc_secret.path} \
        --from-file=garage-admin-token=${config.sops.secrets.pin_collector_garage_admin_token.path} \
        --from-file=garage-app-key-id=${config.sops.secrets.pin_collector_garage_app_key_id.path} \
        --from-file=garage-app-secret=${config.sops.secrets.pin_collector_garage_app_secret.path} \
        --from-file=garage-backup-key-id=${config.sops.secrets.pin_collector_garage_backup_key_id.path} \
        --from-file=garage-backup-secret=${config.sops.secrets.pin_collector_garage_backup_secret.path} \
        --from-file=backup-restic-password=${config.sops.secrets.pin_collector_backup_restic_password.path} \
        --from-file=collector-link-key=${config.sops.secrets.pin_collector_collector_link_key.path} \${pinCollectorSuggestDetailsFiles}${pinCollectorAccountFiles}${pinCollectorScreeningFiles}
        --dry-run=client -o yaml \
        | k3s kubectl apply -f -
      ${lib.optionalString pinCollectorRelease.registryPullSecretReady ''
        k3s kubectl create secret generic pin-collector-registry \
          --namespace pin-collector \
          --type=kubernetes.io/dockerconfigjson \
          --from-file=.dockerconfigjson="$registry_src" \
          --dry-run=client -o yaml \
          | k3s kubectl apply -f -
      ''}
      ${lib.optionalString dungeonScriberRelease.runtimeSecretReady ''
        # Dungeon Scriber, the same way: individual tmpfs files, --from-file, piped
        # straight into the API. Nothing here is logged or written to disk.
        for src in \
          ${config.sops.secrets.dungeon_scriber_postgres_password.path} \
          ${config.sops.secrets.dungeon_scriber_database_url.path} \
          ${config.sops.secrets.dungeon_scriber_internal_worker_tokens.path} \
          ${config.sops.secrets.dungeon_scriber_report_watch_ping_url.path}${dungeonScriberAppleSrcs}; do
          if [ ! -f "$src" ]; then
            echo "required tmpfs secret source missing at $src" >&2
            exit 1
          fi
        done
        for i in $(seq 1 60); do
          if k3s kubectl get namespace dungeon-scriber >/dev/null 2>&1; then break; fi
          sleep 2
        done
        if ! k3s kubectl get namespace dungeon-scriber >/dev/null 2>&1; then
          echo "dungeon-scriber namespace not ready after 2m — not applying its Secret" >&2
          exit 1
        fi
        k3s kubectl create secret generic dungeon-scriber-runtime \
          --namespace dungeon-scriber \
          --type=Opaque \
          --from-file=postgres-password=${config.sops.secrets.dungeon_scriber_postgres_password.path} \
          --from-file=database-url=${config.sops.secrets.dungeon_scriber_database_url.path} \
          --from-file=internal-worker-tokens=${config.sops.secrets.dungeon_scriber_internal_worker_tokens.path} \
          --from-file=report-watch-ping-url=${config.sops.secrets.dungeon_scriber_report_watch_ping_url.path} \${dungeonScriberAppleFiles}
          --dry-run=client -o yaml \
          | k3s kubectl apply -f -
      ''}
      ${lib.optionalString dungeonScriberRelease.registryPullSecretReady ''
        ds_registry_src="${config.sops.secrets.dungeon_scriber_ghcr_dockerconfigjson.path}"
        if [ ! -f "$ds_registry_src" ]; then
          echo "required tmpfs registry secret source missing at $ds_registry_src" >&2
          exit 1
        fi
        k3s kubectl create secret generic dungeon-scriber-registry \
          --namespace dungeon-scriber \
          --type=kubernetes.io/dockerconfigjson \
          --from-file=.dockerconfigjson="$ds_registry_src" \
          --dry-run=client -o yaml \
          | k3s kubectl apply -f -
      ''}
      # Bigcapital, the same way: individual tmpfs files, --from-file, piped straight
      # into the API. Unconditional: the workload is always delivered.
      for src in ${bigcapitalSrcs}; do
        if [ ! -f "$src" ]; then
          echo "required tmpfs secret source missing at $src" >&2
          exit 1
        fi
      done
      for i in $(seq 1 60); do
        if k3s kubectl get namespace bigcapital >/dev/null 2>&1; then break; fi
        sleep 2
      done
      if ! k3s kubectl get namespace bigcapital >/dev/null 2>&1; then
        echo "bigcapital namespace not ready after 2m — not applying its Secret" >&2
        exit 1
      fi
      k3s kubectl create secret generic bigcapital-runtime \
        --namespace bigcapital \
        --type=Opaque \${bigcapitalFiles}
        --dry-run=client -o yaml \
        | k3s kubectl apply -f -
      ${household.script}echo "applied Secret manifests from tmpfs (nothing written to persistent disk)"
    '';
  };
}
