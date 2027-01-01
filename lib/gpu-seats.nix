# Every GPU the fleet can put to work, as data. One GPU is one "seat".
#
# ⛔ ONE FILE, READ BY BOTH SIDES, for the reason lib/inference-profiles.nix
# gives: the hosts report on these cards (modules/nixos/fleet/gpu-seats.nix) and
# the Mac menu draws them (pkgs/amon-din.nix), and two hand-kept lists drift.
#
# ⛔ CARDS ARE NAMED BY UUID, NEVER BY INDEX. PCI order has already changed on
# this fleet when a drive was added.
#
# Adding a card is one entry here; what it serves and trains is another in
# lib/seat-models.nix. docs/operations/gpu-seats.md has the steps, for a new
# machine too.
#
# `games = true`: Play works on this card. Its machine imports modules/nixos/games,
# and only one card of a machine can have it. `noGames` says why one never can.
{
  # Read-only status, one service per host, tailnet only.
  port = 8003;

  # Machines the Mac can wake (`mac`), or logs in to at another address than
  # their tailnet name. Status and models always use that name. A machine that
  # is not here is simply on, or does not answer.
  hosts.nardol = {
    address = "10.0.0.118";
    mac = "1c:86:0b:3f:08:53";
    # Where pelargir sends the magic packet, and what keeps it awake meanwhile.
    broadcast = "10.0.0.255:9";
    leasePort = 8002;
  };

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
      # pkgs/skipcore hides its bad core from CUDA alone. Games draw with Vulkan.
      noGames = "its bad core is only hidden from CUDA, so a game could hang the whole machine";
      locks = [ "/home/edgar/ds-work-erelas/gpu.lock" ];
    }
    {
      id = "erelas-3060";
      host = "erelas";
      card = "3060";
      uuid = "GPU-18ad2ac6-0add-e7d8-41b7-7579aea5f6c4";
      games = true;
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
