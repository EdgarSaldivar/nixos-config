{
  lib,
  pkgs,
  release ? import ./release.nix,
}:
let
  book = (builtins.fromJSON (builtins.readFile ./bookorbit/bookorbit.json)).items;
  protected =
    item:
    if
      builtins.elem item.kind [
        "Namespace"
        "PersistentVolumeClaim"
      ]
    then
      lib.recursiveUpdate item { metadata.labels."objectset.rio.cattle.io/prune" = "false"; }
    else
      item;
  bookObjects = map protected (
    builtins.filter (
      item:
      release.bookorbitEnabled
      || builtins.elem item.kind [
        "Namespace"
        "NetworkPolicy"
      ]
    ) book
  );
  pocketTemplate = builtins.readFile ./pocket-id/pocket-id.yaml.in;
  pocket = lib.splitString "\n---\n" (
    lib.replaceStrings [ "@@ISSUER_JSON@@" ] [ (builtins.toJSON release.issuer) ] pocketTemplate
  );
  isolation = lib.take 2 pocket;
  operatorIngress = builtins.readFile ./pocket-id/traefik-ingress.yaml;
  bookorbitIssuer = lib.splitString "\n---\n" (builtins.readFile ./pocket-id/bookorbit-issuer.yaml);
in
assert release.issuer == "https://id.saldivar.io";
assert builtins.length (lib.splitString "@@ISSUER_JSON@@" pocketTemplate) == 2;
assert builtins.length pocket == 5;
assert lib.hasInfix "\nkind: Namespace\n" (builtins.head isolation);
assert lib.hasInfix "\nkind: NetworkPolicy\n" (builtins.elemAt isolation 1);
[
  {
    name = "minas-household-bookorbit.yaml";
    path = pkgs.writeText "bookorbit.yaml" (
      lib.concatMapStringsSep "\n---\n" builtins.toJSON bookObjects + "\n"
    );
  }
  {
    name = "minas-household-pocket-id.yaml";
    path = pkgs.writeText "pocket-id.yaml" (
      lib.concatStringsSep "\n---\n" (
        if release.pocketIdEnabled then pocket ++ [ operatorIngress ] ++ bookorbitIssuer else isolation
      )
      + "\n"
    );
  }
]
