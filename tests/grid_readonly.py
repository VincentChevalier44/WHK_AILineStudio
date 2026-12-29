"""Independent, read-only spatial grid check for the installed V7 corpus.

Usage: python -B tests/grid_readonly.py <content/tracks> (NumPy and SciPy).
The nearest-neighbour search uses double precision. Compare distances after
each native-format float32 rounding, independently of the app's kd-tree.
Do not require an arbitrary order for ties. Verify separate byte tests in Lua.
"""
from collections import Counter
import hashlib
from pathlib import Path
import struct
import sys
import time

import numpy as np
from scipy.spatial import cKDTree


def lengths(points, ids, centers):
    delta = points[ids] - centers[:, None, :]
    return np.sqrt(np.square(delta[:, :, 0]) + np.square(delta[:, :, 1]))


def expected_lengths(tree, points, centers, k):
    n = len(points)
    search = min(n, k + 1)
    pending = np.arange(len(centers))
    out = np.empty((len(centers), k), np.float32)
    while len(pending):
        c = centers[pending]
        dist, ids = tree.query(c, k=search)
        top = np.sort(lengths(points, ids, c), axis=1)[:, :k]
        out[pending] = top
        if search == n:
            break
        # The next unseen point cannot round below this result once the
        # gap exceeds all accumulated roundoffs of float32 operations.
        pending = pending[dist[:, -1] <= top[:, -1].astype(np.float64) * 1.000001 + 1e-10]
        search = min(n, search * 2)
    return out


def nested(points, cells, nx, nz, step, origin):
    k = cells.shape[2] - 1
    tree = cKDTree(points)
    wrong = duplicates = 0
    worst = 0
    batch = max(1, 20000 // nz)
    for start in range(0, nx, batch):
        stop = min(start + batch, nx)
        ids = cells[start:stop, :, 1:].reshape(-1, k)
        assert np.all(cells[start:stop, :, 0] == k)
        assert ids.min() >= 0 and ids.max() < len(points)
        ordered = np.sort(ids, axis=1)
        duplicates += np.count_nonzero(np.any(np.diff(ordered, axis=1) == 0, axis=1))
        xs = np.repeat(np.arange(start, stop), nz)
        zs = np.tile(np.arange(nz), stop - start)
        centers = np.column_stack((xs, zs)).astype(np.float32) * step + origin + step / 2
        if centers.dtype != np.float32:
            raise ValueError("float32 required")
        d = lengths(points, ids, centers)
        expected = expected_lengths(tree, points, centers, k)
        wrong += np.count_nonzero(np.any(d != expected, axis=1))
        worst = max(worst, float(np.max(np.abs(d - expected))))
    return wrong, duplicates, worst


def inspect(data, cache):
    if len(data) < 16:
        return
    version, n = struct.unpack_from("<ii", data)
    if version != 7 or n < 2:
        return
    offset = 24 + n * 92
    if offset + 40 > len(data) or struct.unpack_from("<i", data, offset - 4)[0] != 1:
        return
    # Positions and grid bytes are identical in many original backups.
    raw = memoryview(data)[offset:]
    points = np.ndarray((n, 3), "<f4", buffer=data, offset=16, strides=(20, 4))
    points = np.ascontiguousarray(points[:, (0, 2)])
    h = hashlib.sha256(points)
    h.update(raw)
    key = h.digest()
    if key in cache:
        return cache[key]
    ax, ay, az, bx, by, bz, k, step, nx, nz = struct.unpack_from("<6fifii", raw)
    assert np.isfinite([ax, ay, az, bx, by, bz, step]).all()
    assert ax > bx and az > bz and 1 < k <= n and min(nx, nz, step) > 0
    step = np.float32(step)
    hi, lo = np.array([ax, az], np.float32), np.array([bx, bz], np.float32)
    bounds = (np.array_equal(hi, np.maximum(0, points.max(axis=0)) + 350)
              and np.array_equal(lo, points.min(axis=0) - 350)
              and np.array_equal(np.trunc((hi - lo) / step), [nx, nz]))
    count = nx * nz
    if len(raw) != 36 + 4 * nx + (4 + 4 * k) * count:
        # Flat grids do not use the constant-count rule. Only validate structure.
        p = 40
        for _ in range(count):
            size, = struct.unpack_from("<i", raw, p)
            p += 4
            assert 0 <= size <= n
            ids = struct.unpack_from(f"<{size}i", raw, p)
            assert all(0 <= i < n for i in ids)
            p += 4 * size
        assert p == len(raw)
        result = ("flat", count, None, 0, 0, 0)
    else:
        columns = np.frombuffer(raw, "<i4", offset=36).reshape(nx, -1)
        assert np.all(columns[:, 0] == nz)
        cells = columns[:, 1:].reshape(nx, nz, k + 1)
        result = ("nested", count, bounds, *nested(points, cells, nx, nz, step, lo))
    cache[key] = result
    return result


def main(root):
    totals, cache = Counter(), {}
    start = time.monotonic()
    files = sorted(root.rglob("*.ai"), key=lambda p: p.stat().st_size, reverse=True)
    for path in files:
        if path.is_symlink() or not path.is_file():
            continue
        result = inspect(path.read_bytes(), cache)
        if result is None:
            continue
        kind, count, bounds, wrong, dup, worst = result
        totals[kind] += 1
        totals[kind + "_cells"] += count
        totals["bad_bounds"] += int(bounds is False)
        totals["wrong_distances"] += int(wrong > 0)
        totals["wrong_cells"] += wrong
        totals["duplicates"] += dup
        totals["unexpected"] += int(bounds is False or wrong > 0 or dup > 0)
        if wrong or dup or bounds is False:
            print("REVIEW", path.relative_to(root), *result, sep="\t", flush=True)
        if (totals["nested"] + totals["flat"]) % 25 == 0:
            print("samples", len(cache), "unique", totals["nested"], "nested", int(time.monotonic()-start), flush=True)
    print("ALL", dict(totals))
    print("UNIQUE", len(cache), sum(x[1] for x in cache.values()), "cells",
          sum(x[2] is False or x[3] > 0 or x[4] > 0 for x in cache.values()), "review")
    assert totals["nested"] > 0 and totals["duplicates"] == 0


if __name__ == "__main__":
    main(Path(sys.argv[1]))
