# Scenes: several cards changed in one click from the Amon Dîn menu.
#
# The Mac shows what a scene would stop and asks first (pkgs/amon-din-scene.nix).
# A card a scene does not name is never touched, and neither is one that trains
# or runs someone else's job. Scenes saved from the menu live on the Mac, in
# ~/.config/amon-din/scenes.json, in this same shape.
#
# `cards` maps an id from lib/gpu-seats.nix to a model that card offers, `free`,
# or `play` (only a card with games on it). `until` puts the cards it changed
# back at that time; the hosts do that, so the Mac can sleep. `opencode` is the
# card OpenCode should use from then on.
{
  game-night = {
    name = "Game night";
    summary = "Play on nardol. Muse serves on erelas instead, and OpenCode moves there.";
    cards = {
      nardol-4090 = "play";
      erelas-3090 = "muse-glimmer-1.5-30b-uncensored";
    };
    opencode = "erelas-3090";
  };

  everything-serving = {
    name = "Everything serving";
    summary = "Muse on nardol, Qwen4 for video on erelas and for coding on edoras, and Pin Collector's reader.";
    cards = {
      nardol-4090 = "muse-glimmer-1.5-30b-uncensored";
      erelas-3090 = "qwen4-35b-a3b-vision";
      edoras-3090 = "qwen4-35b-a3b-fast";
      edoras-a4000 = "qwen3.5-9b-fp8-batch";
    };
    opencode = "nardol-4090";
  };

  train-overnight = {
    name = "Clear for training until 7 AM";
    summary = "Empties the three 24 GB cards for training or other jobs. Each model comes back at 7, or when the job on its card ends.";
    cards = {
      nardol-4090 = "free";
      erelas-3090 = "free";
      edoras-3090 = "free";
    };
    until = "07:00";
  };
}
