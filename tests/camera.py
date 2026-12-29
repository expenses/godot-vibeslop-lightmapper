# /// script
# requires-python = ">=3.11,<3.14"
# dependencies = ["mitsuba==3.10.0", "numpy"]
# ///
"""Render the same open-top box in Mitsuba and compare full HDR images."""
from pathlib import Path
import sys

import mitsuba as mi
import numpy as np

mi.set_variant("llvm_ad_rgb")
path = Path(sys.argv[1])
with path.open("rb") as f:
    width, height, vertices_bytes, tris_bytes, material_bytes = np.fromfile(f, "<u4", 5)
    vertices = np.fromfile(f, "<f4", vertices_bytes // 4).reshape(-1, 4, 4)
    tris = np.fromfile(f, "<u4", tris_bytes // 4).reshape(-1, 4)
    materials = np.fromfile(f, "<f4", material_bytes // 4).reshape(-1, 20)
    camera = np.fromfile(f, "<f4", 13)
    direct_actual = np.fromfile(f, "<f4", int(height) * int(width) * 3).reshape(int(height), int(width), 3)
    actual = np.fromfile(f, "<f4").reshape(int(height), int(width), 3)

eye, target = camera[:3].tolist(), camera[3:6].tolist()
fov = float(camera[6])
sun_irradiance = camera[10:13].tolist()


scene_spec = {
    "type": "scene",
    "sun": {"type": "directional", "direction": (-camera[7:10]).tolist(),
            "irradiance": {"type": "rgb", "value": sun_irradiance}},
    # Camera -> first surface -> one secondary surface -> sun.
    "integrator": {"type": "path", "max_depth": 3},
    "sensor": {
        "type": "perspective", "fov": fov, "fov_axis": "y",
        "to_world": mi.ScalarTransform4f.look_at(origin=eye, target=target, up=[0, 1, 0]),
        "film": {"type": "hdrfilm", "width": int(width), "height": int(height),
                 "pixel_format": "rgb", "component_format": "float32", "rfilter": {"type": "box"}},
        "sampler": {"type": "independent", "sample_count": 128},
    },
}

# Use the geometry and material factors actually uploaded to the Godot shader.
# All Cornell materials are rough, nonmetallic dielectrics. Use Mitsuba's
# ideal diffuse BSDF as an independent matte reference; the glTF shader also
# retains its small dielectric Fresnel/specular term.
material_ids = tris[:, 3] & ~(np.uint32(1) << np.uint32(31))
for material_id in np.unique(material_ids):
    group = tris[material_ids == material_id, :3]
    faces = group[:, [0, 2, 1]].copy()  # Godot and Mitsuba use opposite front winding.
    mesh = mi.Mesh(f"material_{material_id}", faces,
                   vertices[:, 0, :3].copy(), vertices[:, 2, :3].copy(),
                   vertices[:, 1, :2].copy())
    factor = materials[material_id]
    assert np.isclose(factor[4], 0) and np.isclose(factor[5], 1)
    mesh.set_bsdf(mi.load_dict({
        "type": "diffuse", "reflectance": {"type": "rgb", "value": factor[:3].tolist()},
    }))
    scene_spec[f"mesh_{material_id}"] = mesh

scene = mi.load_dict(scene_spec)
rendered = mi.render(scene, spp=128)
mi.util.write_bitmap(str(path.with_name(path.stem + "_mitsuba.exr")), rendered)
reference = np.asarray(rendered, dtype=np.float32)
scene_spec["integrator"] = {"type": "path", "max_depth": 2}
direct_reference = np.asarray(mi.render(mi.load_dict(scene_spec), spp=128), dtype=np.float32)
mi.util.write_bitmap(str(path.with_name(path.stem + "_direct_mitsuba.exr")), direct_reference)
direct_mae = np.mean(np.abs(direct_actual - direct_reference))
gpu_indirect = np.mean(actual - direct_actual, axis=(0, 1))
reference_indirect = np.mean(reference - direct_reference, axis=(0, 1))
print(f"Direct-only full-frame MAE {direct_mae:.5g}; "
      f"mean indirect Godot {gpu_indirect}, Mitsuba {reference_indirect}")
assert reference.shape == actual.shape, (reference.shape, actual.shape)
assert np.isfinite(reference).all() and np.isfinite(actual).all()

# Compare all pixels, including silhouettes and the black background. Mitsuba
# antialiases its camera rays while our GPU camera uses one center ray per pixel.
error = np.max(np.abs(actual - reference), axis=2)
mae = np.mean(error)
rmse = np.sqrt(np.mean((actual - reference) ** 2))
foreground = (actual.max(axis=2) > 0.001) & (reference.max(axis=2) > 0.001)
interior = foreground.copy()
for dy, dx in [(0, 1), (0, -1), (1, 0), (-1, 0)]:
    interior &= np.roll(foreground, (dy, dx), axis=(0, 1))
interior[:, :2] = interior[:, -2:] = False
interior[:2, :] = interior[-2:, :] = False
interior_error = error[interior]
print(f"Perspective {width}x{height}: full-frame MAE {mae:.5g}, RMSE {rmse:.5g}; "
      f"{interior.sum()} interior pixels, p99 RGB error {np.quantile(interior_error, 0.99):.5g}")
assert interior.sum() > width * height // 8
# Mitsuba keeps its own sampling and ray origins. The small differences include
# glTF dielectric specular and pixel-edge antialiasing, not reference-side hacks.
assert direct_mae < 0.003
assert np.all(gpu_indirect > 0) and np.all(np.abs(gpu_indirect - reference_indirect) / reference_indirect < 0.08)
assert mae < 0.006 and rmse < 0.012 and np.quantile(interior_error, 0.99) < 0.025
