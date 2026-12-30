// Importance sample the latitude-longitude map via an equal-solid-angle
// alias table. inv_pdf is solid-angle / pixel probability (steradians).
struct EnvAlias { float threshold; float inv_pdf; uint fallback; };
layout(set = 0, binding = 9, std430) readonly buffer EnvAliases { EnvAlias aliases[]; };
layout(set = 0, binding = 10) uniform sampler2D environment_map;

bool has_environment() {
    return params.environment.width != 0u;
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
    uvec2 texel = min(uvec2(uv * vec2(params.environment.width, params.environment.height)),
                      uvec2(params.environment.width - 1u, params.environment.height - 1u));
    float inv_pdf = aliases[texel.y * params.environment.width + texel.x].inv_pdf;
    return inv_pdf > 0.0 ? 1.0 / inv_pdf : 0.0;
}

float mis_power(float pdf, float competing_pdf) {
    float a = pdf * pdf, b = competing_pdf * competing_pdf;
    return a / max(a + b, 1e-30);
}

struct AliasSelection { uint index; float inv_pdf; };
AliasSelection alias_table_select(vec2 random_point) {
    uint count = params.environment.width * params.environment.height;
    uint bin = min(uint(random_point.x * float(count)), count - 1u);
    EnvAlias candidate = aliases[bin];
    if (random_point.y >= candidate.threshold) bin = candidate.fallback;
    return AliasSelection(bin, aliases[bin].inv_pdf);
}

struct EnvSample { vec3 radiance; vec3 direction; float pdf; };
// A separate 2D point samples uniformly within the selected texel's solid
// angle. Do not reuse alias-selection bits: at 4K they have little precision left.
EnvSample sample_environment(AliasSelection selected, vec2 random_point) {
    uint width = params.environment.width, height = params.environment.height;
    uvec2 texel = uvec2(selected.index % width, selected.index / width);
    float phi = 2.0 * PI * ((float(texel.x) + random_point.x) / float(width) - 0.25);
    float top = PI * float(texel.y) / float(height);
    float bottom = PI * float(texel.y + 1u) / float(height);
    float cosine = mix(cos(top), cos(bottom), random_point.y);
    float sine = sqrt(max(0.0, 1.0 - cosine * cosine));
    EnvSample result;
    result.direction = vec3(sine * cos(phi), cosine, sine * sin(phi));
    result.radiance = environment_radiance(result.direction);
    result.pdf = selected.inv_pdf > 0.0 ? 1.0 / selected.inv_pdf : 0.0;
    return result;
}

EnvSample sample_environment(uint sample_index, uint dimension_set, uint seed) {
    AliasSelection selected = alias_table_select(sobol_2d(sample_index, dimension_set, seed));
    return sample_environment(selected, sobol_2d(sample_index, dimension_set + 1u, seed));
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
