# PinCollector's Rust server (PinCollector backend-rs, program pc-server), beside the Python API.
#
# Two settings move the service over (PinCollector docs/runbooks/rust-cutover.md). Each concerns one host alone:
#
#   visitors   who answers the collectors: minas' public route leads to Service `api` (Python) or `server` (Rust).
#              Switch minas; Traefik reads the route within seconds and no Pod restarts. The way back is the same.
#   jobs       who does what comes round: Python's loops and CronJobs, or Rust's Deployment `work` and the same CronJobs
#              with Rust's image. Switch pelargir; the API's Pod restarts (its loops' settings change), so do it while
#              visitors = "rust". To go back: visitors at once, it takes seconds; jobs at a quiet moment.
#
# Python stays up as the way back until it is taken out. Migrations are still Alembic's (pin-collector.yaml.in).
#
# Turn it off with `enabled = false`, which renders zero replicas. Reverting this change, or switching pelargir to an
# older generation, does NOT stop it: k3s doesn't remove what a file that is gone had made, so the Pod would keep running
# with the production credentials. After either, delete Deployment `server` by hand. The API's `apiMaintenance` stops it
# too: during a restore nothing may use the database.
{
  enabled = true;
  visitors = "python";
  jobs = "python";
  gitRevision = "787584037069439baf5be37042c18a03e48f3d06";
  # Published by hand on nardol. The revision label and GET /health's build_sha name the revision above.
  image = "ghcr.io/edgarsaldivar/pin-collector-server@sha256:494a888f7f9a79ebb6b0a423f6e0bd3ca8d77cb91b89ad775488d6fc38bc5b3b";
}
