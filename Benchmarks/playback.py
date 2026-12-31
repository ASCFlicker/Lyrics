"""Compare what two optimized macOS builds cost while DemoSong plays: CPU time, instructions, cycles and energy.

CPU time depends on which cores a light load lands on and how fast they run. Instructions hardly do.
"""

import argparse
import ctypes
import pathlib
import statistics
import subprocess
import tempfile
import time


libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
libsystem = ctypes.CDLL("/usr/lib/libSystem.dylib")
INSTRUCTIONS, CYCLES, ENERGY = 29, 30, 40
timebase = (ctypes.c_uint32 * 2)()
libsystem.mach_timebase_info(timebase)


def sample(process):
    if process.poll() is not None:
        raise RuntimeError(f"Lyrics exited early ({process.returncode})")
    # rusage_info_v6 from <sys/resource.h>: a 16-byte UUID, then 64-bit fields.
    info = (ctypes.c_uint64 * 128)()
    if libproc.proc_pid_rusage(process.pid, 6, info) != 0:
        raise RuntimeError("proc_pid_rusage failed")
    field = info[2:]
    nanoseconds = (field[0] + field[1]) * timebase[0] / timebase[1]
    return {"at": time.monotonic(), "seconds": nanoseconds / 1e9, "MiB": field[7] / 2**20,
            "instructions": field[INSTRUCTIONS], "cycles": field[CYCLES], "nanojoules": field[ENERGY]}


def measure(app, wash=False, visibility=None, exercise=False):
    executable = app / "Contents/MacOS/Lyrics"
    # A normal Release build ignores -DemoSong and could contact Spotify.
    if b"DemoSong0000000000000" not in executable.read_bytes():
        raise ValueError("Build the demo with SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG")
    if wash and not visibility:
        visibility = "visible"
    args = [executable, "-DemoSong"] + (["-DemoWash"] if wash else []) + (["-ExerciseRenderer"] if exercise else [])
    if visibility == "visible":
        args.append("-OnTop")
    with tempfile.TemporaryFile() as log:
        process = subprocess.Popen(args, stderr=log if visibility else None)
        try:
            time.sleep(8)  # Skip launch, the intro dots and the first line transition.
            before = sample(process)
            time.sleep(21)  # Six 3.5-second lines, well before the instrumental break.
            after = sample(process)
        finally:
            if process.poll() is None:
                process.terminate()
            process.wait(timeout=10)
        if visibility:
            log.seek(0)
            # Each is followed by the position and the line.
            markers = [line.split()[0] for line in log.read().splitlines() if line.startswith(b"demo-")]
            visible = markers.count(b"demo-visible")
            hidden = markers.count(b"demo-hidden")
            expected = visible if visibility == "visible" else hidden
            if expected < 20 or expected != visible + hidden:
                raise RuntimeError(f"Expected a {visibility} demo. Got {visible} visible and "
                                   f"{hidden} hidden ticks. Use build-playback.sh and keep visibility stable.")
    elapsed = after["at"] - before["at"]
    rate = {key: (after[key] - before[key]) / elapsed for key in ("seconds", "instructions", "cycles", "nanojoules")}
    if rate["seconds"] <= 0:
        raise RuntimeError("No CPU activity. Check that the demo launched and is visible.")
    result = {"% of a core": 100 * rate["seconds"], "M instructions/s": rate["instructions"] / 1e6,
              "M cycles/s": rate["cycles"] / 1e6, "mW": rate["nanojoules"] / 1e6, "MiB": after["MiB"]}
    state = "rendering out of sight" if exercise else visibility or "unchecked"
    print(f"{app} ({state}, {'wash' if wash else 'mesh'}): {describe(result)}", flush=True)
    return result


def describe(result):
    return ", ".join(f"{value:.2f} {unit}" for unit, value in result.items())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apps", type=pathlib.Path, nargs="+")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--wash", action="store_true", help="Use a static cover color in instrumented builds")
    parser.add_argument("--visibility", choices=["visible", "hidden"],
                        help="Require this window state throughout the sample using build-playback.sh")
    parser.add_argument("--exercise", action="store_true",
                        help="Do all the work of a window in sight, even out of sight, in build-playback.sh builds")
    args = parser.parse_args()
    results = {app: [] for app in args.apps}
    for trial in range(args.runs):
        for app in args.apps[::1 if trial % 2 == 0 else -1]:
            results[app].append(measure(app, args.wash, args.visibility, args.exercise))
    for app, values in results.items():
        print(f"{app}: median {describe({unit: statistics.median(v[unit] for v in values) for unit in values[0]})}")
