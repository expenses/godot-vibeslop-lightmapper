# /// script
# requires-python = ">=3.11,<3.14"
# dependencies = ["mitsuba==3.10.0", "numpy"]
# ///
"""Compare raw supersampled direct light against Mitsuba (not filtered EXR)."""
import sys
from pathlib import Path
import mitsuba as mi
import numpy as np

mi.set_variant("scalar_rgb")


def offset_ray(p, n):
    p = np.asarray(p, dtype=np.float32)
    delta = (256 * n).astype(np.int32)
    moved = (p.view(np.int32) + np.where(p < 0, -delta, delta)).view(np.float32)
    return np.where(np.abs(p) < 1/32, p + n / 65536, moved)


def sample_offset(bit):
    jitter = (np.array([0.5, 0.5]) + (bit + 1) * np.array([
        0.7548776662466927, 0.5698402909980532])) % 1
    return (np.array([bit % 8, bit // 8]) + jitter) / 8 - 0.5


def compare(folder):
    with (folder / "sun.bin").open("rb") as f:
        fixture = int(np.fromfile(f, "<u4", 1)[0])
        if fixture:
            np.fromfile(f, "<u4", 4)
        count, w, h = map(int, np.fromfile(f, "<u4", 3))
        direction = np.fromfile(f, "<f4", 3)
        energy = np.fromfile(f, "<f4", 3)
        faces = np.fromfile(f, "<f4", count*3).reshape(-1, 3)
        vertices_bytes, indices_bytes = map(int, np.fromfile(f, "<u4", 2))
        masks = np.fromfile(f, "<u8", w*h)
        ids = np.fromfile(f, "<u4", w*h*64).reshape(-1, 64)
        vertices = np.fromfile(f, "<f4", vertices_bytes // 4).reshape(-1, 4, 4)
        triangles = np.fromfile(f, "<u4", indices_bytes // 4).reshape(-1, 4)
        actual = np.fromfile(f, "<f4").reshape(-1, 3)
    mesh = mi.Mesh("occluders", np.arange(count, dtype=np.uint32).reshape(-1, 3), faces,
                   np.empty((0, 3), 'f'), np.empty((0, 2), 'f'))
    scene = mi.load_dict({"type": "scene", "geometry": mesh})
    rng = np.random.default_rng(456)
    covered = np.flatnonzero(masks)
    check = rng.choice(covered, min(len(covered), 512), replace=False).tolist()
    # Specifically test the 36 wall-edge texels that previously leaked sunlight.
    if not fixture and w == 358 and h == 362:
        check += (np.arange(76, 112)*w + 113).tolist()
        edge_counts = [int(masks[i]).bit_count() for i in check[-36:]]
        assert edge_counts == [32] * 36, edge_counts
    errors = []
    for pixel in check:
        x, y = pixel % w, pixel // w
        bits = [i for i in range(64) if (int(masks[pixel]) >> i) & 1]
        value = np.zeros(3)
        for bit in bits:
            ia, ib, ic = triangles[ids[pixel, bit] - 1, :3]
            a, b, c = vertices[[ia, ib, ic]]
            e0, e1 = b[1, 2:4] - a[1, 2:4], c[1, 2:4] - a[1, 2:4]
            rel = np.array([x, y]) + sample_offset(bit) - a[1, 2:4]
            area = np.linalg.det(np.stack([e0, e1], axis=1))
            w1 = np.linalg.det(np.stack([rel, e1], axis=1)) / area
            w2 = np.linalg.det(np.stack([e0, rel], axis=1)) / area
            weights = np.array([1 - w1 - w2, w1, w2])
            points = np.stack([a[0, :3], b[0, :3], c[0, :3]])
            vertex_normals = np.stack([a[2, :3], b[2, :3], c[2, :3]])
            pos = weights @ points
            geom = np.cross(points[2] - points[0], points[1] - points[0])
            geom /= np.linalg.norm(geom)
            for i in range(3):
                if np.linalg.norm(vertex_normals[i]) == 0:
                    vertex_normals[i] = geom
            n = weights @ vertex_normals
            n /= np.linalg.norm(n)
            # Same Ray Tracing Gems II shadow-terminator projection as the shader.
            corrected = pos.copy()
            for weight, vertex, normal in zip(weights, points, vertex_normals):
                delta = pos - vertex
                corrected += weight * (delta - min(0, np.dot(delta, normal)) * normal)
            origin = offset_ray(corrected, geom).astype('f')
            cosine = max(0, np.dot(n, direction))
            if cosine:
                ray = mi.Ray3f(mi.Point3f(origin), mi.Vector3f(direction))
                hit = scene.ray_intersect_preliminary(ray).t
                minimum = np.max(np.abs(origin)) * np.finfo('f').eps
                if hit < minimum:
                    ray.o = mi.Point3f(origin + minimum * direction)
                    hit = scene.ray_intersect_preliminary(ray).t
                if not np.isfinite(hit):
                    value += energy * cosine
        value /= len(bits)
        errors.append(np.max(abs(value - actual[pixel])))
    print(f"{folder}: {len(check)} texels; max RGB error {max(errors):.5g}; "
          f">0.01: {sum(e > 0.01 for e in errors)}")
    assert max(errors) < 0.01


if __name__ == "__main__":
    for path in sys.argv[1:]:
        compare(Path(path))
