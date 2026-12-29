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
  gitRevision = "76d6fc59684fffa8c08a4e0018100f4fb2f9b4fe";
  # Published by hand on nardol. The revision label and GET /health's build_sha name the revision above.
  image = "ghcr.io/edgarsaldivar/pin-collector-server@sha256:e6ec0f4e3fa24499886f53983a898f317617be6bd4985a63c23251f890df526f";
}
