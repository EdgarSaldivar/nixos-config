"""An interrupted run must end exactly like one that was left alone."""
import hashlib
import os
import random
import signal
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
STEPS = 40


def train(stop_at):
    import numpy as np
    import torch
    from torch import nn

    import seat_run

    random.seed(1), np.random.seed(1), torch.manual_seed(1)
    # A frozen layer, a layer with buffers, and dropout, which uses the random state.
    model = nn.Sequential(nn.Linear(8, 16), nn.BatchNorm1d(16), nn.Dropout(0.3), nn.Linear(16, 1))
    model[0].requires_grad_(False)
    opt = torch.optim.AdamW((p for p in model.parameters() if p.requires_grad), lr=1e-2)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, STEPS)
    # A worker that is told to stop must stop, handler or not. Starting one also
    # draws a random number, after the save was loaded.
    data = torch.utils.data.DataLoader(torch.arange(4), num_workers=1)
    run = seat_run.Run("resume.pt", STEPS, model=model, opt=opt, sched=sched, settings={"lr": 1e-2})
    assert len(list(data)) == 4
    for step in run:
        x = torch.randn(32, 8) + float(np.random.rand()) + random.random()
        loss = (model(x) - x.sum(1, keepdim=True)).pow(2).mean()
        opt.zero_grad()
        loss.backward()
        opt.step()
        sched.step()
        run.extra["best"] = min(run.extra.get("best", 1e9), loss.item())
        if step in stop_at:
            os.kill(os.getpid(), signal.SIGTERM)
    with open("result", "w") as f:
        whole = b"".join(t.numpy().tobytes() for t in model.state_dict().values())
        f.write(f"{hashlib.sha256(whole).hexdigest()} {run.extra['best']!r}")
    run.finish()


def start(folder, *stop_at):
    return subprocess.run([sys.executable, os.path.abspath(__file__), "train", *map(str, stop_at)], cwd=folder, timeout=120,
                          env={**os.environ, "PYTHONPATH": HERE}, capture_output=True, text=True)


def read(folder, name):
    with open(os.path.join(folder, name)) as f:
        return f.read()


def main():
    with tempfile.TemporaryDirectory() as straight, tempfile.TemporaryDirectory() as cut:
        done = start(straight)
        assert done.returncode == 0, done.stderr
        for stop, first in ((13, 0), (14, 13), (31, 14)):
            out = start(cut, stop)
            assert out.returncode == 85, (out.returncode, out.stderr)
            assert read(cut, "progress").split() == [str(stop), str(STEPS)]
            assert not first or f"carrying on from step {first} " in out.stdout, out.stdout
        # Asked to stop during its last step: finish instead.
        last = start(cut, STEPS)
        assert last.returncode == 0, last.stderr
        assert read(cut, "result") == read(straight, "result"), "a paused run ended differently"
        assert not os.path.exists(os.path.join(cut, "resume.pt"))
        assert read(cut, "progress").split() == [str(STEPS), str(STEPS)]

        # A save made with other settings is refused, and kept.
        assert start(cut, 5).returncode == 85
        path = os.path.join(cut, "resume.pt")
        import torch

        state = torch.load(path, weights_only=False)
        state["settings"] = "other"
        torch.save(state, path)
        refused = start(cut)
        assert refused.returncode == 1 and "other settings" in refused.stderr, refused.stderr
        assert os.path.exists(path)
    print("ok")


if __name__ == "__main__":
    train({int(a) for a in sys.argv[2:]}) if sys.argv[1:2] == ["train"] else main()
