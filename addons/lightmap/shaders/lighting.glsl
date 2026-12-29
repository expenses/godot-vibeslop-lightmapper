// Shared ray-tracing descriptors and lighting for UV baking and camera tests.
layout(location = 0) rayPayloadEXT vec4 hit;
layout(set = 0, binding = 0) uniform accelerationStructureEXT scene;
layout(set = 0, binding = 2, std430) writeonly buffer Lighting { float output_data[]; };
struct PbrMaterial {
    vec4 base;
    vec4 factors; // metallic, roughness, normal scale
    uvec4 textures; // albedo, metallic, roughness, normal; 0 = no texture
    vec4 uv_transform; // UV1 scale.xy, offset.zw
    uvec4 channels; // metallic, roughness
};
layout(set = 0, binding = 3, std430) readonly buffer Materials { PbrMaterial materials[]; };
struct SampleVertex { vec4 position; vec4 uv; vec4 normal; vec4 tangent; }; // UV1.xy, UV2.zw
layout(set = 0, binding = 5, std430) readonly buffer Vertices { SampleVertex vertices[]; };
layout(set = 0, binding = 6, std430) readonly buffer Tris { uvec4 tris[]; };
layout(set = 0, binding = 7) uniform sampler2D images[TEXTURE_COUNT];
struct Sun {
    vec3 direction;
    vec3 irradiance;
};
layout(push_constant, std430) uniform Params {
    Sun sun;
    uint sample_count;
    uint triangle_count;
    // Used only by camera.rgen; keep a common descriptor and push-constant layout.
    vec4 camera_eye;
    vec4 camera_right;
    vec4 camera_up;
    vec4 camera_forward;
} params;

const float PI = 3.14159265359;
const float UINT32_TO_UNIT = exp2(-32.0);

// Independent per-texel rotations keep adjacent texels from tracing the same rays.
vec2 pixel_scramble(uint pixel_index) {
    const uint GOLDEN_RATIO_HASH = 2654435761u;
    const uint RADIAL_HASH = 2246822519u; // Separate odd multiplier to decorrelate the radial offset.
    float angular = float(bitfieldReverse(pixel_index * GOLDEN_RATIO_HASH)) * UINT32_TO_UNIT;
    float radial = float((pixel_index ^ (pixel_index >> 16)) * RADIAL_HASH) * UINT32_TO_UNIT;
    return vec2(angular, radial);
}

// Wächter & Binder, Ray Tracing Gems ch. 6. Move by representable steps
// outside the surface, with a small absolute fallback near the origin.
vec3 offset_ray(vec3 p, vec3 n) {
    ivec3 delta = ivec3(256.0 * n);
    vec3 moved = intBitsToFloat(floatBitsToInt(p) + mix(delta, -delta, lessThan(p, vec3(0))));
    return mix(moved, p + n / 65536.0, lessThan(abs(p), vec3(1.0 / 32.0)));
}

// At a shared edge the normal offset can leave us exactly on the adjacent
// face. Ignore intersections below one position ULP along the ray.
float ray_min(vec3 origin) {
    vec3 a = abs(origin);
    return max(a.x, max(a.y, a.z)) * exp2(-23.0);
}

float sunlight(vec3 origin, vec3 n) {
    float cosine = max(0.0, dot(n, params.sun.direction));
    if (cosine > 0.0) {
        hit.w = 0.0;
        traceRayEXT(scene, gl_RayFlagsTerminateOnFirstHitEXT | gl_RayFlagsOpaqueEXT |
            gl_RayFlagsSkipClosestHitShaderEXT, 255, 0, 0, 0, origin, ray_min(origin), params.sun.direction, 1e30, 0);
        if (hit.w >= 0.0) return 0.0;
    }
    return cosine;
}

// glTF metallic-roughness: diffuse + GGX, height-correlated Smith and
// Schlick Fresnel. Return pi * BRDF to account for cosine-weighted sampling.
vec3 reflection(vec3 incoming, vec3 base, float metal, float roughness, vec3 n, vec3 v, float nl) {
    vec3 h = normalize(incoming + v);
    float nv = clamp(dot(n, v), 0.0, 1.0);
    float nh = clamp(dot(n, h), 0.0, 1.0);
    float vh = clamp(dot(v, h), 0.0, 1.0);
    float alpha = max(roughness * roughness, 0.002);
    float a2 = alpha * alpha;
    float d = (1.0 - nh * nh) + nh * nh * a2;
    float pi_d = a2 / (d * d);
    float g = 0.5 / (nl * sqrt(a2 + (1.0 - a2) * nv * nv) +
                     nv * sqrt(a2 + (1.0 - a2) * nl * nl));
    vec3 f0 = mix(vec3(0.04), base, metal);
    vec3 f = f0 + (1.0 - f0) * pow(1.0 - vh, 5.0);
    return (1.0 - f) * (1.0 - metal) * base + f * pi_d * g;
}

vec4 sample_image(uint index, vec2 uv) {
    return textureLod(images[nonuniformEXT(index - 1u)], uv, 0.0);
}

float texture_channel(vec4 value, uint channel) {
    return value[channel];
}

// Ray Tracing Gems II, ch. 4: project the hit to the interpolated vertex-normal
// surface before offsetting along the geometric normal for visibility rays.
vec3 shadow_terminator_position(SampleVertex va, SampleVertex vb, SampleVertex vc,
                                 vec3 bary, vec3 geometric_normal) {
    vec3 positions[3] = vec3[](va.position.xyz, vb.position.xyz, vc.position.xyz);
    vec3 normals[3] = vec3[](va.normal.xyz, vb.normal.xyz, vc.normal.xyz);
    vec3 p = positions[0] * bary.x + positions[1] * bary.y + positions[2] * bary.z;
    vec3 correction = vec3(0.0);
    for (int i = 0; i < 3; ++i) {
        vec3 normal = dot(normals[i], normals[i]) > 0.0 ? normalize(normals[i]) : geometric_normal;
        vec3 from_vertex = p - positions[i];
        correction += bary[i] * (from_vertex - min(0.0, dot(from_vertex, normal)) * normal);
    }
    return p + correction;
}

vec3 shading_normal(uint material_id, SampleVertex va, SampleVertex vb, SampleVertex vc,
                    vec3 bary, vec3 geometric_normal) {
    vec3 normal = va.normal.xyz * bary.x + vb.normal.xyz * bary.y + vc.normal.xyz * bary.z;
    vec3 n = dot(normal, normal) > 0.0 ? normalize(normal) : geometric_normal;
    PbrMaterial mat = materials[material_id];
    if (mat.textures.w == 0u) return n;
    vec4 tangent = va.tangent * bary.x + vb.tangent * bary.y + vc.tangent * bary.z;
    vec3 t = normalize(tangent.xyz - n * dot(tangent.xyz, n));
    vec3 b = cross(n, t) * sign(tangent.w);
    vec2 uv = (va.uv.xy * bary.x + vb.uv.xy * bary.y + vc.uv.xy * bary.z) * mat.uv_transform.xy + mat.uv_transform.zw;
    vec3 map_normal = sample_image(mat.textures.w, uv).xyz * 2.0 - 1.0;
    map_normal.xy *= mat.factors.z;
    return normalize(t * map_normal.x + b * map_normal.y + n * map_normal.z);
}

struct SurfaceHit {
    bool valid;
    vec3 origin;
    vec3 normal;
    vec3 base;
    float metal;
    float rough;
};

// The same ray hit, back-face handling, UV1 material, and origin correction
// are used for camera rays and the lightmap's bounce rays.
SurfaceHit trace_surface(vec3 origin, vec3 ray) {
    traceRayEXT(scene, gl_RayFlagsOpaqueEXT, 255, 0, 0, 0, origin, ray_min(origin), ray, 1e30, 0);
    SurfaceHit surface;
    surface.valid = false;
    if (hit.w < 0.0 || hit.w >= float(params.triangle_count)) return surface;
    uvec4 tri = tris[uint(hit.w)];
    uvec3 ids = tri.xyz;
    // Clear only the no-UV2 flag. Shadow-only triangles still have their own material.
    uint material_id = tri.w & ~NO_UV2;
    SampleVertex va = vertices[ids.x], vb = vertices[ids.y], vc = vertices[ids.z];
    vec3 geometric = normalize(cross(vc.position.xyz - va.position.xyz, vb.position.xyz - va.position.xyz));
    vec3 bary = vec3(1.0 - hit.x - hit.y, hit.x, hit.y);
    vec3 n = shading_normal(material_id, va, vb, vc, bary, geometric);
    if (dot(n, ray) > 0.0) n = -n; // Shade both sides; never turn a back-face hit black.
    vec2 uv = va.uv.xy * bary.x + vb.uv.xy * bary.y + vc.uv.xy * bary.z;
    vec3 outgoing_geometric = dot(geometric, ray) > 0.0 ? -geometric : geometric;
    vec3 p = shadow_terminator_position(va, vb, vc, bary, outgoing_geometric);
    surface.origin = offset_ray(p, outgoing_geometric);
    surface.normal = n;
    PbrMaterial mat = materials[material_id];
    uv = uv * mat.uv_transform.xy + mat.uv_transform.zw;
    vec3 base = mat.base.rgb;
    if (mat.textures.x != 0u) base *= sample_image(mat.textures.x, uv).rgb;
    float metal = mat.factors.x;
    float rough = mat.factors.y;
    if (mat.textures.y != 0u)
        metal *= texture_channel(sample_image(mat.textures.y, uv), mat.channels.x);
    if (mat.textures.z != 0u)
        rough *= texture_channel(sample_image(mat.textures.z, uv), mat.channels.y);
    surface.base = base;
    surface.metal = metal;
    surface.rough = rough;
    surface.valid = true;
    return surface;
}

// Returns pi times the direct sun radiance for a unit-strength sun.
vec3 bounce(vec3 origin, vec3 ray) {
    SurfaceHit surface = trace_surface(origin, ray);
    if (!surface.valid) return vec3(0);
    float nl = sunlight(surface.origin, surface.normal);
    if (nl <= 0.0) return vec3(0);
    return nl * reflection(params.sun.direction, surface.base, surface.metal, surface.rough,
                           surface.normal, -ray, nl);
}

// Shared cosine-hemisphere estimator: primary camera bounces and lightmap rays.
vec3 hemisphere_ray(vec3 n, vec2 scramble, uint sequence_index, uint count) {
    vec3 t = normalize(cross(abs(n.z) < 0.99 ? vec3(0, 0, 1) : vec3(1, 0, 0), n));
    vec3 b = cross(n, t);
    float r2 = fract((float(sequence_index) + 0.5) / float(count) + scramble.y);
    float phi = 2.0 * PI * (scramble.x + float(bitfieldReverse(sequence_index)) * UINT32_TO_UNIT);
    return sqrt(r2) * (cos(phi) * t + sin(phi) * b) + sqrt(1.0 - r2) * n;
}
