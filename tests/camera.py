# /// script
# requires-python = ">=3.11,<3.14"
# dependencies = ["mitsuba==3.10.0", "numpy"]
# ///
"""Compare 0–5-bounce HDR camera renders against independent Mitsuba paths."""
from pathlib import Path
import sys

import mitsuba as mi
import numpy as np

mi.set_variant("llvm_ad_rgb")
from godot_bsdf import GodotMaterialBSDF, GodotNormalBSDF
REFERENCE_SPP = 512  # HDR-map scenes use 1024 to resolve the bright disk.
path = Path(sys.argv[1])
with path.open("rb") as f:
    width, height, vertices_bytes, tris_bytes, material_bytes, depth_count, texture_count = np.fromfile(f, "<u4", 7)
    assert depth_count == 6
    vertices = np.fromfile(f, "<f4", vertices_bytes // 4).reshape(-1, 4, 4)
    tris = np.fromfile(f, "<u4", tris_bytes // 4).reshape(-1, 4)
    materials = np.fromfile(f, "<f4", material_bytes // 4).reshape(-1, 20)
    source_images = []
    for _ in range(int(texture_count)):
        tex_width, tex_height, flags = np.fromfile(f, "<u4", 3)
        pixels = np.fromfile(f, "u1", int(tex_width) * int(tex_height) * 4).reshape(int(tex_height), int(tex_width), 4)
        source_images.append((pixels, int(flags)))
    camera = np.fromfile(f, "<f4", 13)
    environment_kind = int(np.fromfile(f, "<u4", 1)[0])
    environment_mode = environment_kind != 0
    reference_spp = 1024 if environment_kind == 1 else REFERENCE_SPP
    actual = np.fromfile(f, "<f4").reshape(int(depth_count), int(height), int(width), 3)

eye, target = camera[:3].tolist(), camera[3:6].tolist()
fov = float(camera[6])
sun_irradiance = camera[10:13].tolist()
scene_spec = {
    "type": "scene",
    "sun": {"type": "directional", "direction": (-camera[7:10]).tolist(),
            "irradiance": {"type": "rgb", "value": sun_irradiance}},
    "integrator": {"type": "path", "max_depth": 2},
    "sensor": {
        "type": "perspective", "fov": fov, "fov_axis": "y",
        "to_world": mi.ScalarTransform4f.look_at(origin=eye, target=target, up=[0, 1, 0]),
        "film": {"type": "hdrfilm", "width": int(width), "height": int(height),
                 "pixel_format": "rgb", "component_format": "float32", "rfilter": {"type": "box"}},
        "sampler": {"type": "independent", "sample_count": reference_spp},
    },
}
if environment_kind == 1:
    scene_spec["environment"] = {
        "type": "envmap", "filename": str(path.parent.parent.parent / "tests/fixtures/qwantani_1k.exr")
    }
elif environment_kind == 2:
    scene_spec["environment"] = {
        "type": "constant", "radiance": {"type": "rgb", "value": [0.04, 0.07, 0.10]}
    }

# Use the uploaded geometry, material settings, and source images. Convert
# sRGB before filtering as GPU texture descriptors do; Mitsuba owns the rays.
def image_texture(pixels, flags):
    srgb, repeat, linear = (bool(flags & (1 << i)) for i in range(3))
    values = pixels.astype(np.float32) / 255
    if srgb:
        values[:, :, :3] = np.where(values[:, :, :3] <= 0.04045, values[:, :, :3] / 12.92,
                                      ((values[:, :, :3] + 0.055) / 1.055) ** 2.4)
    return mi.load_dict({
        "type": "bitmap", "bitmap": mi.Bitmap(values), "raw": True,
        "filter_type": "bilinear" if linear else "nearest",
        "wrap_mode": "repeat" if repeat else "clamp",
    })


textures = [image_texture(pixels, flags) for pixels, flags in source_images]
material_ids = tris[:, 3] & ~(np.uint32(1) << np.uint32(31))
for material_id in np.unique(material_ids):
    group = tris[material_ids == material_id, :3]
    faces = group[:, [0, 2, 1]].copy()  # Godot and Mitsuba have opposite front winding.
    mesh = mi.Mesh(f"material_{material_id}", faces,
                   vertices[:, 0, :3].copy(), vertices[:, 2, :3].copy(),
                   vertices[:, 1, :2].copy())
    factor = materials[material_id]
    assert (np.isclose(factor[4], 0) or np.isclose(factor[4], 1)) and np.isclose(factor[5], 1)
    assert np.isclose(factor[7], 0.5)
    modes = tuple(map(int, factor.view('<u4')[18:20]))
    assert modes in [(0, 0), (1, 2)] # Default Burley/GGX or built-in Lambert/specular disabled.
    slots = factor.view('<u4')[8:12].astype(int)
    channels = factor.view('<u4')[16:18].astype(int)
    assert all(channels[i] < 3 for i in range(2) if slots[i + 1])
    bsdf = GodotMaterialBSDF(factor[:3], factor[4], factor[5], factor[7],
                             factor.view('<u4')[18], factor.view('<u4')[19],
                             [textures[slot - 1] if slot else None for slot in slots[:3]],
                             factor[12:16].tolist(), channels)
    if slots[3]:
        mesh.add_attribute("vertex_godot_tangent", mi.TensorXf(vertices[:, 3, :3].copy()))
        mesh.add_attribute("vertex_godot_sign", mi.TensorXf(vertices[:, 3, 3:4].copy()))
        bsdf = GodotNormalBSDF(bsdf, textures[slots[3] - 1], factor[6], factor[12:16].tolist())
    mesh.set_bsdf(bsdf)
    scene_spec[f"mesh_{material_id}"] = mesh

previous_gpu_mean = 0.0
previous_reference_mean = 0.0
for depth in range(int(depth_count)):
    # Mitsuba counts the camera surface and emitter in addition to bounces.
    scene_spec["integrator"] = {"type": "path", "max_depth": depth + 2}
    rendered = mi.render(mi.load_dict(scene_spec), spp=reference_spp)
    mi.util.write_bitmap(str(path.with_name(path.stem + f"_{depth}_mitsuba.exr")), rendered)
    reference = np.asarray(rendered, dtype=np.float32)
    assert reference.shape == actual[depth].shape
    assert np.isfinite(reference).all() and np.isfinite(actual[depth]).all()

    # Compare complete HDR frames, including silhouettes and black background.
    error = np.max(np.abs(actual[depth] - reference), axis=2)
    mae = np.mean(error)
    rmse = np.sqrt(np.mean((actual[depth] - reference) ** 2))
    foreground = (actual[depth].max(axis=2) > 0.001) & (reference.max(axis=2) > 0.001)
    interior = foreground.copy()
    for dy, dx in [(0, 1), (0, -1), (1, 0), (-1, 0)]:
        interior &= np.roll(foreground, (dy, dx), axis=(0, 1))
    interior[:, :2] = interior[:, -2:] = False
    interior[:2, :] = interior[-2:, :] = False
    assert interior.sum() > width * height // 8
    p99 = np.quantile(error[interior], 0.99)
    print(f"{depth} bounces, {width}x{height}: MAE {mae:.5g}, RMSE {rmse:.5g}, "
          f"p99 interior RGB error {p99:.5g}")
    gpu_mean = actual[depth].mean()
    reference_mean = reference.mean()
    if depth > 0:
        assert gpu_mean > previous_gpu_mean + (0.0001 if depth <= 2 else 0.00001)
        assert reference_mean > previous_reference_mean + (0.0001 if depth <= 2 else 0.00001)
    previous_gpu_mean = gpu_mean
    previous_reference_mean = reference_mean
    max_mae, max_rmse, max_p99 = (0.022, 0.028, 0.12) if environment_kind == 1 else \
        (0.009, 0.012, 0.06) if environment_kind == 2 else [
        (0.0003, 0.0008, 0.003), (0.002, 0.004, 0.012), (0.0022, 0.003, 0.016),
        (0.0023, 0.0030, 0.018), (0.0025, 0.0033, 0.019), (0.0028, 0.0036, 0.020)
    ][depth]
    assert mae < max_mae and rmse < max_rmse and p99 < max_p99
    # Interior wall rectangles avoid the silhouette and block-shadow edges.
    # Compare both the regional means (bias) and per-pixel errors (noise).
    for name, region in {
        "red_wall": (slice(216, 396), slice(280, 380)),
        "green_wall": (slice(216, 396), slice(900, 1000)),
        "textured_back_wall": (slice(210, 275), slice(530, 650)),
        "normal_mapped_block": (slice(320, 425), slice(705, 760)),
    }.items():
        if environment_mode:
            sy, sx = region
            region = (slice(sy.start // 4, sy.stop // 4), slice(sx.start // 4, sx.stop // 4))
        gpu_region = actual[depth][region]
        reference_region = reference[region]
        gpu_mean = gpu_region.mean(axis=(0, 1))
        reference_mean = reference_region.mean(axis=(0, 1))
        region_mae = np.abs(gpu_region - reference_region).mean(axis=(0, 1))
        print(f"  {name} mean RGB: Godot {gpu_mean.round(6)}, "
              f"Mitsuba {reference_mean.round(6)}; pixel MAE {region_mae.round(6)}")
        assert np.max(np.abs(gpu_mean - reference_mean)) < (0.01 if environment_mode else 0.001)
        if depth > 0 and name == "green_wall":
            assert gpu_mean[1] > 0.01 # Bounce light reaches the shadowed wall.
