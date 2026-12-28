# /// script
# requires-python = ">=3.11,<3.14"
# dependencies = ["mitsuba==3.10.0", "numpy"]
# ///
"""Run with `uv run tests/reference.py build/fixture` after tests/sun.gd."""
import sys
from pathlib import Path

import mitsuba as mi
import numpy as np

mi.set_variant("scalar_rgb")


def compare(folder):
    with (folder / "sun.bin").open("rb") as f:
        fixture = int(np.fromfile(f, "<u4", 1)[0])
        if fixture:
            offsets = np.fromfile(f, "<u4", 4).reshape(2, 2).astype(int)
        count, w, h = map(int, np.fromfile(f, "<u4", 3))
        direction = np.fromfile(f, "<f4", 3)
        energy = np.fromfile(f, "<f4", 3)
        positions = np.fromfile(f, "<f4", count * 3).reshape(-1, 3)
        receivers = np.fromfile(f, "<f4", w*h*6).reshape(-1, 6)
        actual = np.fromfile(f, "<f4").reshape(w*h, 3)

    # Two instances of one plane. The second is rotated under a mirrored,
    # nonuniformly scaled parent. Verify both world positions and normals.
    if fixture:
        z, x = (np.indices((128, 128)) + 0.5) / 32 - 2
        plane = np.zeros((128, 128, 6))
        plane[..., 0], plane[..., 2], plane[..., 4] = x, z, 1
        final = np.array(mi.Bitmap(str(folder / "sun.exr")))
        for i, (left, top) in enumerate(offsets):
            if i == 1:
                plane[..., 0] = 6 - x / np.sqrt(2)
                plane[..., 1] = 2 + x * np.sqrt(2)
                plane[..., 2] = z / 2
                plane[..., 3:] = np.array([2, 1, 0]) / np.sqrt(5)
            tile = np.s_[top:top+128, left:left+128]
            np.testing.assert_allclose(receivers.reshape(h, w, 6)[tile], plane, atol=1e-6)
            np.testing.assert_allclose(final[tile], actual.reshape(h, w, 3)[tile], atol=1e-5)

    faces = np.arange(count, dtype=np.uint32).reshape(-1, 3)
    mesh = mi.Mesh("occluders", faces, positions, np.empty((0, 3), 'f'), np.empty((0, 2), 'f'))
    scene = mi.load_dict({"type": "scene", "geometry": mesh, "sun": {
        "type": "directional", "direction": (-direction).tolist(),
        "irradiance": {"type": "rgb", "value": energy.tolist()},
    }})
    # A delta sun has the same sample everywhere. Trace visibility separately
    # to match the GPU's scale-dependent origin offset.
    ds, weight = scene.emitters()[0].sample_direction(mi.Interaction3f(), mi.Point2f(0))
    normals = receivers[:, 3:]
    facing = normals @ np.array(ds.d)
    expected = np.zeros_like(actual)
    shadowed = 0
    p = receivers[:, :3]
    delta = (256 * normals).astype(np.int32)
    stepped = (p.view(np.int32) + np.where(p < 0, -delta, delta)).view(np.float32)
    origins = np.where(np.abs(p) < 1 / 32, p + normals / 65536, stepped)
    # Mitsuba has no minimum t. Advance only if the closest intersection
    # falls inside the GPU's one-ULP exclusion interval.
    minimum = np.max(np.abs(origins), axis=1) * np.finfo('f').eps
    for i in np.flatnonzero(facing > 0):
        origin = origins[i]
        ray = mi.Ray3f(mi.Point3f(origin), ds.d)
        distance = scene.ray_intersect_preliminary(ray).t
        if distance < minimum[i]:
            ray.o = mi.Point3f(origin + minimum[i] * np.array(ds.d))
            distance = scene.ray_intersect_preliminary(ray).t
        if np.isfinite(distance):
            shadowed += 1
        else:
            expected[i] = np.array(weight) * facing[i]
    mi.Bitmap(expected.reshape(h, w, 3)).write(str(folder / "mitsuba.exr"))
    error = np.abs(actual - expected)
    lit = np.count_nonzero(expected[:, 0])
    print(f"{folder}: {lit} lit, {shadowed} shadowed; max RGB error {error.max():.7g}, "
          f"{np.count_nonzero(error.max(axis=1) > 1e-5)} mismatched texels")
    assert lit and shadowed
    np.testing.assert_allclose(actual, expected, rtol=0, atol=1e-5)


if __name__ == "__main__":
    for arg in sys.argv[1:]:
        compare(Path(arg))
