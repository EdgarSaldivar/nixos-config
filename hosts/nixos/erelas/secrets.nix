# erelas — secret values exist only below /run. The SSH host key is the sole
# machine identity: it was generated off-box and is placed into /etc/ssh at
# install, so sops-nix decrypts from first boot. A host that generated its own
# key would be locked out of its secrets.
#
# ⛔ NO DISK ENCRYPTION (owner decision 2026-12-09), unlike nardol's LUKS2 +
# Tang. The disk holds public model weights, the secrets below and, once the
# DS worker arrives, whatever a job leaves behind; the worker's contract is
# that it retains nothing after a job (ADR 0010). If the box or its NVMe is
# stolen, rotate:
#   - remove the erelas node from the tailnet
#   - THE HOST KEY FIRST: it is the age identity for secrets/erelas.yaml, which
#     is public. A thief holding it decrypts every later value committed there.
#     Generate a new key, change host_erelas in .sops.yaml, `sops updatekeys
#     secrets/erelas.yaml`, and install with the new key, never the old one
#   - edgar_password_hash (console password)
#   - any workload key added to secrets/erelas.yaml later (the DS worker token)
{ config, lib, ... }:
{
  # Preserve a last-known-good shadow password if a later sops activation
  # fails. On first install the neededForUsers secret still supplies the hash.
  users.mutableUsers = lib.mkForce true;

  sops = {
    defaultSopsFile = ../../../secrets/erelas.yaml;
    defaultSopsFormat = "yaml";
    age = {
      sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
      generateKey = false;
    };

    secrets = {
      # Console login for local rescue; plaintext at
      # ~/Development/secrets/erelas/console_password on the Mac.
      edgar_password_hash.neededForUsers = true;
      tailscale_auth_key = { };
    };
  };

  users.users.edgar.hashedPasswordFile = config.sops.secrets.edgar_password_hash.path;
}
