"""The decisions of ../scripts/rtx3090-fan-curve.py, without a GPU.

Importing pynvml loads no library (that happens at nvmlInit), so the module's pure
functions run anywhere.
"""

import dataclasses
import importlib.util
import pathlib

import pytest

_path = pathlib.Path(__file__).resolve().parent.parent / "scripts" / "rtx3090-fan-curve.py"
_spec = importlib.util.spec_from_file_location("fan_curve", _path)
fc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(fc)

CFG = fc.Config(
    core_points=fc.parse_points("60:50,68:58,74:68"),
    mem_points=fc.parse_points("80:55,86:72"),
    core_auto=78,
    mem_auto=90,
    cool_s=600,
    mem_max_age_s=60,
)
NOW = 1_000_000.0


def run(core=70, mem=82, reasons=0, busy=True, foreign=False, cool_until=0.0):
    return fc.step(CFG, core, mem, reasons, busy, foreign, NOW, cool_until)


def test_parse_points_sorts():
    assert fc.parse_points("74:68,60:50,68:58") == ((60, 50), (68, 58), (74, 68))


@pytest.mark.parametrize(
    "temp, speed",
    [(40, 50), (60, 50), (64, 54), (68, 58), (71, 63), (74, 68), (77, 68)],
)
def test_core_curve(temp, speed):
    assert fc.curve(CFG.core_points, temp) == speed


@pytest.mark.parametrize("temp, speed", [(70, 55), (80, 55), (83, 64), (86, 72), (89, 72)])
def test_memory_curve(temp, speed):
    assert fc.curve(CFG.mem_points, temp) == speed


def test_busy_and_cool_takes_the_higher_curve():
    assert run(core=70, mem=80) == (61, None, 0.0)  # core curve wins
    assert run(core=62, mem=86) == (72, None, 0.0)  # GDDR6X curve wins


@pytest.mark.parametrize(
    "kwargs, why",
    [
        ({"core": 78}, "core 78 C"),
        ({"mem": 90}, "GDDR6X 90 C"),
        ({"reasons": fc.N.nvmlClocksEventReasonSwThermalSlowdown}, "thermal slowdown 0x20"),
        ({"reasons": fc.N.nvmlClocksEventReasonHwSlowdown}, "thermal slowdown 0x8"),
    ],
)
def test_heat_gives_the_driver_the_fans_and_starts_the_cool_down(kwargs, why):
    assert run(**kwargs) == (None, why, NOW + 600)


def test_heat_wins_even_while_idle_or_yielding():
    assert run(core=80, busy=False, foreign=True) == (None, "core 80 C", NOW + 600)


def test_power_cap_alone_is_not_heat():
    assert run(reasons=fc.N.nvmlClocksEventReasonSwPowerCap)[0] == 61


def test_no_memory_reading_fails_safe():
    assert run(mem=None) == (None, "no fresh GDDR6X reading", 0.0)


def test_core_heat_still_counts_without_a_memory_reading():
    assert run(core=79, mem=None) == (None, "core 79 C", NOW + 600)


def test_idle_card_belongs_to_the_driver():
    assert run(busy=False) == (None, "no process", 0.0)


def test_yields_to_a_hand_started_copy():
    assert run(foreign=True) == (None, "a hand-started fan curve is running", 0.0)


@pytest.mark.parametrize(
    "core, mem, holding, rests",
    [
        (45, 60, False, True),  # a loaded model doing nothing
        (59, 79, False, True),
        (60, 70, False, False),  # working: the core is warm
        (50, 80, False, False),  # working: only the memory is
        (53, 60, True, False),  # still held just below the start
        (51, 71, True, True),
        (51, 73, True, False),
    ],
)
def test_rest_below_leaves_a_cool_card_to_the_driver(core, mem, holding, rests):
    cfg = dataclasses.replace(CFG, rest_below=60)
    speed, why, _ = fc.step(cfg, core, mem, 0, True, False, NOW, 0.0, holding)
    assert (speed is None) == rests
    assert why == ("cool" if rests else None)


def test_without_rest_below_a_cool_busy_card_keeps_the_curve():
    assert run(core=30, mem=40) == (55, None, 0.0)


def test_cool_down_holds_then_ends():
    assert run(cool_until=NOW + 1) == (None, "cooling down", NOW + 1)
    assert run(cool_until=NOW)[0] == 61


def test_read_mem(tmp_path):
    f = tmp_path / "rtx3090"
    f.write_text("84\n")
    mtime = f.stat().st_mtime
    assert fc.read_mem(str(f), 60, mtime + 10) == 84
    assert fc.read_mem(str(f), 60, mtime + 61) is None  # stale
    assert fc.read_mem(str(tmp_path / "missing"), 60, mtime) is None
    f.write_text("garbage\n")
    assert fc.read_mem(str(f), 60, f.stat().st_mtime) is None
