{
  lib,
  pkgs,
  ...
}:

# Gift lists (PinCollector #434), behind one release gate. giftLists sets
# PIN_COLLECTOR_GIFT_LISTS_ENABLED and names itself in an annotation of the API's Pod template,
# so flipping it restarts the API. It adds no secret: the gift page's cookie is signed with the
# collector pages' link key, so the contract refuses giftLists without collectorPages, which
# mounts that key. Off (or absent) the gate changes nothing at all; on, exactly that. The
# nightly release import and the migration get none of it, and it doesn't rename the migration
# Job. The pinned release must leave it off until the owner turns it on.
let
  pinned = builtins.removeAttrs (import ../hosts/nixos/minas-tirith/pin-collector-release.nix) [
    "giftLists"
    "collectorPages"
    "stardustConversion"
  ];
  render =
    release:
    (import ../hosts/nixos/pelargir/manifest-renderers.nix {
      inherit lib pkgs;
      pinCollectorReleaseSource = release;
    }).pinCollectorManifest;
  pages = pinned // {
    collectorPages = true;
  };
  absent = render pages;
  off = render (pages // { giftLists = false; });
  on = render (pages // { giftLists = true; });

  contract = import ../hosts/nixos/minas-tirith/pin-collector-release-contract.nix { inherit lib; };
  takes = release: (builtins.tryEval (builtins.seq (contract.assertValid release) true)).success;
  problems =
    lib.optional (
      !takes (pages // { giftLists = true; })
    ) "the release contract refuses giftLists with collectorPages on"
    ++ lib.optional (
      !takes (pinned // { giftLists = false; })
    ) "the release contract refuses giftLists off without collectorPages"
    # The switch needs the link key collectorPages mounts.
    ++ lib.optional (takes (
      pinned // { giftLists = true; }
    )) "the release contract takes giftLists without collectorPages"
    ++ lib.optional (takes (
      pinned
      // {
        giftLists = true;
        collectorPages = false;
      }
    )) "the release contract takes giftLists with collectorPages off"
    ++ lib.optional (takes (
      pages // { giftLists = "true"; }
    )) "the release contract takes a non-boolean giftLists"
    ++ lib.optional (takes (
      pages // { giftLists = 1; }
    )) "the release contract takes a numeric giftLists";
in
if problems != [ ] then
  throw "PinCollector gift lists gate: ${lib.concatStringsSep "; " problems}"
else
  pkgs.runCommand "pin-collector-gift-lists-gate"
    {
      nativeBuildInputs = [ pkgs.yq-go ];
      inherit absent off on;
    }
    ''
      set -euo pipefail
      fail() { echo "pin-collector-gift-lists-gate: $*" >&2; exit 1; }
      q() { yq -N "$1" "$2"; }
      j() { yq -N -o=json -I=0 "$1" "$2"; }

      for f in "$absent" "$off" "$on"; do
        yq -N 'true' "$f" > /dev/null || fail "$f does not parse as YAML"
      done

      # Off or absent: byte for byte the same manifest, so merging the gate off restarts nothing.
      cmp -s "$absent" "$off" || fail "giftLists = false changes the manifest"

      config='select(.kind == "ConfigMap" and .metadata.name == "pin-collector-api-config") | .data'
      apiPod='select(.kind == "Deployment" and .metadata.name == "api") | .spec.template.spec'
      annotations='select(.kind == "Deployment" and .metadata.name == "api") | .spec.template.metadata.annotations'
      items="$apiPod | .volumes[] | select(.name == \"runtime-secret\") | .secret.items"
      mount="$apiPod | .containers[] | select(.name == \"api\") | .volumeMounts[] | select(.name == \"runtime-secret\") | .mountPath"
      job='select(.kind == "Job" and .spec.template.metadata.labels.app == "pin-collector-migrate") | .metadata.name'
      var=PIN_COLLECTOR_GIFT_LISTS_ENABLED
      note=pin-collector.saldivar.io/gift-lists

      [ "$(q "$config | has(\"$var\")" "$off")" = false ] || fail "$var set with giftLists off"
      [ "$(q "$annotations | has(\"$note\")" "$off")" = false ] || fail "the gift-lists annotation is rendered with giftLists off"

      # On: the switch is the string "true", and the API restarts through an annotation of its own.
      [ "$(q "$config | .$var" "$on")" = true ] || fail "$var is not true with giftLists on"
      [ "$(q "$config | .$var | tag" "$on")" = '!!str' ] || fail "$var is not a string"
      [ "$(q "$annotations | .[\"$note\"]" "$on")" = on ] || fail "the gift-lists annotation is not on"
      for other in feature-gates photo-checks; do
        [ "$(q "$annotations | .[\"pin-collector.saldivar.io/$other\"]" "$on")" = "$(q "$annotations | .[\"pin-collector.saldivar.io/$other\"]" "$absent")" ] \
          || fail "giftLists changes the $other annotation"
      done

      # It adds no secret and no other setting: the same mounted items, and the link key that signs
      # the gift page's cookie is the one collectorPages mounts.
      [ "$(j "$items" "$on")" = "$(j "$items" "$absent")" ] || fail "giftLists changes the API's secret items"
      path=$(q "$items | .[] | select(.key == \"collector-link-key\") | .path" "$on")
      [ "$path" = collector-link-key ] || fail "the link key is not mounted with giftLists on"
      [ "$(q "$config | .PIN_COLLECTOR_COLLECTOR_LINK_KEY_FILE" "$on")" = "$(q "$mount" "$on")/$path" ] \
        || fail "PIN_COLLECTOR_COLLECTOR_LINK_KEY_FILE is not the mounted key with giftLists on"
      [ "$(j "$config | del(.$var)" "$on")" = "$(j "$config" "$absent")" ] || fail "giftLists changes another setting"

      # The API's alone: neither the nightly release import nor the migration gets it.
      for name in pin-collector-release-import-config pin-collector-migration-config; do
        other="select(.kind == \"ConfigMap\" and .metadata.name == \"$name\") | .data"
        [ "$(q "$other | has(\"$var\")" "$on")" = false ] || fail "$var reaches $name"
      done

      # The migration Job keeps its name, so turning the gate on reruns no migration.
      [ "$(q "$job" "$on")" = "$(q "$job" "$absent")" ] || fail "giftLists renames the migration Job"

      touch "$out"
    ''
