# /// script
# requires-python = ">=3.11,<3.14"
# dependencies = ["mitsuba==3.10.0", "numpy"]
# ///
"""Compare receiver mean indirect irradiance against independent Mitsuba area integration."""
import json
from pathlib import Path
import sys

import drjit as dr
import mitsuba as mi
import numpy as np

mi.set_variant("llvm_ad_rgb")

# Independent sampling strategy: uniform area quadrature over the reflector,
# rather than cosine hemisphere sampling from the GPU receiver.
scene = mi.load_dict({
    "type": "scene",
    "wall": {"type": "rectangle", "to_world": mi.ScalarTransform4f([
        [0, 0, -1, 1], [1, 0, 0, 1], [0, -1, 0, 0], [0, 0, 0, 1]])},
    "sun": {"type": "directional", "direction": [0.8, -0.6, 0],
            "irradiance": {"type": "rgb", "value": [1, 1, 1]}},
})
side = 512
i = dr.arange(mi.UInt, side * side)
y = (mi.Float(i // side) + 0.5) * (2 / side)
z = (mi.Float(i % side) + 0.5) * (2 / side) - 1
# Stratify the small floor patch independently of the wall grid.
sampler = mi.load_dict({"type": "independent"})
sampler.seed(42, side * side)
p = sampler.next_2d() * 0.02 - 0.01
origin = mi.Point3f(p.x, 0, p.y)
ray = mi.Ray3f(origin, dr.normalize(mi.Point3f(1, y, z) - origin))
si = scene.ray_intersect(ray)
assert dr.all(si.is_valid())
light, power = scene.sample_emitter_direction(si, sampler.next_2d(), True)
wi = si.wi
# Project wall area to solid angle and include floor cosine.
weight = power * (4 * wi.z * ray.d.y / dr.square(si.t))


def reflected(base, metallic, roughness, hit=si, lambert_only=False):
    # Independent wall-area integration; material evaluation follows Godot's
    # supported StandardMaterial3D modes rather than Mitsuba's Disney BSDF.
    wi, wo = hit.wi, hit.to_local(light.d)
    h = dr.normalize(wi + wo)
    nl = dr.maximum(wo.z, 0)
    nv = dr.maximum(wi.z, 1e-4)
    lh = dr.clip(dr.dot(wo, h), 0, 1)
    diffuse = mi.load_dict({"type": "diffuse", "reflectance": {"type": "rgb", "value": base}})
    lambert = diffuse.eval(mi.BSDFContext(), hit, wo) * (1 - metallic)
    if lambert_only:
        return lambert
    fd90_minus_1 = 2 * lh * lh * roughness - 0.5
    burley = (1 + fd90_minus_1 * (1 - nv)**5) * (1 + fd90_minus_1 * (1 - nl)**5)
    alpha = max(roughness, 0.045)**2
    ggx = mi.MicrofacetDistribution(mi.MicrofacetType.GGX, alpha)
    visibility = 0.5 / dr.maximum(dr.lerp(2 * nl * nv, nl + nv, alpha), 1e-8)
    f0 = mi.Color3f(base) * metallic + (0.16 * 0.5**2) * (1 - metallic)
    f90 = dr.clip(dr.dot(f0, mi.Color3f(16.5)), metallic, 1)
    fresnel = dr.lerp(f0, mi.Color3f(f90), (1 - lh)**5)
    return lambert * burley + fresnel * ggx.eval(h) * visibility * nl


def srgb(rgb):
    return [((c / 255 + 0.055) / 1.055)**2.4 if c > 10 else c / (255 * 12.92) for c in rgb]


cases = {
    "matte": reflected([0.8, 0.2, 0.05], 0, 1),
    "matte_lambert": reflected([0.8, 0.2, 0.05], 0, 1, lambert_only=True),
    "glossy": reflected([0.1, 0.45, 0.7], 0, 0.3),
    "mixed": reflected([0.6, 0.3, 0.1], 0.5, 0.6),
    "metal": reflected([0.9, 0.55, 0.2], 1, 0.35),
    "rough_metal": reflected([0.8, 0.8, 0.8], 1, 0.9),
    "textured": dr.select(si.p.y < 1,
                          reflected(srgb([200, 80, 20]), 0, 180/255),
                          reflected(srgb([50, 180, 240]), 1, 110/255)),
}
# Independent smooth-normal reference: a Mitsuba mesh with interpolated vertex
# normals. The geometry remains a planar wall; only the shading normal varies.
positions = np.array([[1, 0, -1], [1, 2, -1], [1, 0, 1], [1, 2, 1]], dtype=np.float32)
faces = np.array([[0, 2, 1], [2, 3, 1]], dtype=np.uint32)
normals = np.array([[-1, 0.3, 0], [-1, 0.8, 0], [-1, 0.3, 0], [-1, 0.8, 0]], dtype=np.float32)
normals /= np.linalg.norm(normals, axis=1, keepdims=True)
smooth_mesh = mi.Mesh("smooth_wall", faces, positions, normals, np.empty((0, 2), dtype=np.float32))
smooth_scene = mi.load_dict({"type": "scene", "wall": smooth_mesh})
smooth_si = smooth_scene.ray_intersect(ray)
# A handful of rays land exactly on a mesh edge; their contribution is zero.
assert dr.mean(dr.select(smooth_si.is_valid(), mi.Float(1), mi.Float(0))) > 0.999
smooth_weight = power * (4 * ray.d.x * ray.d.y / dr.square(smooth_si.t))
smooth_response = reflected([0.8, 0.2, 0.05], 0, 1, smooth_si)
observed = json.loads(Path(sys.argv[1]).read_text())
errors = []
for name, response in {**cases, "smooth_normals": smooth_response}.items():
    reference_weight = smooth_weight if name == "smooth_normals" else weight
    reference = np.array(dr.mean(reference_weight * response, axis=1)).reshape(3)
    actual = np.array(observed[name])
    error = np.linalg.norm(actual - reference) / np.linalg.norm(reference)
    print(f"{name:12} Mitsuba {reference.round(5)} GPU {actual.round(5)} relative RGB error {error:.2%}")
    errors.append(error)
assert np.all(np.array(errors) < 0.03), errors
