"""Mitsuba BSDF for the supported opaque Godot StandardMaterial3D modes.

Only the material evaluation and importance-sampling PDF live here. Mitsuba
still traces camera/shadow rays, samples the sun, and integrates the paths.
Direct-light lobes follow Godot's scene_forward_lights_inc.glsl.
"""
import drjit as dr
import mitsuba as mi
import numpy as np


class GodotMaterialBSDF(mi.BSDF):
    def __init__(self, base, metallic, roughness, specular, diffuse_mode, specular_mode,
                 textures, uv_transform, channels):
        super().__init__(mi.Properties())
        self.base = mi.Color3f(base.tolist())
        self.metallic = float(metallic)
        self.roughness = float(roughness)
        self.specular = float(specular)
        self.diffuse_mode = int(diffuse_mode)
        self.specular_mode = int(specular_mode)
        self.textures = textures
        self.uv_transform = uv_transform
        self.channels = [int(channel) for channel in channels]
        self.m_components = [mi.BSDFFlags.GlossyReflection | mi.BSDFFlags.DiffuseReflection |
                             mi.BSDFFlags.FrontSide]
        self.m_flags = self.m_components[0]

    def eval(self, ctx, si, wo, active=True):
        base = self.base
        metallic = self.metallic
        roughness = self.roughness
        if any(texture is not None for texture in self.textures):
            sampled = si
            if self.uv_transform != [1.0, 1.0, 0.0, 0.0]:
                sampled = mi.SurfaceInteraction3f(si)
                sampled.uv = si.uv * mi.Point2f(*self.uv_transform[:2]) + mi.Vector2f(*self.uv_transform[2:])
            if self.textures[0] is not None:
                base = self.base * self.textures[0].eval_3(sampled)
            if self.textures[1] is not None:
                metallic *= self.textures[1].eval_3(sampled)[self.channels[0]]
            if self.textures[2] is not None:
                roughness *= self.textures[2].eval_3(sampled)[self.channels[1]]
        nv = dr.maximum(si.wi.z, 1e-4)
        nl = dr.maximum(wo.z, 0)
        h = dr.normalize(si.wi + wo)
        lh = dr.clip(dr.dot(wo, h), 0, 1)
        diffuse = base * (1 - metallic)
        if self.diffuse_mode == 0:  # BaseMaterial3D.DIFFUSE_BURLEY
            fd90_minus_1 = 2 * lh * lh * roughness - 0.5
            diffuse *= (1 + fd90_minus_1 * (1 - nv)**5) * (1 + fd90_minus_1 * (1 - nl)**5)
        result = diffuse * (nl / np.pi)
        if self.specular_mode == 0:  # BaseMaterial3D.SPECULAR_SCHLICK_GGX
            alpha_ggx = dr.maximum(roughness, 0.045)**2
            nh = dr.clip(h.z, 0, 1)
            a2 = alpha_ggx * alpha_ggx
            denom = (1 - nh * nh) + nh * nh * a2
            distribution = a2 / (np.pi * denom * denom)
            visibility = 0.5 / dr.maximum(dr.lerp(2 * nl * nv, nl + nv, alpha_ggx), 1e-8)
            f0 = dr.lerp(mi.Color3f(0.16 * self.specular**2), base, metallic)
            f90 = dr.clip(dr.dot(f0, mi.Color3f(16.5)), metallic, 1)
            fresnel = f0 + (f90 - f0) * (1 - lh)**5
            result += fresnel * (nl * distribution * visibility)
        return dr.select(active & (si.wi.z > 0) & (wo.z > 0), result, mi.Color3f(0))

    def pdf(self, ctx, si, wo, active=True):
        return dr.select(active & (si.wi.z > 0) & (wo.z > 0), wo.z / np.pi, mi.Float(0))

    def sample(self, ctx, si, sample1, sample2, active=True):
        bs = mi.BSDFSample3f()
        bs.wo = mi.warp.square_to_cosine_hemisphere(sample2)
        bs.pdf = self.pdf(ctx, si, bs.wo, active)
        bs.eta = 1
        bs.sampled_component = 0
        bs.sampled_type = (mi.BSDFFlags.GlossyReflection if self.specular_mode == 0
                           else mi.BSDFFlags.DiffuseReflection)
        return bs, self.eval(ctx, si, bs.wo, active) / dr.maximum(bs.pdf, 1e-8)

    def to_string(self):
        return "GodotMaterialBSDF"


class GodotNormalBSDF(mi.BSDF):
    """Apply the source mesh's interpolated Godot tangents to a normal map."""

    def __init__(self, nested, normalmap, scale, uv_transform):
        super().__init__(mi.Properties())
        self.nested = nested
        self.normalmap = normalmap
        self.scale = float(scale)
        self.uv_transform = uv_transform
        self.m_components = nested.m_components
        self.m_flags = nested.m_flags

    def _interaction(self, si):
        original_view = si.to_world(si.wi)
        mapped = mi.SurfaceInteraction3f(si)
        mapped.uv = si.uv * mi.Point2f(*self.uv_transform[:2]) + mi.Vector2f(*self.uv_transform[2:])
        local_normal = self.normalmap.eval_3(mapped) * 2 - 1
        local_normal.x *= self.scale
        local_normal.y *= self.scale
        n = si.sh_frame.n
        tangent = si.shape.eval_attribute_3("vertex_godot_tangent", si)
        tangent = dr.normalize(tangent - n * dr.dot(tangent, n))
        sign = si.shape.eval_attribute_1("vertex_godot_sign", si)
        bitangent = dr.cross(n, tangent) * dr.select(sign < 0, -1, 1)
        normal = dr.normalize(tangent * local_normal.x + bitangent * local_normal.y + n * local_normal.z)
        mapped.sh_frame = mi.Frame3f(normal)
        mapped.wi = mapped.to_local(original_view)
        return mapped

    def eval(self, ctx, si, wo, active=True):
        world_wo = si.to_world(wo)
        mapped = self._interaction(si)
        return self.nested.eval(ctx, mapped, mapped.to_local(world_wo), active)

    def pdf(self, ctx, si, wo, active=True):
        world_wo = si.to_world(wo)
        mapped = self._interaction(si)
        return self.nested.pdf(ctx, mapped, mapped.to_local(world_wo), active)

    def sample(self, ctx, si, sample1, sample2, active=True):
        mapped = self._interaction(si)
        bs, weight = self.nested.sample(ctx, mapped, sample1, sample2, active)
        bs.wo = si.to_local(mapped.to_world(bs.wo))
        return bs, weight

    def to_string(self):
        return "GodotNormalBSDF"
