"""Compare process CPU time for two optimized macOS builds with DemoSong enabled."""

import argparse
import pathlib
import statistics
import subprocess
import tempfile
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


def measure(app, wash=False, visibility=None):
    executable = app / "Contents/MacOS/Lyrics"
    # A normal Release build ignores -DemoSong and could contact Spotify.
    if b"DemoSong0000000000000" not in executable.read_bytes():
        raise ValueError("Build the demo with SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG")
    if wash and not visibility:
        visibility = "visible"
    args = [executable, "-DemoSong"] + (["-DemoWash"] if wash else [])
    with tempfile.TemporaryFile() as log:
        process = subprocess.Popen(args, stderr=log if visibility else None)
        try:
            time.sleep(8)  # Skip launch, the intro dots and the first line transition.
            start, initial, _ = sample(process)
            time.sleep(21)  # Six 3.5-second lines, well before the instrumental break.
            end, final, rss = sample(process)
        finally:
            if process.poll() is None:
                process.terminate()
            process.wait(timeout=10)
        if visibility:
            log.seek(0)
            markers = log.read().splitlines()
            visible = markers.count(b"demo-visible")
            hidden = markers.count(b"demo-hidden")
            expected = visible if visibility == "visible" else hidden
            if expected < 20 or expected != visible + hidden:
                raise RuntimeError(f"Expected a {visibility} demo. Got {visible} visible and "
                                   f"{hidden} hidden ticks. Use build-playback.sh and keep visibility stable.")
    if final <= initial:
        raise RuntimeError("No CPU activity. Check that the demo launched and is visible.")
    cpu = 100 * (final - initial) / (end - start)
    print(f"{app} ({visibility or 'unchecked'}, {'wash' if wash else 'mesh'}): "
          f"{final - initial:.2f} CPU s in {end - start:.2f} s, "
          f"{cpu:.2f}% of a core, final RSS {rss:.1f} MiB", flush=True)
    return cpu


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apps", type=pathlib.Path, nargs="+")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--wash", action="store_true", help="Use a static cover color in instrumented builds")
    parser.add_argument("--visibility", choices=["visible", "hidden"],
                        help="Require this window state throughout the sample using build-playback.sh")
    args = parser.parse_args()
    results = {app: [] for app in args.apps}
    for trial in range(args.runs):
        for app in args.apps[::1 if trial % 2 == 0 else -1]:
            results[app].append(measure(app, args.wash, args.visibility))
    for app, values in results.items():
        print(f"{app}: median {statistics.median(values):.2f}% of a core")
