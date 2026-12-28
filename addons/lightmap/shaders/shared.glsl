// One R2-jittered sample per cell of an 8x8 grid. Samples at a straight
// centered edge cover 32/64; samples at a centered corner cover 16/64.
vec2 sample_offset(uint bit) {
    const float inv_g = 0.7548776662466927;
    const float inv_g2 = 0.5698402909980532;
    vec2 jitter = fract(vec2(0.5) + float(bit + 1u) * vec2(inv_g, inv_g2));
    return (vec2(bit & 7u, bit >> 3u) + jitter) * 0.125 - 0.5;
}
