# Every GPU the fleet can put to work, as data. One GPU is one "seat".
#
# ⛔ ONE FILE, READ BY BOTH SIDES, for the reason lib/inference-profiles.nix
# gives: the hosts report on these cards (modules/nixos/fleet/gpu-seats.nix) and
# the Mac menu draws them (pkgs/amon-din.nix), and two hand-kept lists drift.
#
# ⛔ CARDS ARE NAMED BY UUID, NEVER BY INDEX. PCI order has already changed on
# this fleet when a drive was added.
#
# Adding a card is one entry here. What runs on it (units, health address) is
# the host's own business and is set beside that host's configuration.
{
  # Read-only status, one service per host, tailnet only.
  port = 8003;

  # In menu order.
  seats = [
    {
      id = "nardol-4090";
      host = "nardol";
      card = "4090";
      uuid = "GPU-b5864669-d804-c2f5-e94b-60885d9012af";
      games = true;
      # Files a job holds with flock while it owns the card. Held means busy,
      # whoever holds it; the menu names the job from its process or container.
      locks = [
        "/home/edgar/ds-real-table/llm/bakeoff/gpu.lock"
        "/tmp/pinseg-gpu.lock"
      ];
    }
    {
      id = "erelas-3090";
      host = "erelas";
      card = "3090";
      uuid = "GPU-6dda6c74-00cd-a40f-442e-e952e7c54db1";
      locks = [ "/home/edgar/ds-work-erelas/gpu.lock" ];
    }
    {
      id = "erelas-3060";
      host = "erelas";
      card = "3060";
      uuid = "GPU-18ad2ac6-0add-e7d8-41b7-7579aea5f6c4";
      locks = [ ];
    }
    {
      id = "edoras-a4000";
      host = "edoras";
      card = "A4000";
      uuid = "GPU-e26e87e1-860f-0a89-7ff2-bb91cd5027a3";
      locks = [ "/home/edgar/ds-work-edoras/gpu1.lock" ];
    }
    {
      id = "edoras-3090";
      host = "edoras";
      card = "3090";
      uuid = "GPU-fe6604a2-e3a8-7eb0-2716-8fb9d8327cba";
      locks = [ "/home/edgar/ds-work-edoras/gpu0.lock" ];
    }
  ];
}
