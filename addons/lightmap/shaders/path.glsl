// Radiance returned along one sampled cosine-hemisphere direction. Direct
// environment samples and rays that escape to the same map use complementary
// power-heuristic weights. The sun is a delta-direction light: no MIS needed.
vec3 bounce(vec3 origin, vec3 ray, vec3 previous_normal, uint sample_index, uint seed) {
    vec3 response = vec3(0.0);
    vec3 throughput = vec3(1.0);
    for (uint depth = 0u; depth < params.max_bounces; ++depth) {
        SurfaceHit surface = trace_surface(origin, ray);
        if (!surface.valid) {
            float bsdf_pdf = max(0.0, dot(previous_normal, ray)) / PI;
            response += throughput * environment_radiance(ray) *
                        mis_power(bsdf_pdf, environment_pdf(ray));
            break;
        }
        response += throughput * (sun_response(surface, -ray) +
                    environment_surface(surface, -ray, sample_index, seed, depth + 2u,
                                        depth + 1u < params.max_bounces));
        if (depth + 1u == params.max_bounces) break;
        vec3 next_ray = hemisphere_ray(surface.normal, seed, sample_index, depth + 2u);
        float cosine = max(0.0, dot(surface.normal, next_ray));
        throughput *= reflection(next_ray, surface.base, surface.metal, surface.rough,
                                 surface.specular_strength, surface.diffuse_mode, surface.specular_mode,
                                 surface.normal, -ray, cosine);
        if (depth >= 1u) {
            float energy = max(throughput.r, max(throughput.g, throughput.b));
            if (energy == 0.0) break;
            float survival = clamp(energy, 0.1, 1.0);
            if (sobol_2d(sample_index, depth + 8u, seed).x >= survival) break;
            throughput /= survival;
        }
        origin = surface.origin;
        previous_normal = surface.normal;
        ray = next_ray;
    }
    return response;
}
