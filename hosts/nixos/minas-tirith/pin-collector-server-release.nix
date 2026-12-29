# PinCollector's Rust server (PinCollector backend-rs, program pc-server), beside the Python API.
#
# Nobody is sent to it: no ingress names it, and its NetworkPolicy lets in the API's Pods alone, for tests by hand. It
# runs no jobs (that is `pc-server work`) and no migrations. The switch to it is a change of its own (PinCollector
# docs/runbooks/rust-cutover.md).
#
# Turn it off with `enabled = false`, which renders zero replicas. Reverting this change, or switching pelargir to an
# older generation, does NOT stop it: k3s doesn't remove what a file that is gone had made, so the Pod would keep running
# with the production credentials. After either, delete Deployment `server` by hand. The API's `apiMaintenance` stops it
# too: during a restore nothing may use the database.
{
  enabled = true;
  gitRevision = "76d6fc59684fffa8c08a4e0018100f4fb2f9b4fe";
  # Published by hand on nardol. The revision label and GET /health's build_sha name the revision above.
  image = "ghcr.io/edgarsaldivar/pin-collector-server@sha256:e6ec0f4e3fa24499886f53983a898f317617be6bd4985a63c23251f890df526f";
}
