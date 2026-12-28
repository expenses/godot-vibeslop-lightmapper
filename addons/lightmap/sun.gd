@tool
extends RefCounted

# Irradiance only: no albedo, ambient term, or indirect paths.
const MISS := """
#version 460
#extension GL_EXT_ray_tracing : require
layout(location=0) rayPayloadInEXT uint visible;
void main() { visible = 1; }
"""
const RAYGEN := """
#version 460
#extension GL_EXT_ray_tracing : require
layout(location=0) rayPayloadEXT uint visible;
layout(set=0, binding=0) uniform accelerationStructureEXT scene;
layout(set=0, binding=1, std430) readonly buffer Samples { float input_data[]; };
layout(set=0, binding=2, std430) writeonly buffer Lighting { float output_data[]; };
layout(push_constant, std430) uniform Params {
    vec3 sun;
    float bias;
    vec3 irradiance;
    float shadows;
} params;
void main() {
    uint i = gl_LaunchIDEXT.y * gl_LaunchSizeEXT.x + gl_LaunchIDEXT.x;
    uint j = 6 * i;
    vec3 normal = vec3(input_data[j+3], input_data[j+4], input_data[j+5]);
    float cosine = max(0.0, dot(normal, params.sun));
    if (cosine > 0.0 && params.shadows > 0.0) {
        vec3 position = vec3(input_data[j], input_data[j+1], input_data[j+2]);
        visible = 0;
        traceRayEXT(scene, gl_RayFlagsTerminateOnFirstHitEXT | gl_RayFlagsOpaqueEXT | gl_RayFlagsSkipClosestHitShaderEXT,
            255, 0, 0, 0, position + normal * params.bias, 0.0, params.sun, 1e30, 0);
        cosine *= float(visible);
    }
    for (uint k = 0; k < 3; ++k) output_data[3*i+k] = params.irradiance[k] * cosine;
}
"""

var faces := PackedVector3Array()
var direction: Vector3
var irradiance: Vector3
var shadows: bool
var bias := 0.0001
var _resources: Array[RID] = []

func configure(sun: DirectionalLight3D) -> void:
    direction = sun.global_basis.z.normalized()
    var color := sun.light_color.srgb_to_linear() * sun.light_energy
    irradiance = Vector3(color.r, color.g, color.b)
    shadows = sun.shadow_enabled
    faces.clear()

func _keep(rid: RID) -> RID:
    if rid.is_valid():
        _resources.append(rid)
    return rid

func shade(samples: PackedVector3Array, size: Vector2i) -> PackedVector3Array:
    var rd := RenderingServer.create_local_rendering_device()
    if not rd or not rd.has_feature(RenderingDevice.SUPPORTS_RAYTRACING_PIPELINE):
        push_error("Sun baking requires a RenderingDevice with ray tracing pipelines.")
        if rd:
            rd.free()
        return PackedVector3Array()
    var result := _trace(rd, samples, size)
    _resources.reverse()
    for rid in _resources:
        rd.free_rid(rid)
    _resources.clear()
    rd.free()
    return result

func _trace(rd: RenderingDevice, samples: PackedVector3Array, size: Vector2i) -> PackedVector3Array:
    var source := RDShaderSource.new()
    source.source_raygen = RAYGEN
    source.source_miss = MISS
    var spirv := rd.shader_compile_spirv_from_source(source)
    if not spirv.compile_error_raygen.is_empty() or not spirv.compile_error_miss.is_empty():
        push_error(spirv.compile_error_raygen + spirv.compile_error_miss)
        return PackedVector3Array()
    var shader := _keep(rd.shader_create_from_spirv(spirv))
    if not shader.is_valid():
        return PackedVector3Array()
    var stage := RDPipelineShader.new()
    stage.shader = shader
    var pipeline := _keep(rd.raytracing_pipeline_create([stage], [stage], [RDHitGroup.new()], 1))
    if not pipeline.is_valid():
        return PackedVector3Array()
    var sbt := _keep(rd.hit_sbt_create(pipeline, 1))
    var geometry := RDAccelerationStructureGeometry.new()
    geometry.flags = RenderingDevice.ACCELERATION_STRUCTURE_GEOMETRY_OPAQUE_BIT
    geometry.vertex_stride = 12
    geometry.vertex_format = RenderingDevice.DATA_FORMAT_R32G32B32_SFLOAT
    # An empty shadow-caster set still needs a bound acceleration structure.
    var vertices := faces if not faces.is_empty() else PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO])
    geometry.vertex_count = vertices.size()
    geometry.vertex_buffer = _keep(rd.vertex_buffer_create(vertices.size() * 12, vertices.to_byte_array(),
        RenderingDevice.BUFFER_CREATION_DEVICE_ADDRESS_BIT | RenderingDevice.BUFFER_CREATION_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT))
    var instance := RDAccelerationStructureInstance.new()
    instance.blas = _keep(rd.blas_create([geometry], 0))
    instance.hit_sbt_range = rd.hit_sbt_range_alloc(sbt, 1)
    rd.hit_sbt_range_update(sbt, instance.hit_sbt_range, 0, PackedInt32Array([0]))
    var tlas := _keep(rd.tlas_create(1, 0))
    if rd.blas_build(instance.blas) != OK or rd.tlas_build(tlas, [instance]) != OK:
        return PackedVector3Array()
    var inputs := _keep(rd.storage_buffer_create(samples.size() * 12, samples.to_byte_array()))
    var output := _keep(rd.storage_buffer_create(size.x * size.y * 12))
    var bindings: Array[RDUniform] = []
    for rid: RID in [tlas, inputs, output]:
        var u := RDUniform.new()
        u.binding = bindings.size()
        u.uniform_type = RenderingDevice.UNIFORM_TYPE_ACCELERATION_STRUCTURE if rid == tlas else RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
        u.add_id(rid)
        bindings.append(u)
    var uniforms := _keep(rd.uniform_set_create(bindings, shader, 0))
    if not uniforms.is_valid():
        return PackedVector3Array()
    var params := PackedFloat32Array([direction.x, direction.y, direction.z, bias,
        irradiance.x, irradiance.y, irradiance.z, float(shadows)]).to_byte_array()
    var list := rd.raytracing_list_begin()
    rd.raytracing_list_bind_raytracing_pipeline(list, pipeline)
    rd.raytracing_list_bind_uniform_set(list, uniforms, 0)
    rd.raytracing_list_set_push_constant(list, params, params.size())
    rd.raytracing_list_trace_rays(list, 0, sbt, size.x, size.y, 1)
    rd.raytracing_list_end()
    rd.submit()
    rd.sync()
    return rd.buffer_get_data(output).to_vector3_array()
