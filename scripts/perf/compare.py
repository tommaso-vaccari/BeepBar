"""Diffs two perf-baseline.sh JSON files. Every metric is a cost: higher is worse."""
import json
import sys

THRESHOLD = 0.15
# A change smaller than this is noise whatever its percentage: idle CPU sits near zero.
FLOORS = {"_cpu_percent": 0.2, "_wakeups_per_s": 1.0, "_mb": 10.0, "_ms": 100.0, "_s": 2.0}


def floor(name):
    return next((value for suffix, value in FLOORS.items() if name.endswith(suffix)), 0.0)


def compare(old, new):
    """Returns (lines, regressed names). Metrics missing on either side are listed, not judged."""
    lines, regressions = [], []
    for name in sorted(set(old) | set(new)):
        before, after = old.get(name), new.get(name)
        if before is None or after is None:
            lines.append(f"  {name:36} {before!s:>10} -> {after!s:>10}  not compared")
            continue
        delta = after - before
        percent = f"{delta / before:+.0%}" if before else "n/a"
        worse = delta > before * THRESHOLD and delta > floor(name)
        if worse:
            regressions.append(name)
        lines.append(f"{'!' if worse else ' '} {name:36} {before:>10.2f} -> {after:>10.2f}  {percent}")
    return lines, regressions


def main(argv):
    if len(argv) != 2:
        print("usage: perf-compare.sh OLD.json NEW.json", file=sys.stderr)
        return 2
    try:
        old, new = (json.load(open(path))["metrics"] for path in argv)
    except (OSError, ValueError, KeyError) as error:
        print(f"can't read a baseline: {error}", file=sys.stderr)
        return 2
    lines, regressions = compare(old, new)
    print("\n".join(lines))
    if regressions:
        print(f"\n{len(regressions)} regression(s) over {THRESHOLD:.0%}: {', '.join(regressions)}")
        return 1
    print("\nno regression over 15%")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
