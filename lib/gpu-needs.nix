# What the GPU cards are for, most important first, and where each can run.
#
# The planner on pelargir (pkgs/gpu-planner) reads this. When a need's home card,
# the first in its list, is taken by a game, a run or a job, has failed or does
# not answer, it works out which other card could do it. ⛔ IT ONLY SAYS SO. No
# card changes until someone clicks; that is the trial before any card is on Auto.
#
# A card that serves something else, or was left free, is somebody's choice and
# never a reason to suggest anything.
#
# ⛔ ONLY WHAT CAN FOLLOW A MOVE BELONGS HERE: what Amon Dîn moves itself, or what
# asks through the router (lib/gpu-apps.nix). Pin Collector talks to one fixed
# card. Home Assistant follows, and takes any model that "coding" brings up.
#
# `metBy`: serving any of these models, on any card listed, meets the need.
# `opencode`: agreeing to a suggestion moves OpenCode along.
# `cards`: a card (lib/gpu-seats.nix) and the model it would serve; it must offer it.
{
  # GET /plan, tailnet only, no login and nothing to change.
  port = 8004;
  host = "pelargir";

  needs = [
    {
      id = "coding";
      title = "Coding";
      opencode = true;
      metBy = [
        "muse-glimmer-1.5-30b-uncensored"
        "qwen4-35b-a3b-fast"
      ];
      cards = [
        {
          seat = "nardol-4090";
          model = "muse-glimmer-1.5-30b-uncensored";
        }
        {
          seat = "erelas-3090";
          model = "muse-glimmer-1.5-30b-uncensored";
        }
        {
          seat = "edoras-3090";
          model = "muse-glimmer-1.5-30b-uncensored";
        }
      ];
    }
    {
      id = "video";
      title = "Video";
      metBy = [
        "qwen4-35b-a3b-vision"
        "muse-glimmer-1.5-30b-uncensored"
      ];
      cards = [
        {
          seat = "erelas-3090";
          model = "qwen4-35b-a3b-vision";
        }
        {
          seat = "nardol-4090";
          model = "qwen4-35b-a3b-vision";
        }
      ];
    }
  ];
}
