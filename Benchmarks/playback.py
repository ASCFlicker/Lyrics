"""Compare process CPU time for two optimized macOS builds with DemoSong enabled."""

import argparse
import pathlib
import statistics
import subprocess
import time


def sample(process):
    if process.poll() is not None:
        raise RuntimeError(f"Lyrics exited early ({process.returncode})")
    fields = subprocess.check_output(
        ["ps", "-p", str(process.pid), "-o", "time=,rss="], text=True
    ).split()
    seconds = 0.0
    for component in fields[0].split(":"):
        seconds = 60 * seconds + float(component)
    return time.monotonic(), seconds, int(fields[1]) / 1024


def measure(app):
    executable = app / "Contents/MacOS/Lyrics"
    # A normal Release build ignores -DemoSong and could contact Spotify.
    if b"DemoSong0000000000000" not in executable.read_bytes():
        raise ValueError("Build the demo with SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG")
    process = subprocess.Popen([executable, "-DemoSong"])
    try:
        time.sleep(8)  # Skip launch, the intro dots and the first line transition.
        start, initial, _ = sample(process)
        time.sleep(21)  # Six 3.5-second lines, well before the instrumental break.
        end, final, rss = sample(process)
    finally:
        if process.poll() is None:
            process.terminate()
        process.wait(timeout=10)
    if final <= initial:
        raise RuntimeError("No CPU activity. Check that the demo launched and is visible.")
    cpu = 100 * (final - initial) / (end - start)
    print(f"{app}: {final - initial:.2f} CPU s in {end - start:.2f} s, "
          f"{cpu:.2f}% of a core, final RSS {rss:.1f} MiB", flush=True)
    return cpu


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apps", type=pathlib.Path, nargs="+")
    parser.add_argument("--runs", type=int, default=3)
    args = parser.parse_args()
    results = {app: [] for app in args.apps}
    for trial in range(args.runs):
        for app in args.apps[::1 if trial % 2 == 0 else -1]:
            results[app].append(measure(app))
    for app, values in results.items():
        print(f"{app}: median {statistics.median(values):.2f}% of a core")
