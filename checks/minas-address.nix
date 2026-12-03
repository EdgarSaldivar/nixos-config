# minas takes its LAN address by DHCP, on a LAN whose subnet changes. Nothing the cluster
# or the host serves may name a LAN address again; they use
# hosts/nixos/minas-tirith/node-address.nix.
{
  lib,
  pkgs,
  nixosConfigurations,
  ...
}:
let
  minas = nixosConfigurations.minas-tirith.config;
  nodeAddress = import ../hosts/nixos/minas-tirith/node-address.nix;
  hostnames = import ../hosts/nixos/minas-tirith/traefik-hostnames.nix;
  nodeServices = builtins.readFile ../hosts/nixos/minas-tirith/manifests/node-services.yaml;
  renderers = builtins.readFile ../hosts/nixos/pelargir/manifest-renderers.nix;

  # The manual EndpointSlices' backends: list items that are bare IPv4 addresses.
  endpoints = lib.filter (a: a != null) (
    map (
      l:
      let
        m = builtins.match " *- ([0-9.]+)" l;
      in
      if m == null then null else lib.head m
    ) (lib.splitString "\n" nodeServices)
  );

  manifestDir = ../hosts/nixos/minas-tirith/manifests;
  # Comments may tell the history; configuration may not use the retired address.
  namesOldAddress =
    text:
    lib.any (l: lib.hasInfix "10.0.1.6" l && !(lib.hasPrefix "#" (lib.trim l))) (
      lib.splitString "\n" text
    );
  offenders = lib.filter (n: namesOldAddress (builtins.readFile (manifestDir + "/${n}"))) (
    lib.attrNames (builtins.readDir manifestDir)
  );

  lanNetworks = [
    minas.systemd.network.networks."10-lan"
    minas.boot.initrd.systemd.network.networks."10-lan"
  ];
in
if endpoints == [ ] || lib.any (a: a != nodeAddress) endpoints then
  throw "minas-address: node-services.yaml endpoints are ${toString endpoints}, expected only ${nodeAddress}"
else if minas.networking.hosts.${nodeAddress} or [ ] != hostnames then
  throw "minas-address: networking.hosts must map the Traefik hostnames to ${nodeAddress}"
else if !(lib.hasInfix "\${minasNodeAddress} \${h}" renderers) then
  throw "minas-address: coredns-custom must answer with minasNodeAddress"
else if offenders != [ ] then
  throw "minas-address: manifests name the retired LAN address 10.0.1.6: ${toString offenders}"
else if lib.any (n: n.address != [ ] || n.networkConfig.DHCP or null != "ipv4") lanNetworks then
  throw "minas-address: 10-lan must take its address by DHCP only, in userspace and the initrd"
else if
  !(lib.any (
    r: r.Priority or null == 5000 && r.Table or null == "main" && r.SuppressPrefixLength or null == 0
  ) (lib.head lanNetworks).routingPolicyRules)
then
  throw "minas-address: 10-lan must declare the connected-subnets-before-Tailscale rule (networking.nix)"
else
  pkgs.runCommand "minas-address-ok" { } "touch $out"
