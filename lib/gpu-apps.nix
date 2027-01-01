# Who uses the models on the GPU cards, and which ones are good enough for each.
#
# The router on pelargir (pkgs/gpu-router) reads this. An app talks to one
# address and says its `id`; its request goes to the first card in `cards` that
# serves one of `models` at that moment. A card that serves something else, has a
# game or a training run on it, or is off, is passed over. Nothing is loaded or
# stopped for an app: docs/operations/gpu-seats.md has the addresses and the rest.
#
# `cards`: in order of preference, from lib/gpu-seats.nix.
# `models`: names from lib/inference-profiles.nix and lib/seat-models.nix. ⛔ LIST
#   ONLY WHAT THE APP WORKS WITH. An app that was checked with one model must name
#   that one alone, or it will get another without noticing.
# `needs`: what every request of it needs, of `can` there. A request that carries
#   an image or a video is matched by itself, whatever this says.
# `context`: the shortest window that will do.
# `wake`: a machine that sleeps may be woken for it. Leave it out for anything
#   that runs unattended: a machine put to sleep should stay asleep.
# `loopback`: also answer on this port of pelargir itself, for this app alone.
#
# Any model can be asked for by its own name too, on whichever card serves it.
{
  # No login, so tailnet only.
  port = 8005;
  host = "pelargir";

  apps = [
    {
      id = "home";
      title = "Home Assistant";
      # It switches things by calling tools. Muse and Qwen4 both did in a trial
      # on every card below.
      needs = [ "tools" ];
      models = [
        "muse-glimmer-1.5-30b-uncensored"
        "qwen4-35b-a3b-fast"
        "qwen4-35b-a3b-vision"
      ];
      cards = [
        "nardol-4090"
        "erelas-3090"
        "edoras-3090"
      ];
      wake = true;
      # Where its integration has always pointed.
      loopback = 8001;
    }
    {
      id = "coding";
      title = "OpenCode";
      needs = [ "tools" ];
      # Not the video one, which answers one request at a time: an agent and its
      # helpers would wait for each other.
      models = [
        "muse-glimmer-1.5-30b-uncensored"
        "qwen4-35b-a3b-fast"
      ];
      context = 131072;
      cards = [
        "nardol-4090"
        "erelas-3090"
        "edoras-3090"
      ];
      wake = true;
    }
    {
      id = "dungeon-scriber";
      title = "Dungeon Scriber";
      # Its training base. A fine-tune of it gets its own name, never this one.
      models = [
        "qwen4-35b-a3b-fast"
        "qwen4-35b-a3b-vision"
      ];
      cards = [
        "nardol-4090"
        "erelas-3090"
        "edoras-3090"
      ];
    }
    {
      id = "pin-collector";
      title = "Pin Collector sheets";
      needs = [ "images" ];
      # ⛔ ONLY THE ONE ITS READER WAS CHECKED WITH. The 3090 has the same model
      # as "qwen3.5-9b", but that one shrinks a photo to 1 MP and this reads 4 MP.
      models = [ "qwen3.5-9b-fp8-batch" ];
      cards = [ "edoras-a4000" ];
    }
    {
      id = "seerrai";
      title = "SeerrAI";
      models = [
        "qwen4-35b-a3b-vision"
        "qwen4-35b-a3b-fast"
        "muse-glimmer-1.5-30b-uncensored"
      ];
      # The other way round, to stay out of the way of talking and coding.
      cards = [
        "erelas-3090"
        "edoras-3090"
        "nardol-4090"
      ];
    }
  ];
}
