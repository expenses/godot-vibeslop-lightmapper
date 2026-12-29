// Hash-shuffled, Owen-scrambled 2D Sobol samples. The 2D direction numbers
// and bit permutation follow Burley's sampler (Blender Foundation,
// SPDX-License-Identifier: Apache-2.0). Dimension sets get independent
// shuffles; the 32-bit sample index permits progressive sampling.
uint sobol_hash(uint n) {
    n ^= n >> 16u;
    n *= 0x21f0aaadu;
    n ^= n >> 15u;
    n *= 0xd35a2d97u;
    n ^= n >> 15u;
    return n ^ 0xe6fe3bebu;
}

uint sobol_owen(uint n, uint seed) {
    n ^= n * 0x3d20adeau;
    n += seed;
    n *= (seed >> 16u) | 1u;
    n ^= n * 0x05526c56u;
    n ^= n * 0x53a22864u;
    return n;
}

// Reversed-bit direction numbers for the second Sobol dimension.
const uint SOBOL_SECOND[32] = uint[32](
    0x00000001u, 0x00000003u, 0x00000005u, 0x0000000fu,
    0x00000011u, 0x00000033u, 0x00000055u, 0x000000ffu,
    0x00000101u, 0x00000303u, 0x00000505u, 0x00000f0fu,
    0x00001111u, 0x00003333u, 0x00005555u, 0x0000ffffu,
    0x00010001u, 0x00030003u, 0x00050005u, 0x000f000fu,
    0x00110011u, 0x00330033u, 0x00550055u, 0x00ff00ffu,
    0x01010101u, 0x03030303u, 0x05050505u, 0x0f0f0f0fu,
    0x11111111u, 0x33333333u, 0x55555555u, 0xffffffffu
);

// 'origin' separates UV2 coverage sites within the same atlas texel.
uint sobol_seed(uvec2 pixel, uint origin) {
    return sobol_hash(sobol_hash(pixel.x ^ sobol_hash(pixel.y)) ^ sobol_hash(origin));
}

vec2 sobol_2d(uint sample_index, uint dimension_set, uint pixel_seed) {
    uint seed = pixel_seed ^ sobol_hash(dimension_set);
    uint reversed_index = sobol_owen(bitfieldReverse(sample_index), seed ^ 0xf8ade99au);
    uint first = bitfieldReverse(reversed_index);
    uint second = 0u;
    while (reversed_index != 0u) {
        uint bit = uint(findLSB(reversed_index));
        second ^= SOBOL_SECOND[31u - bit];
        reversed_index &= reversed_index - 1u;
    }
    first = bitfieldReverse(sobol_owen(first, seed ^ 0xe0aaaf76u));
    second = bitfieldReverse(sobol_owen(second, seed ^ 0x94964d4eu));
    // Upper 24 bits map exactly to floats in [0, 1) without rounding to 1.
    return vec2(first >> 8u, second >> 8u) * (1.0 / 16777216.0);
}
