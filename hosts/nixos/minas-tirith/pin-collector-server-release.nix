# PinCollector's Rust server (PinCollector backend-rs, program pc-server), beside the Python API.
#
# Two settings move the service over (PinCollector docs/runbooks/rust-cutover.md):
#
#   visitors   who answers the collectors: minas' public route leads to Service `api` (Python) or `server` (Rust).
#              Switch minas: Traefik reads the route within seconds and no Pod restarts. Then pelargir: only its outage
#              monitor changes, which watches the Service that the route leads to.
#   jobs       who does what comes round: Python's loops and CronJobs, or Rust's Deployment `work` and the same CronJobs
#              with Rust's image. Switch pelargir. The API's Pod restarts (its loops' settings change), so do it while
#              visitors = "rust". `work` sends the pushes whatever the release's notificationSender says.
#
# ⛔ Going back: `visitors` first, on minas, before anything else on either host. While minas sends the collectors to
# `server`, none of these may reach pelargir: `enabled = false`, a revert, or a generation from before #277 (2026-12-29 14:22);
# each shuts Traefik out or stops the Pod. The quickest way is minas' generation from before, then the commit that says so.
# `jobs` can wait for a quiet moment.
#
# Python stays up as the way back until it is taken out. Migrations are still Alembic's (pin-collector.yaml.in).
#
# Turn it off with `enabled = false`, which renders zero replicas. A pelargir generation that doesn't know this file does NOT
# stop it: k3s doesn't remove what a file that is gone had made, so its Pods would keep running with the production
# credentials. After such a one delete Deployments `server` and `work` by hand. The API's `apiMaintenance` stops both too.
{
  enabled = true;
  visitors = "rust";
  jobs = "rust";
  gitRevision = "787584037069439baf5be37042c18a03e48f3d06";
  # Published by hand on nardol. The revision label and GET /health's build_sha name the revision above.
  image = "ghcr.io/edgarsaldivar/pin-collector-server@sha256:494a888f7f9a79ebb6b0a423f6e0bd3ca8d77cb91b89ad775488d6fc38bc5b3b";
}
