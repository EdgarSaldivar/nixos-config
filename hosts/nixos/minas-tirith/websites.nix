# The folder the apps' front pages are served from (manifests/websites.yaml mounts it
# read-only). Its contents are copied in from the apps' own repositories; see
# docs/runbooks/minas-tirith/websites.md.
{ ... }:
{
  systemd.tmpfiles.rules = [ "d /srv/websites 0755 edgar users -" ];
}
