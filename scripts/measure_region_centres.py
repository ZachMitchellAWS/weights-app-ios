#!/usr/bin/env python3
"""
Measure where a muscle region sits on the bull figure, for framing a viewport on it.

Prints, per region, the mean position of its vertices on ONE side of the body (x > 0) — the
numbers `MuscleGap.centre` and `MuscleViewport` use. One side matters: paired muscles have their
true centroid on the midline between them, and a viewport aimed there frames the gap.

Reads the package's own mesh (`part0.bin`) and region order (`groups.json`), so re-run it if the
sculpt is ever replaced rather than trusting old numbers.

    python3 scripts/measure_region_centres.py                 # every region
    python3 scripts/measure_region_centres.py gluteMax midTraps
"""
import json
import struct
import sys
from pathlib import Path

RES = (Path(__file__).resolve().parent.parent
       / "Packages/BullMuscleMap/Sources/BullMuscleMap/Resources")


def main(wanted):
    groups = json.loads((RES / "groups.json").read_text())
    data = (RES / "part0.bin").read_bytes()
    count, n_indices = struct.unpack_from("<II", data, 0)
    pos_off = 8
    # Layout (see `Part.init` in MuscleMap.swift): positions, normals, gray, indices, regions, edges.
    regions_off = 8 + count * 12 + count * 12 + count + n_indices * 4
    positions = struct.unpack_from(f"<{count * 3}f", data, pos_off)
    regions = data[regions_off:regions_off + count]

    sums = {}
    for v in range(count):
        r = regions[v]
        if r == 0:
            continue
        x, y = positions[v * 3], positions[v * 3 + 1]
        if x <= 0:
            continue
        s = sums.setdefault(r, [0.0, 0.0, 0])
        s[0] += x; s[1] += y; s[2] += 1

    for i, g in enumerate(groups, start=1):
        if wanted and g["id"] not in wanted:
            continue
        if i not in sums:
            print(f"{g['id']:<18} (no vertices on +x side)")
            continue
        sx, sy, n = sums[i]
        print(f"{g['id']:<18} x={sx / n:.3f}  y={sy / n:.3f}   ({n} verts, faces {g['angle']}°)")


if __name__ == "__main__":
    main(set(sys.argv[1:]))
