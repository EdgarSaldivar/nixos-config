{
  lib,
  pkgs,
  ...
}:

# Parks trading (PinCollector #467 to #480): six per-resort settings behind one release attribute.
# parksTrading lists each feature's resorts; each listed feature sets its
# PIN_COLLECTOR_<FEATURE>_RESORTS in the API ConfigMap, and the API Pod's own parks-trading
# annotation names them, so a change restarts the API. peopleFlagsMinCollectors sets the people
# flags' collectors gate. Absent, empty, or all lists empty, the manifest is byte for byte the one
# without it. It adds no secret, reaches no other ConfigMap and doesn't rename the migration Job.
let
  pinned = builtins.removeAttrs (import ../hosts/nixos/minas-tirith/pin-collector-release.nix) [
    "parksTrading"
    "peopleFlagsMinCollectors"
    "stardustConversion"
  ];
  render =
    release:
    (import ../hosts/nixos/pelargir/manifest-renderers.nix {
      inherit lib pkgs;
      pinCollectorReleaseSource = release;
    }).pinCollectorManifest;
  both = [
    "wdw"
    "dlr"
  ];
  allOn = {
    shops = both;
    hotels = both;
    boardPictures = both;
    spots = both;
    peopleFlags = both;
    usualTimes = both;
  };
  absent = render pinned;
  empty = render (pinned // { parksTrading = { }; });
  emptyLists = render (pinned // { parksTrading = lib.mapAttrs (_: _: [ ]) allOn; });
  on = render (pinned // { parksTrading = allOn; });
  onMin = render (
    pinned
    // {
      parksTrading = allOn;
      peopleFlagsMinCollectors = 0;
    }
  );
  # The release's shape: all six on and the collectors gate at 1.
  onMinOne = render (
    pinned
    // {
      parksTrading = allOn;
      peopleFlagsMinCollectors = 1;
    }
  );
  shopsOnly = render (
    pinned
    // {
      parksTrading = {
        shops = [ "wdw" ];
      };
    }
  );

  contract = import ../hosts/nixos/minas-tirith/pin-collector-release-contract.nix { inherit lib; };
  takes = release: (builtins.tryEval (builtins.seq (contract.assertValid release) true)).success;
  withTrading = trading: pinned // { parksTrading = trading; };
  problems =
    lib.optional (!takes (withTrading allOn)) "the release contract refuses all six on for wdw and dlr"
    ++ lib.optional (
      !takes (withTrading allOn // { peopleFlagsMinCollectors = 20; })
    ) "the release contract refuses peopleFlagsMinCollectors = 20"
    ++ lib.optional (takes (withTrading {
      shops = [ "tdr" ];
    })) "the release contract takes Tokyo"
    ++ lib.optional (takes (withTrading {
      shops = [ "xyz" ];
    })) "the release contract takes an unknown resort"
    ++ lib.optional (takes (withTrading {
      shops = "wdw,dlr";
    })) "the release contract takes a string list"
    ++ lib.optional (takes (withTrading {
      shops = [
        "wdw"
        "wdw"
      ];
    })) "the release contract takes a repeated resort"
    ++ lib.optional (takes (withTrading {
      trading = both;
    })) "the release contract takes an unknown feature"
    ++ lib.optional (takes (withTrading {
      hotels = both;
    })) "the release contract takes hotels without shops"
    ++ lib.optional (takes (withTrading {
      shops = [ "wdw" ];
      spots = both;
    })) "the release contract takes spots where shops is off"
    ++ lib.optional (takes (
      pinned // { parksTrading = both; }
    )) "the release contract takes a list for parksTrading"
    ++ lib.optional (takes (
      withTrading { shops = both; } // { peopleFlagsMinCollectors = 5; }
    )) "the release contract takes peopleFlagsMinCollectors without peopleFlags"
    ++ lib.optional (takes (
      withTrading allOn // { peopleFlagsMinCollectors = -1; }
    )) "the release contract takes a negative peopleFlagsMinCollectors"
    ++ lib.optional (takes (
      withTrading allOn // { peopleFlagsMinCollectors = "20"; }
    )) "the release contract takes a string peopleFlagsMinCollectors";
in
if problems != [ ] then
  throw "PinCollector parks trading gate: ${lib.concatStringsSep "; " problems}"
else
  pkgs.runCommand "pin-collector-parks-trading-gate"
    {
      nativeBuildInputs = [ pkgs.yq-go ];
      inherit
        absent
        empty
        emptyLists
        on
        onMin
        onMinOne
        shopsOnly
        ;
    }
    ''
      set -euo pipefail
      fail() { echo "pin-collector-parks-trading-gate: $*" >&2; exit 1; }
      q() { yq -N "$1" "$2"; }
      j() { yq -N -o=json -I=0 "$1" "$2"; }

      for f in "$absent" "$empty" "$emptyLists" "$on" "$onMin" "$onMinOne" "$shopsOnly"; do
        yq -N 'true' "$f" > /dev/null || fail "$f does not parse as YAML"
      done

      # Off: byte for byte the same manifest, so merging it off restarts nothing.
      cmp -s "$absent" "$empty" || fail "parksTrading = { } changes the manifest"
      cmp -s "$absent" "$emptyLists" || fail "parksTrading with every list empty changes the manifest"

      config='select(.kind == "ConfigMap" and .metadata.name == "pin-collector-api-config") | .data'
      apiPod='select(.kind == "Deployment" and .metadata.name == "api") | .spec.template.spec'
      annotations='select(.kind == "Deployment" and .metadata.name == "api") | .spec.template.metadata.annotations'
      items="$apiPod | .volumes[] | select(.name == \"runtime-secret\") | .secret.items"
      job='select(.kind == "Job" and .spec.template.metadata.labels.app == "pin-collector-migrate") | .metadata.name'
      note=pin-collector.saldivar.io/parks-trading
      vars=""
      for feature in TRADING_IN_SHOPS TRADING_HOTELS BOARD_PICTURES SPOTS PEOPLE_FLAGS USUAL_TIMES; do
        vars="$vars PIN_COLLECTOR_''${feature}_RESORTS"
      done
      min=PIN_COLLECTOR_PEOPLE_FLAGS_MIN_COLLECTORS

      for var in $vars $min; do
        [ "$(q "$config | has(\"$var\")" "$absent")" = false ] || fail "$var set with parksTrading absent"
      done
      [ "$(q "$annotations | has(\"$note\")" "$absent")" = false ] || fail "the parks-trading annotation is rendered with parksTrading absent"

      # On: each of the six is the string "wdw,dlr"; the collectors gate keeps the app's default.
      for var in $vars; do
        [ "$(q "$config | .$var" "$on")" = wdw,dlr ] || fail "$var is not wdw,dlr with all six on"
        [ "$(q "$config | .$var | tag" "$on")" = '!!str' ] || fail "$var is not a string"
      done
      [ "$(q "$config | has(\"$min\")" "$on")" = false ] || fail "$min set without peopleFlagsMinCollectors"
      six="shops=wdw,dlr hotels=wdw,dlr boardPictures=wdw,dlr spots=wdw,dlr peopleFlags=wdw,dlr usualTimes=wdw,dlr"
      [ "$(q "$annotations | .[\"$note\"]" "$on")" = "$six" ] \
        || fail "the parks-trading annotation is not the six on: $(q "$annotations | .[\"$note\"]" "$on")"
      # The collectors gate, a one-line follow-up: the string "0" and named in the annotation.
      [ "$(q "$config | .$min" "$onMin")" = 0 ] || fail "$min is not 0 with peopleFlagsMinCollectors = 0"
      [ "$(q "$config | .$min | tag" "$onMin")" = '!!str' ] || fail "$min is not a string"
      [ "$(q "$annotations | .[\"$note\"]" "$onMin")" != "$(q "$annotations | .[\"$note\"]" "$on")" ] \
        || fail "peopleFlagsMinCollectors doesn't change the annotation (the API wouldn't restart)"
      # The release's 1: the string "1", named in the annotation after the six.
      [ "$(q "$config | .$min" "$onMinOne")" = 1 ] || fail "$min is not 1 with peopleFlagsMinCollectors = 1"
      [ "$(q "$config | .$min | tag" "$onMinOne")" = '!!str' ] || fail "$min is not a string with 1"
      [ "$(q "$annotations | .[\"$note\"]" "$onMinOne")" = "$six peopleFlagsMinCollectors=1" ] \
        || fail "the parks-trading annotation is not the six and the minimum 1: $(q "$annotations | .[\"$note\"]" "$onMinOne")"
      # Only the listed features: shops alone sets one setting.
      [ "$(q "$config | .PIN_COLLECTOR_TRADING_IN_SHOPS_RESORTS" "$shopsOnly")" = wdw ] || fail "shops alone isn't wdw"
      [ "$(q "$config | has(\"PIN_COLLECTOR_SPOTS_RESORTS\")" "$shopsOnly")" = false ] || fail "shops alone sets spots"

      # The other annotations stay as they were.
      for render in "$on" "$onMin" "$onMinOne"; do
        for other in feature-gates photo-checks gift-lists expected-image-revision; do
          [ "$(q "$annotations | .[\"pin-collector.saldivar.io/$other\"]" "$render")" = "$(q "$annotations | .[\"pin-collector.saldivar.io/$other\"]" "$absent")" ] \
            || fail "parksTrading changes the $other annotation ($render)"
        done
        # Every annotation but parks-trading, as a whole: none added or removed.
        [ "$(j "$annotations | del(.[\"$note\"])" "$render")" = "$(j "$annotations" "$absent")" ] \
          || fail "parksTrading adds or changes another annotation ($render)"
      done

      # No secret and no other setting. The secret items are really there (a selector that matched nothing would
      # compare "" with "").
      [ "$(q "$items | length" "$absent")" -gt 0 ] 2>/dev/null || fail "the API's runtime-secret items are empty or missing"
      others="$config"
      for var in $vars $min; do others="$others | del(.$var)"; done
      for render in "$on" "$onMin" "$onMinOne"; do
        [ "$(j "$items" "$render")" = "$(j "$items" "$absent")" ] || fail "parksTrading changes the API's secret items ($render)"
        [ "$(j "$others" "$render")" = "$(j "$config" "$absent")" ] || fail "parksTrading changes another setting ($render)"
        # The API Deployment, but for the parks-trading annotation, is as it was: env, volumes, containers, all of it.
        deploy="select(.kind == \"Deployment\" and .metadata.name == \"api\") | del(.spec.template.metadata.annotations[\"$note\"])"
        [ "$(j "$deploy" "$render")" = "$(j "$deploy" "$absent")" ] || fail "parksTrading changes the API Deployment beyond its annotation ($render)"
      done
      [ -n "$(j "select(.kind == \"Deployment\" and .metadata.name == \"api\") | .spec.template.spec.containers" "$absent")" ] \
        || fail "the API Deployment is missing from the render"

      # The API's alone: no other ConfigMap gets any of them.
      for name in $(yq -N 'select(.kind == "ConfigMap") | .metadata.name' "$on"); do
        [ "$name" = pin-collector-api-config ] && continue
        for var in $vars $min; do
          [ "$(q "select(.kind == \"ConfigMap\" and .metadata.name == \"$name\") | .data | has(\"$var\")" "$onMin")" = false ] \
            || fail "$var reaches $name"
        done
      done

      # Every object but the API ConfigMap and the API Deployment renders as it did.
      rest='select(.kind != "ConfigMap" or .metadata.name != "pin-collector-api-config") | select(.kind != "Deployment" or .metadata.name != "api")'
      for render in "$onMin" "$onMinOne"; do
        [ "$(j "$rest" "$render")" = "$(j "$rest" "$absent")" ] || fail "parksTrading changes another object ($render)"
      done
      # The migration Job keeps its name, so turning trading on reruns no migration.
      [ -n "$(q "$job" "$absent")" ] || fail "the migration Job is missing from the render"
      [ "$(q "$job" "$on")" = "$(q "$job" "$absent")" ] || fail "parksTrading renames the migration Job"
      [ "$(q "$job" "$onMinOne")" = "$(q "$job" "$absent")" ] || fail "the minimum renames the migration Job"

      touch "$out"
    ''
