// Importance sample the latitude-longitude map via an equal-solid-angle
// alias table. inv_pdf is solid-angle / pixel probability (steradians).
struct EnvAlias { float threshold; float inv_pdf; uint fallback; };
layout(set = 0, binding = 9, std430) readonly buffer EnvAliases { EnvAlias aliases[]; };
layout(set = 0, binding = 10) uniform sampler2D environment_map;

bool has_environment() {
    return params.sun.environment_width != 0u;
}

vec2 environment_uv(vec3 direction) {
    // Match Mitsuba's built-in envmap orientation: +X at u=0.25.
    return vec2(fract(atan(direction.z, direction.x) / (2.0 * PI) + 0.25),
                acos(clamp(direction.y, -1.0, 1.0)) / PI);
}

vec3 environment_radiance(vec3 direction) {
    return has_environment() ? textureLod(environment_map, environment_uv(direction), 0.0).rgb : vec3(0.0);
}

float environment_pdf(vec3 direction) {
    if (!has_environment()) return 0.0;
    vec2 uv = environment_uv(direction);
    uvec2 texel = min(uvec2(uv * vec2(params.sun.environment_width, params.sun.environment_height)),
                      uvec2(params.sun.environment_width - 1u, params.sun.environment_height - 1u));
    float inv_pdf = aliases[texel.y * params.sun.environment_width + texel.x].inv_pdf;
    return inv_pdf > 0.0 ? 1.0 / inv_pdf : 0.0;
}

float mis_power(float pdf, float competing_pdf) {
    float a = pdf * pdf, b = competing_pdf * competing_pdf;
    return a / max(a + b, 1e-30);
}

struct EnvSample { vec3 radiance; vec3 direction; float pdf; };
EnvSample sample_environment(uint sample_index, uint dimension_set, uint seed) {
    vec2 selection = sobol_2d(sample_index, dimension_set, seed);
    uint width = params.sun.environment_width, height = params.sun.environment_height;
    uint bin = min(uint(selection.x * float(width * height)), width * height - 1u);
    EnvAlias candidate = aliases[bin];
    if (selection.y >= candidate.threshold) bin = candidate.fallback;
    float inv_pdf = aliases[bin].inv_pdf;
    uvec2 texel = uvec2(bin % width, bin / width);
    vec2 jitter = sobol_2d(sample_index, dimension_set + 1u, seed);
    float phi = 2.0 * PI * ((float(texel.x) + jitter.x) / float(width) - 0.25);
    float top = PI * float(texel.y) / float(height);
    float bottom = PI * float(texel.y + 1u) / float(height);
    float cosine = mix(cos(top), cos(bottom), jitter.y);
    float sine = sqrt(max(0.0, 1.0 - cosine * cosine));
    EnvSample result;
    result.direction = vec3(sine * cos(phi), cosine, sine * sin(phi));
    result.radiance = environment_radiance(result.direction);
    result.pdf = inv_pdf > 0.0 ? 1.0 / inv_pdf : 0.0;
    return result;
}

bool visible_direction(vec3 origin, vec3 direction) {
    hit.w = 0.0;
    traceRayEXT(scene, gl_RayFlagsTerminateOnFirstHitEXT | gl_RayFlagsOpaqueEXT |
        gl_RayFlagsSkipClosestHitShaderEXT, 255, 0, 0, 0, origin, ray_min(origin), direction, 1e30, 0);
    return hit.w < 0.0;
}

// Receiver irradiance (no receiver BRDF); one next-event estimate per path.
vec3 environment_receiver(vec3 origin, vec3 n, uint s, uint seed, bool competing_ray) {
    if (!has_environment()) return vec3(0.0);
    EnvSample e = sample_environment(s, 16u, seed);
    float cosine = max(0.0, dot(n, e.direction));
    if (cosine <= 0.0 || e.pdf <= 0.0 || !visible_direction(origin, e.direction)) return vec3(0.0);
    float bsdf_pdf = competing_ray ? cosine / PI : 0.0;
    return e.radiance * (cosine / e.pdf) * mis_power(e.pdf, bsdf_pdf);
}

// Incident environment radiance reflected by a Godot material.
vec3 environment_surface(SurfaceHit surface, vec3 view, uint s, uint seed,
                         uint depth, bool competing_ray) {
    if (!has_environment()) return vec3(0.0);
    EnvSample e = sample_environment(s, 16u + 2u * depth, seed);
    float cosine = max(0.0, dot(surface.normal, e.direction));
    if (cosine <= 0.0 || e.pdf <= 0.0 || !visible_direction(surface.origin, e.direction)) return vec3(0.0);
    float bsdf_pdf = competing_ray ? cosine / PI : 0.0;
    vec3 brdf_pi = reflection(e.direction, surface.base, surface.metal, surface.rough,
                              surface.specular_strength, surface.diffuse_mode, surface.specular_mode,
                              surface.normal, view, cosine);
    return e.radiance * brdf_pi * (cosine / (PI * e.pdf)) * mis_power(e.pdf, bsdf_pdf);
}
