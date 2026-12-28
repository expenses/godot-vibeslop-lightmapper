// One R2-jittered sample per cell of an 8x8 grid. Samples at a straight
// centered edge cover 32/64; samples at a centered corner cover 16/64.
vec2 sample_offset(uint bit) {
    const float inv_g = 0.7548776662466927;
    const float inv_g2 = 0.5698402909980532;
    vec2 jitter = fract(vec2(0.5) + float(bit + 1u) * vec2(inv_g, inv_g2));
    return (vec2(bit & 7u, bit >> 3u) + jitter) * 0.125 - 0.5;
}

// High bit of a triangle's material word: no lightmap UV2; its material ID remains valid.
const uint NO_UV2 = 1u << 31;

float cross2(vec2 a, vec2 b) {
    return a.x * b.y - a.y * b.x;
}

vec3 barycentrics2d(vec2 point, vec2 a, vec2 b, vec2 c) {
    vec2 ab = b - a;
    vec2 ac = c - a;
    vec2 ap = point - a;
    float area = cross2(ab, ac);
    float wb = cross2(ap, ac) / area;
    float wc = cross2(ab, ap) / area;
    return vec3(1.0 - wb - wc, wb, wc);
}
