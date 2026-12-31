"""A quieter fan curve for the RTX 3090 while it is working; see ../rtx3090-fan-curve.nix.

While the card has a compute or graphics process, every fan is set to the higher of two
curves: one on the core temperature (NVML) and one on the GDDR6X junction temperature
(the file ../vram-temp.nix keeps current, since NVML cannot read it on GeForce cards).
Both are linear between their points and flat outside them.

The fans go back to the driver's own curve:
  - at once, and for COOL_S seconds after, when the core reaches CORE_AUTO, the GDDR6X
    reaches MEM_AUTO, or the card reports any thermal slowdown;
  - while the GDDR6X reading is missing or stale (fail safe: no memory reading, no curve);
  - while the card has no process (the driver's idle curve stops the fans);
  - with --rest-below, while it is cool, for a card that always holds a loaded model;
  - while a hand-started copy of this curve (any process whose command line contains
    YIELD_TO) is running, so the two never fight over the fans;
  - on exit, and from `--release`, which the unit runs after every stop or crash.

If anything else hands the fans back to the driver while the curve holds them, the next
pass takes them again.
"""

import argparse
import os
import signal
import sys
import time
from dataclasses import dataclass

import pynvml as N

# Clock-event reasons that mean the card is slowing itself down for heat: software
# thermal, hardware thermal, and hardware slowdown (which includes the power brake).
THERMAL_REASONS = (
    N.nvmlClocksEventReasonSwThermalSlowdown
    | N.nvmlClocksEventReasonHwThermalSlowdown
    | N.nvmlClocksEventReasonHwSlowdown
)

STATUS_EVERY_S = 300

# How far below the start temperatures the card must cool before the driver gets the fans
# back, so that a card near them does not swap curves every few seconds.
REST_MARGIN_C = 8


@dataclass(frozen=True)
class Config:
    core_points: tuple
    mem_points: tuple
    core_auto: int
    mem_auto: int
    cool_s: float
    mem_max_age_s: float
    rest_below: int = 0  # core C; 0: hold the curve whenever the card has a process


def parse_points(text):
    """'60:50,68:58' -> ((60, 50), (68, 58)), sorted by temperature."""
    points = []
    for item in text.split(","):
        temp, speed = item.split(":")
        points.append((int(temp), int(speed)))
    if not points:
        raise ValueError("a curve needs at least one point")
    return tuple(sorted(points))


def curve(points, temp):
    """Fan percent for a temperature: linear between points, flat outside them."""
    if temp <= points[0][0]:
        return points[0][1]
    for (t0, p0), (t1, p1) in zip(points, points[1:]):
        if temp <= t1:
            return round(p0 + (p1 - p0) * (temp - t0) / (t1 - t0))
    return points[-1][1]


def step(cfg, core, mem, reasons, busy, foreign, now, cool_until, holding=False):
    """One decision. Returns (speed, why, cool_until).

    speed is a fan percent for the curve to hold, or None for the driver to have the
    fans; why says why the driver has them (None when the curve does). holding says
    whether the curve has them now.
    """
    if core >= cfg.core_auto:
        return None, f"core {core} C", now + cfg.cool_s
    if mem is not None and mem >= cfg.mem_auto:
        return None, f"GDDR6X {mem} C", now + cfg.cool_s
    if reasons & THERMAL_REASONS:
        return None, f"thermal slowdown 0x{reasons:x}", now + cfg.cool_s
    if mem is None:
        return None, "no fresh GDDR6X reading", cool_until
    if foreign:
        return None, "a hand-started fan curve is running", cool_until
    if not busy:
        return None, "no process", cool_until
    if now < cool_until:
        return None, "cooling down", cool_until
    margin = REST_MARGIN_C if holding else 0
    if core < cfg.rest_below - margin and mem < cfg.mem_points[0][0] - margin:
        return None, "cool", cool_until
    return max(curve(cfg.core_points, core), curve(cfg.mem_points, mem)), None, cool_until


def read_mem(path, max_age_s, now):
    """The GDDR6X junction in C, or None if the file is missing, unreadable or stale."""
    try:
        if now - os.stat(path).st_mtime > max_age_s:
            return None
        with open(path) as fh:
            return int(fh.read().strip())
    except (OSError, ValueError):
        return None


def foreign_running(pattern):
    """True if another process's command line contains pattern."""
    me = os.getpid()
    for pid in os.listdir("/proc"):
        if not pid.isdigit() or int(pid) == me:
            continue
        try:
            with open(f"/proc/{pid}/cmdline", "rb") as fh:
                if pattern.encode() in fh.read():
                    return True
        except OSError:
            pass
    return False


def busy(handle):
    count = 0
    for fn in (N.nvmlDeviceGetComputeRunningProcesses, N.nvmlDeviceGetGraphicsRunningProcesses):
        try:
            count += len(fn(handle))
        except N.NVMLError:
            pass
    return count > 0


def log(level, message):
    # systemd reads the <N> prefix as the syslog priority (SyslogLevelPrefix).
    print(f"<{level}>{message}", flush=True)


def release(handle, fans):
    for fan in range(fans):
        N.nvmlDeviceSetDefaultFanSpeed_v2(handle, fan)


def driver_has_any(handle, fans):
    return any(
        N.nvmlDeviceGetFanControlPolicy_v2(handle, fan) == N.NVML_FAN_POLICY_TEMPERATURE_CONTINOUS_SW
        for fan in range(fans)
    )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--uuid", required=True)
    ap.add_argument("--release", action="store_true", help="give the fans to the driver and exit")
    ap.add_argument("--core-points", default="60:50,68:58,74:68")
    ap.add_argument("--mem-points", default="80:55,86:72")
    ap.add_argument("--core-auto", type=int, default=78)
    ap.add_argument("--mem-auto", type=int, default=90)
    ap.add_argument("--cool-s", type=float, default=600)
    ap.add_argument("--mem-file", default="/run/vram-temp/rtx3090")
    ap.add_argument("--mem-max-age-s", type=float, default=60)
    ap.add_argument("--yield-to", default="fancurve.py")
    ap.add_argument("--rest-below", type=int, default=0,
                    help="leave the fans to the driver below this core temperature")
    ap.add_argument("--interval-s", type=float, default=2)
    a = ap.parse_args()

    N.nvmlInit()
    handle = N.nvmlDeviceGetHandleByUUID(a.uuid)
    fans = N.nvmlDeviceGetNumFans(handle)

    if a.release:
        if not foreign_running(a.yield_to):
            release(handle, fans)
        return

    cfg = Config(
        core_points=parse_points(a.core_points),
        mem_points=parse_points(a.mem_points),
        core_auto=a.core_auto,
        mem_auto=a.mem_auto,
        cool_s=a.cool_s,
        mem_max_age_s=a.mem_max_age_s,
        rest_below=a.rest_below,
    )
    low, high = N.nvmlDeviceGetMinMaxFanSpeed(handle)
    for _, speed in cfg.core_points + cfg.mem_points:
        if not low <= speed <= high:
            sys.exit(f"refused: a curve point of {speed} % is outside the card's {low}-{high} %")

    # Start from the driver's curve, whatever an earlier run left behind.
    if not foreign_running(a.yield_to):
        release(handle, fans)
    held = None  # the percent the curve holds, or None while the driver has the fans
    driver_why = None

    def stop(*_):
        if held is not None:
            release(handle, fans)
        log(6, "stopped; fans to the driver")
        sys.exit(0)

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    log(6, f"started: core {cfg.core_points}, GDDR6X {cfg.mem_points}, driver at core >= "
           f"{cfg.core_auto} C or GDDR6X >= {cfg.mem_auto} C or thermal slowdown, for {cfg.cool_s:.0f} s")
    cool_until = 0.0
    last_status = 0.0
    try:
        while True:
            now = time.time()
            core = N.nvmlDeviceGetTemperature(handle, N.NVML_TEMPERATURE_GPU)
            reasons = N.nvmlDeviceGetCurrentClocksEventReasons(handle)
            mem = read_mem(a.mem_file, cfg.mem_max_age_s, now)
            foreign = foreign_running(a.yield_to)
            speed, why, cool_until = step(
                cfg, core, mem, reasons, busy(handle), foreign, now, cool_until, held is not None
            )

            if speed is None:
                # Never touch the fans while a hand-started copy owns them.
                if held is not None and not foreign:
                    release(handle, fans)
                if why != driver_why:
                    hot = why.startswith(("core", "GDDR6X", "thermal"))
                    log(4 if hot or why.startswith("no fresh") else 6, f"fans to the driver: {why}")
                    driver_why = why
                held = None
            else:
                if held is not None and driver_has_any(handle, fans):
                    log(5, "fans were handed back to the driver by something else; taking them again")
                    held = None
                if held is None or abs(speed - held) >= 2:
                    for fan in range(fans):
                        N.nvmlDeviceSetFanSpeed_v2(handle, fan, speed)
                    held = speed
                driver_why = None
                if now - last_status >= STATUS_EVERY_S:
                    power = N.nvmlDeviceGetPowerUsage(handle) / 1000
                    log(6, f"core {core} C, GDDR6X {mem} C, fan {speed} %, {power:.0f} W, reasons 0x{reasons:x}")
                    last_status = now
            time.sleep(a.interval_s)
    except Exception:
        if held is not None:
            release(handle, fans)
        raise


if __name__ == "__main__":
    main()
