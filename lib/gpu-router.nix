# What the router is told: lib/gpu-apps.nix put together with what each card can
# serve. Used by pelargir, and by the check that proves every app has a card.
{
  lib,
  apps ? import ./gpu-apps.nix,
  seats ? import ./gpu-seats.nix,
  profiles ? import ./inference-profiles.nix,
  seatModels ? import ./seat-models.nix,
}:
let
  modelsOf =
    s: if s.id == "nardol-4090" then profiles.profiles else (seatModels.${s.id} or { }).models or { };
  # A card that serves nothing is nobody's.
  cards = lib.filter (s: modelsOf s != { }) seats.seats;
  byId = lib.listToAttrs (map (s: lib.nameValuePair s.id s) cards);

  card =
    s:
    let
      host = seats.hosts.${s.host} or { };
    in
    {
      name = "${s.host} ${s.card}";
      status = "http://${s.host}:${toString seats.port}/seats";
      url = "http://${s.host}:${toString ((seatModels.${s.id} or { }).port or 8000)}";
      models = lib.mapAttrs (_: m: {
        inherit (m) label can;
        served = if m.modelId or null == null then "default" else m.modelId;
        context = m.maxModelLen;
      }) (modelsOf s);
    }
    // lib.optionalAttrs (host ? mac) {
      inherit (host) mac broadcast;
      lease = "http://${s.host}:${toString host.leasePort}";
    };

  enough = a: m: m.maxModelLen >= a.context or 0 && lib.all (n: lib.elem n m.can) (a.needs or [ ]);
  places =
    a: ids:
    lib.filter (p: p.models != [ ]) (
      map (id: {
        card = id;
        models = lib.filter (n: enough a (modelsOf byId.${id}).${n}) (
          lib.intersectLists a.models (lib.attrNames (modelsOf byId.${id}))
        );
      }) ids
    );
  named = map (a: {
    inherit (a) id title;
    listed = true;
    wake = a.wake or false;
    cards = places a a.cards;
  }) apps.apps;

  # Each model by its own name, on every card that has it.
  labels = lib.foldl' (all: s: all // lib.mapAttrs (_: m: m.label) (modelsOf s)) { } cards;
  single = lib.mapAttrsToList (id: title: {
    inherit id title;
    listed = false;
    wake = false;
    cards = places { models = [ id ]; } (map (s: s.id) cards);
  }) labels;
in
{
  listen = [
    { addr = "0.0.0.0:${toString apps.port}"; }
  ]
  ++ map (a: {
    addr = "127.0.0.1:${toString a.loopback}";
    app = a.id;
  }) (lib.filter (a: a ? loopback) apps.apps);
  wait_seconds = 90;
  cards = lib.mapAttrs (_: card) byId;
  apps = named ++ single;
}
