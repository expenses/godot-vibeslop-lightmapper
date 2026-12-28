#version 460
#extension GL_EXT_ray_tracing : require

layout(location = 0) rayPayloadInEXT vec4 hit;
hitAttributeEXT vec2 barycentrics;

void main() {
    hit = vec4(barycentrics, gl_HitTEXT, float(gl_PrimitiveID));
}
