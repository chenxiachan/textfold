"""Check each zoom stop with two touch paths centered on the visible reading pane."""

import argparse
import re
import subprocess


LEVELS = ("Topic", "Takeaway", "Key", "Brief", "Full")


def selected_level(snapshot):
    selected = [level for level in LEVELS
                if re.search(rf'\[button\] "{level}" \[selected\]', snapshot)]
    if len(selected) != 1:
        raise ValueError("Open the paper in TextFold Native with its reading level controls visible.")
    return selected[0]


def check_direction(device, x, y):
    def command(*args):
        return subprocess.run([device, *args], capture_output=True, text=True, check=True).stdout

    def check(expected):
        actual = selected_level(command("snapshot", "-i"))
        if actual != expected:
            raise ValueError(f"Expected {expected}, got {actual} at ({x}, {y}).")
        print(actual, flush=True)

    if 'Zoom benchmark · 2512.23916' not in command("snapshot", "-i"):
        raise ValueError("Open the dense benchmark paper before running the direction check.")
    command("press", 'role=button text="Topic"')
    check("Topic")
    for scale, expected in [(0.65, ["Topic"]), (1.55, [*LEVELS[1:], "Full"]),
                            (0.65, [*reversed(LEVELS[:-1]), "Topic"])]:
        for level in expected:
            command("gesture", "transform", str(x), str(y), "0", "0", str(scale), "0", "500")
            check(level)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="agent-device executable bound to this device")
    parser.add_argument("x", type=int, help="focal point in screen points")
    parser.add_argument("y", type=int, help="focal point in screen points")
    args = parser.parse_args()
    try:
        check_direction(args.device, args.x, args.y)
    except subprocess.CalledProcessError as error:
        parser.exit(1, error.stderr or error.stdout or str(error))
    except ValueError as error:
        parser.exit(1, f"{error}\n")
