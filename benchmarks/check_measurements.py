"""Check the native benchmark's emitted measurement contract."""
import re
import subprocess

result = subprocess.run(["./bin/anvil_bench"], check=True, text=True,
                        capture_output=True, timeout=120)
print(result.stdout, end="")
rows = {}
for line in result.stdout.splitlines():
    match = re.fullmatch(r"\s*(.+?)\s*:\s*(\d+\.\d+) s \|\s*([\d.]+) (.+)", line)
    if match:
        label, seconds, rate, unit = match.groups()
        assert label not in rows, label
        rows[label] = (float(seconds), float(rate), unit)
required = {
    "Myers O(ND) SES Diff", "Patience Unique-Line Diff",
    "Fresh ODB Loose Object Read", "Warm ODB Cache Read",
    "Topological History Walk", "Varied Ancestor Resolution",
}
assert required <= rows.keys(), f"missing measurement paths: {required - rows.keys()}"
for label in required:
    elapsed, rate, _ = rows[label]
    assert elapsed >= 1.0 and rate > 0, f"{label}: {rows[label]}"
print("Verified six distinct native measurement paths, each timed for at least one second.")
