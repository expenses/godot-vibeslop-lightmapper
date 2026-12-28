@tool
extends RefCounted

const SHADERS := "res://addons/lightmap/shaders/"
var blockers := PackedVector3Array()
var materials := PackedByteArray()
var direction: Vector3
var irradiance: Vector3
var shadows: bool
var sample_count := 64
var indirect_energy: float
var _resources: Array[RID] = []

func configure(sun: DirectionalLight3D) -> void:
    direction = sun.global_basis.z.normalized()
    var color := sun.light_color.srgb_to_linear() * sun.light_energy
    irradiance = Vector3(color.r, color.g, color.b)
    shadows = sun.shadow_enabled
    indirect_energy = sun.light_indirect_energy
    blockers.clear()
    materials.clear()

func bake_materials(tiles: Array, size: Vector2i) -> bool:
    # Let Godot evaluate base-color textures, ORM channels and material overrides.
    var base := Image.create_empty(size.x, size.y, false, Image.FORMAT_RGBA8)
    var orm := Image.create_empty(size.x, size.y, false, Image.FORMAT_RGBA8)
    var cache := {}
    for tile in tiles:
        var mesh: ArrayMesh = tile.mesh
        var rect: Rect2i = tile.rect
        var overrides: Array[RID] = []
        for i in mesh.get_surface_count():
            var material: Material = null
            if tile.node is MeshInstance3D:
                material = tile.node.get_active_material(i)
            elif tile.node is GeometryInstance3D:
                material = tile.node.material_override
            overrides.append(material.get_rid() if material else RID())
        var key := [mesh, overrides, rect.size]
        if not cache.has(key):
            var images := RenderingServer.bake_render_uv2(mesh.get_rid(), overrides, rect.size)
            if images.is_empty():
                push_error("Material bake failed for " + tile.path)
                return false
            cache[key] = [images[RenderingServer.BAKE_CHANNEL_ALBEDO_ALPHA], images[RenderingServer.BAKE_CHANNEL_ORM]]
        var src := Rect2i(Vector2i.ZERO, rect.size)
        base.blit_rect(cache[key][0], src, rect.position)
        orm.blit_rect(cache[key][1], src, rect.position)
    materials = base.get_data()
    materials.append_array(orm.get_data())
    return true

func _keep(rid: RID) -> RID:
    if rid.is_valid():
        _resources.append(rid)
    return rid

func shade(samples: PackedVector3Array, size: Vector2i, faces: PackedVector3Array, hits: PackedVector3Array) -> PackedVector3Array:
    var rd := RenderingServer.create_local_rendering_device()
    if not rd or not rd.has_feature(RenderingDevice.SUPPORTS_RAYTRACING_PIPELINE):
        push_error("Sun baking requires a RenderingDevice with ray tracing pipelines.")
        if rd:
            rd.free()
        return PackedVector3Array()
    var vertices := faces.duplicate()
    vertices.append_array(blockers)
    var result := _trace(rd, samples, size, vertices, hits)
    _resources.reverse()
    for rid in _resources:
        rd.free_rid(rid)
    _resources.clear()
    rd.free()
    return result

func _trace(rd: RenderingDevice, samples: PackedVector3Array, size: Vector2i, faces: PackedVector3Array, hits: PackedVector3Array) -> PackedVector3Array:
    var source := RDShaderSource.new()
    source.source_raygen = FileAccess.get_file_as_string(SHADERS + "sun.rgen")
    source.source_closest_hit = FileAccess.get_file_as_string(SHADERS + "sun.rchit")
    source.source_miss = FileAccess.get_file_as_string(SHADERS + "sun.rmiss")
    var spirv := rd.shader_compile_spirv_from_source(source)
    var errors := spirv.compile_error_raygen + spirv.compile_error_miss + spirv.compile_error_closest_hit
    if not errors.is_empty():
        push_error(errors)
        return PackedVector3Array()
    var shader := _keep(rd.shader_create_from_spirv(spirv))
    if not shader.is_valid():
        return PackedVector3Array()
    var stage := RDPipelineShader.new()
    stage.shader = shader
    var group := RDHitGroup.new()
    group.closest_hit_shader = stage
    var pipeline := _keep(rd.raytracing_pipeline_create([stage], [stage], [group], 1))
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
    var triangles := _keep(rd.storage_buffer_create(maxi(4, hits.size() * 12), hits.to_byte_array()))
    var surface := _keep(rd.storage_buffer_create(maxi(4, materials.size()), materials))
    var bindings: Array[RDUniform] = []
    for rid: RID in [tlas, inputs, output, triangles, surface]:
        var u := RDUniform.new()
        u.binding = bindings.size()
        u.uniform_type = RenderingDevice.UNIFORM_TYPE_ACCELERATION_STRUCTURE if rid == tlas else RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
        u.add_id(rid)
        bindings.append(u)
    var uniforms := _keep(rd.uniform_set_create(bindings, shader, 0))
    if not uniforms.is_valid():
        return PackedVector3Array()
    var params := PackedFloat32Array([direction.x, direction.y, direction.z, 0,
        irradiance.x, irradiance.y, irradiance.z, 0, 0, indirect_energy]).to_byte_array()
    params.encode_u32(12, sample_count)
    params.encode_u32(28, int(shadows))
    params.encode_u32(32, hits.size() / 3)
    var list := rd.raytracing_list_begin()
    rd.raytracing_list_bind_raytracing_pipeline(list, pipeline)
    rd.raytracing_list_bind_uniform_set(list, uniforms, 0)
    rd.raytracing_list_set_push_constant(list, params, params.size())
    rd.raytracing_list_trace_rays(list, 0, sbt, size.x, size.y, 1)
    rd.raytracing_list_end()
    rd.submit()
    rd.sync()
    return rd.buffer_get_data(output).to_vector3_array()
