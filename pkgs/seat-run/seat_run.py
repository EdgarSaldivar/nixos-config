"""Makes a PyTorch training loop pausable, for the training queue of a GPU card.

One file, needs only torch; `seatctl new` puts a copy in every run folder. It
knows nothing about the trainer: it saves what it is given.

    run = Run("resume.pt", steps, model=model, opt=opt, sched=sched)
    for step in run:                     # 1 to steps, or from after the last save
        ...forward, backward, opt.step(), sched.step()...
    model.save_pretrained("adapter")     # your own final save
    run.finish()

After each step it writes the progress the menu shows. It saves every `every`
seconds, and, once the queue has asked the run to stop, saves and exits 85. The
next start carries on from there.

A save holds the trainable weights and the buffers (not frozen weights, so a LoRA
save stays small), the state of everything else that was passed, and the random
state of Python, NumPy and torch. Put anything else the loop needs back, such as the
best score so far, in `run.extra`. Data order is yours: work it out from `step`
and a fixed seed. For epochs, make one flat list of batches and take `[step - 1]`.
"""
import os
import random
import signal
import sys
import time

import torch

SAVED = 85  # what the queue takes as "saved, not finished"


def _tensors(model):
    """The parts of a model that training changes, by name."""
    found = {n: p for n, p in model.named_parameters() if p.requires_grad}
    found.update(model.named_buffers())
    return found


def _numpy():
    return sys.modules.get("numpy")


class Run:
    def __init__(self, path, steps, *, model=None, every=900, settings=None, **parts):
        """`parts` are objects with state_dict and load_state_dict. `settings` is
        anything that must not change between starts; a save made with other
        settings is refused rather than mixed in."""
        self.path, self.steps, self.every = str(path), int(steps), every
        self.model, self.parts = model, parts
        self.settings = repr((self.steps, settings))
        self.step, self.extra = 0, {}
        self._stop, self._pid, self._saved = False, os.getpid(), time.monotonic()
        self._random = None
        signal.signal(signal.SIGTERM, self._on_term)
        if os.path.exists(self.path):
            self._load()
        self._progress(self.step)

    def _on_term(self, signum, frame):
        if os.getpid() == self._pid:
            self._stop = True
        else:  # a data-loader worker got a copy of this handler: just stop it
            signal.signal(signum, signal.SIG_DFL)
            os.kill(os.getpid(), signum)

    def __iter__(self):
        # Now, not when loading: whatever is set up in between, a data loader for
        # one, draws random numbers too, and the run would end differently.
        if self._random:
            self._restore_random(self._random)
            self._random = None
        for step in range(self.step + 1, self.steps + 1):
            yield step
            self._after(step)

    def _after(self, step):
        self.step = step
        self._progress(step)
        # A run that is on its last step finishes instead.
        if self._stop and step < self.steps:
            self.save()
            print(f"saved at step {step} of {self.steps}", flush=True)
            sys.exit(SAVED)
        if time.monotonic() - self._saved >= self.every:
            self.save()

    def save(self):
        np = _numpy()
        state = {
            "settings": self.settings,
            "step": self.step,
            "extra": self.extra,
            "model": {n: t.detach().cpu() for n, t in _tensors(self.model).items()} if self.model is not None else {},
            "parts": {n: p.state_dict() for n, p in self.parts.items()},
            "python": random.getstate(),
            "numpy": np.random.get_state() if np else None,
            "torch": torch.get_rng_state(),
            "cuda": torch.cuda.get_rng_state_all() if torch.cuda.is_available() else [],
        }
        # Never leave half a save where a whole one was.
        with open(self.path + ".new", "wb") as f:
            torch.save(state, f)
            f.flush()
            os.fsync(f.fileno())
        os.replace(self.path + ".new", self.path)
        self._saved = time.monotonic()

    def _load(self):
        # weights_only is off for the random states. This is the run's own file.
        state = torch.load(self.path, map_location="cpu", weights_only=False)
        if state["settings"] != self.settings:
            raise SystemExit(f"{self.path} was saved with other settings; move it away to start over")
        if set(state["parts"]) != set(self.parts):
            raise SystemExit(f"{self.path} holds {sorted(state['parts'])}, not {sorted(self.parts)}")
        if self.model is not None:
            now = _tensors(self.model)
            if set(now) != set(state["model"]):
                odd = sorted(set(now) ^ set(state["model"]))[:3]
                raise SystemExit(f"{self.path} does not fit this model, for example {odd}")
            with torch.no_grad():
                for name, tensor in now.items():
                    tensor.copy_(state["model"][name])
        for name, part in self.parts.items():
            part.load_state_dict(state["parts"][name])
        self._random = {k: state[k] for k in ("python", "numpy", "torch", "cuda")}
        self.step, self.extra = state["step"], state["extra"]
        print(f"carrying on from step {self.step} of {self.steps}", flush=True)

    @staticmethod
    def _restore_random(state):
        random.setstate(state["python"])
        np = _numpy()
        if np and state["numpy"]:
            np.random.set_state(state["numpy"])
        torch.set_rng_state(state["torch"])
        if state["cuda"] and torch.cuda.is_available():
            torch.cuda.set_rng_state_all(state["cuda"])

    def _progress(self, step):
        with open("progress.new", "w") as f:
            f.write(f"{step} {self.steps}\n")
        os.replace("progress.new", "progress")

    def finish(self):
        """Call last, once the result is safely written: the save is removed."""
        self._progress(self.steps)
        if os.path.exists(self.path):
            os.remove(self.path)
