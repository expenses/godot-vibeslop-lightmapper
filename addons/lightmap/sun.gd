@tool
extends RefCounted

const SHADERS := "res://addons/lightmap/shaders/"
static func shader_source(filename: String) -> String:
    var code := FileAccess.get_file_as_string(SHADERS + filename)
    for include in ["shared.glsl", "sobol.glsl", "lighting.glsl", "environment.glsl", "path.glsl"]:
        code = code.replace('#include "%s"' % include, FileAccess.get_file_as_string(SHADERS + include))
    return code

# PBR records refer to a single descriptor array of source textures.
var material_data := PackedByteArray()
var textures: Array[Dictionary] = []
var _material_cache := {}
var direction: Vector3
var irradiance: Vector3
var sample_count := 512 # Maximum indirect rays per texel.
var min_samples := 64
var relative_error := 0.05 # 95% confidence half-width relative to mean.
var max_bounces := 1
var environment_path := "" # Linear HDR equirectangular EXR; takes precedence over the flat color.
var environment_color := Color.BLACK # Matches LightmapGI's custom color; black disables the environment.
var environment_image: Image
var environment_alias := PackedByteArray()
var _resources: Array[RID] = []

func configure(sun: DirectionalLight3D) -> bool:
    direction = sun.global_basis.z.normalized() if sun else Vector3.UP
    var color := sun.light_color.srgb_to_linear() * sun.light_energy if sun else Color.BLACK
    irradiance = Vector3(color.r, color.g, color.b)
    material_data.clear()
    textures.clear()
    _material_cache.clear()
    environment_image = null
    environment_alias.clear()
    if environment_path.is_empty():
        if environment_color.r <= 0.0 and environment_color.g <= 0.0 and environment_color.b <= 0.0:
            return true
        var flat := Image.create(1, 1, false, Image.FORMAT_RGBAF)
        # Godot's native LightmapGI fills its floating-point environment image
        # with environment_custom_color directly, without sRGB conversion.
        flat.set_pixel(0, 0, environment_color)
        environment_alias = SunAtlasBaker.environment_alias(flat)
        if environment_alias.is_empty():
            return false
        environment_image = flat
        return true
    if environment_path.get_extension().to_lower() != "exr":
        push_error("Environment must be a linear HDR EXR: " + environment_path)
        return false
    var image := Image.load_from_file(environment_path)
    if image == null or image.is_empty() or image.is_compressed():
        push_error("Could not load environment EXR: " + environment_path)
        return false
    image.convert(Image.FORMAT_RGBAF)
    image.clear_mipmaps()
    environment_alias = SunAtlasBaker.environment_alias(image)
    if environment_alias.is_empty():
        return false
    environment_image = image
    return true

func _texture_slot(texture: Texture2D, srgb: bool, mat: BaseMaterial3D, label: String) -> int:
    if texture == null:
        return 0
    # With explicit mip level 0, the two mipmapped modes reduce to nearest/linear.
    if mat.texture_filter not in [BaseMaterial3D.TEXTURE_FILTER_NEAREST,
            BaseMaterial3D.TEXTURE_FILTER_LINEAR,
            BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS,
            BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS]:
        push_error("Unsupported texture filtering on " + label)
        return -1
    var image := texture.get_image()
    if image == null or image.is_empty():
        push_error("Cannot read PBR texture for " + label)
        return -1
    if image.is_compressed() and image.decompress() != OK:
        push_error("Cannot decompress PBR texture for " + label)
        return -1
    image.convert(Image.FORMAT_RGBA8)
    image.clear_mipmaps()
    var key := [texture, srgb, mat.texture_repeat, mat.texture_filter]
    for i in textures.size():
        if textures[i].key == key:
            return i + 1
    textures.append({"key": key, "image": image, "srgb": srgb,
        "repeat": mat.texture_repeat, "linear": mat.texture_filter % 2 == 1})
    return textures.size()

func add_material(material: Material, label: String) -> int:
    if material != null and not material is BaseMaterial3D:
        push_error("Unsupported material on " + label + ": " + material.get_class())
        return -1
    var mat := material as BaseMaterial3D
    if mat and (mat.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED or
            mat.shading_mode != BaseMaterial3D.SHADING_MODE_PER_PIXEL or
            mat.blend_mode != BaseMaterial3D.BLEND_MODE_MIX or
            mat.uv1_triplanar or mat.uv2_triplanar or mat.vertex_color_use_as_albedo or
            mat.albedo_texture_force_srgb or
            mat.metallic_specular < 0.0 or mat.metallic_specular > 1.0 or
            mat.diffuse_mode not in [BaseMaterial3D.DIFFUSE_BURLEY, BaseMaterial3D.DIFFUSE_LAMBERT] or
            mat.specular_mode not in [BaseMaterial3D.SPECULAR_SCHLICK_GGX, BaseMaterial3D.SPECULAR_DISABLED]):
        push_error("Unsupported glTF PBR material setting on " + label)
        return -1
    if mat:
        for feature in BaseMaterial3D.FEATURE_MAX:
            if feature != BaseMaterial3D.FEATURE_NORMAL_MAPPING and mat.get_feature(feature):
                push_error("Unsupported glTF PBR feature %d on %s" % [feature, label])
                return -1
    if mat and mat.normal_enabled and mat.normal_texture == null:
        push_error("Missing normal texture on " + label)
        return -1
    var base := mat.albedo_color.srgb_to_linear() if mat else Color.WHITE
    var albedo := _texture_slot(mat.albedo_texture, true, mat, label) if mat else 0
    var metal_tex: Texture2D = mat.orm_texture if mat is ORMMaterial3D else mat.metallic_texture if mat else null
    var rough_tex: Texture2D = mat.orm_texture if mat is ORMMaterial3D else mat.roughness_texture if mat else null
    var metal := _texture_slot(metal_tex, false, mat, label) if mat else 0
    var rough := _texture_slot(rough_tex, false, mat, label) if mat else 0
    var normal := _texture_slot(mat.normal_texture, false, mat, label) if mat and mat.normal_enabled else 0
    if min(albedo, metal, rough, normal) < 0:
        return -1
    var metal_channel := BaseMaterial3D.TEXTURE_CHANNEL_BLUE if mat is ORMMaterial3D else mat.metallic_texture_channel if mat else 0
    var rough_channel := BaseMaterial3D.TEXTURE_CHANNEL_GREEN if mat is ORMMaterial3D else mat.roughness_texture_channel if mat else 0
    if metal_channel > 3 or rough_channel > 3:
        push_error("Unsupported PBR texture channel on " + label)
        return -1
    var scale := mat.uv1_scale if mat else Vector3.ONE
    var offset := mat.uv1_offset if mat else Vector3.ZERO
    var key := [mat, albedo, metal, rough, normal]
    if _material_cache.has(key):
        return _material_cache[key]
    var id := material_data.size() / 80
    var data := PackedFloat32Array([base.r, base.g, base.b, base.a,
        mat.metallic if mat else 0.0, mat.roughness if mat else 1.0,
        mat.normal_scale if mat else 1.0, mat.metallic_specular if mat else 0.5,
        0, 0, 0, 0, scale.x, scale.y, offset.x, offset.y,
        0, 0, 0, 0]).to_byte_array()
    data.encode_u32(32, albedo)
    data.encode_u32(36, metal)
    data.encode_u32(40, rough)
    data.encode_u32(44, normal)
    data.encode_u32(64, metal_channel)
    data.encode_u32(68, rough_channel)
    data.encode_u32(72, mat.diffuse_mode if mat else BaseMaterial3D.DIFFUSE_BURLEY)
    data.encode_u32(76, mat.specular_mode if mat else BaseMaterial3D.SPECULAR_SCHLICK_GGX)
    material_data.append_array(data)
    _material_cache[key] = id
    return id

func _keep(rid: RID) -> RID:
    if rid.is_valid():
        _resources.append(rid)
    return rid

func shade(sample_vertices: PackedByteArray, sample_tris: PackedByteArray, size: Vector2i, positions: PackedVector3Array, indices: PackedByteArray) -> Dictionary:
    return _run(sample_vertices, sample_tris, size, positions, indices, {})

# Test-only camera path; uses exactly the same BLAS and PBR buffers as shade().
func render_camera(sample_vertices: PackedByteArray, sample_tris: PackedByteArray,
        positions: PackedVector3Array, indices: PackedByteArray, size: Vector2i,
        eye: Vector3, target: Vector3, fov_degrees: float) -> PackedVector3Array:
    var forward := (target - eye).normalized()
    var right := forward.cross(Vector3.UP).normalized()
    var up := right.cross(forward).normalized()
    var spread := tan(deg_to_rad(fov_degrees) * 0.5)
    var camera := {"eye": eye, "right": right * spread * float(size.x) / size.y,
        "up": up * spread, "forward": forward}
    var result := _run(sample_vertices, sample_tris, size, positions, indices, camera)
    return result.get("lighting", PackedVector3Array())

func _run(sample_vertices: PackedByteArray, sample_tris: PackedByteArray, size: Vector2i,
        positions: PackedVector3Array, indices: PackedByteArray, camera: Dictionary) -> Dictionary:
    if max_bounces < 0 or max_bounces > 5:
        push_error("max_bounces must be between 0 and 5.")
        return {}
    if sample_count < 1 or (camera.is_empty() and (min_samples < 1 or min_samples > sample_count or
            relative_error < 0.0 or relative_error > 1.0)):
        push_error("Sun sampling requires max samples >= 1, 1 <= min samples <= max samples, and relative error in [0, 1].")
        return {}
    var rd := RenderingServer.create_local_rendering_device()
    if not rd or not rd.has_feature(RenderingDevice.SUPPORTS_RAYTRACING_PIPELINE):
        push_error("Sun baking requires a RenderingDevice with ray tracing pipelines.")
        if rd:
            rd.free()
        return {}
    var result := _trace(rd, sample_vertices, sample_tris, size, positions, indices, camera)
    _resources.reverse()
    for rid in _resources:
        rd.free_rid(rid)
    _resources.clear()
    rd.free()
    return result

func _trace(rd: RenderingDevice, sample_vertices: PackedByteArray, sample_tris: PackedByteArray,
        size: Vector2i, positions: PackedVector3Array, indices: PackedByteArray, camera: Dictionary) -> Dictionary:
    var camera_mode := not camera.is_empty()
    var source := RDShaderSource.new()
    source.source_raygen = shader_source("camera.rgen" if camera_mode else "sun.rgen").replace("TEXTURE_COUNT", str(maxi(1, textures.size())))
    source.source_closest_hit = FileAccess.get_file_as_string(SHADERS + "sun.rchit")
    source.source_miss = FileAccess.get_file_as_string(SHADERS + "sun.rmiss")
    var spirv := rd.shader_compile_spirv_from_source(source)
    var errors := spirv.compile_error_raygen + spirv.compile_error_miss + spirv.compile_error_closest_hit
    if not errors.is_empty():
        push_error(errors)
        return {}
    var shader := _keep(rd.shader_create_from_spirv(spirv))
    if not shader.is_valid():
        return {}
    var stage := RDPipelineShader.new()
    stage.shader = shader
    var group := RDHitGroup.new()
    group.closest_hit_shader = stage
    var pipeline := _keep(rd.raytracing_pipeline_create([stage], [stage], [group], 1))
    if not pipeline.is_valid():
        return {}
    var sbt := _keep(rd.hit_sbt_create(pipeline, 1))
    var geometry := RDAccelerationStructureGeometry.new()
    geometry.flags = RenderingDevice.ACCELERATION_STRUCTURE_GEOMETRY_OPAQUE_BIT
    geometry.vertex_stride = 12
    geometry.vertex_format = RenderingDevice.DATA_FORMAT_R32G32B32_SFLOAT
    geometry.vertex_count = positions.size()
    geometry.vertex_buffer = _keep(rd.vertex_buffer_create(positions.size() * 12, positions.to_byte_array(),
        RenderingDevice.BUFFER_CREATION_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT))
    geometry.index_count = indices.size() / 4
    geometry.index_buffer = _keep(rd.index_buffer_create(indices.size() / 4, RenderingDevice.INDEX_BUFFER_FORMAT_UINT32,
        indices, false, RenderingDevice.BUFFER_CREATION_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT))
    var instance := RDAccelerationStructureInstance.new()
    instance.blas = _keep(rd.blas_create([geometry], 0))
    instance.hit_sbt_range = rd.hit_sbt_range_alloc(sbt, 1)
    rd.hit_sbt_range_update(sbt, instance.hit_sbt_range, 0, PackedInt32Array([0]))
    var tlas := _keep(rd.tlas_create(1, 0))
    if rd.blas_build(instance.blas) != OK or rd.tlas_build(tlas, [instance]) != OK:
        return {}
    var pixel_count := size.x * size.y
    var inputs := _keep(rd.storage_buffer_create(8 if camera_mode else pixel_count * 8))
    var output := _keep(rd.storage_buffer_create(pixel_count * 12))
    var sample_counts := _keep(rd.storage_buffer_create(4 if camera_mode else pixel_count * 4))
    var alias_buffer := _keep(rd.storage_buffer_create(maxi(12, environment_alias.size()), environment_alias))
    var surface := _keep(rd.storage_buffer_create(maxi(80, material_data.size()), material_data))
    var locations := _keep(rd.storage_buffer_create(4 if camera_mode else pixel_count * 64 * 4))
    var vertex_buffer := _keep(rd.storage_buffer_create(maxi(64, sample_vertices.size()), sample_vertices))
    var tri_buffer := _keep(rd.storage_buffer_create(maxi(16, sample_tris.size()), sample_tris))
    if not camera_mode:
        rd.buffer_clear(inputs, 0, pixel_count * 8)
        rd.buffer_clear(locations, 0, pixel_count * 64 * 4)
        if not _coverage(rd, vertex_buffer, tri_buffer, inputs, locations, size, sample_tris.size() / 16):
            return {}
    var bindings: Array[RDUniform] = []
    var buffer_bindings := {0: tlas, 2: output, 3: surface, 5: vertex_buffer, 6: tri_buffer} if camera_mode else \
        {0: tlas, 1: inputs, 2: output, 3: surface, 4: locations, 5: vertex_buffer, 6: tri_buffer, 8: sample_counts}
    for binding: int in buffer_bindings:
        var rid: RID = buffer_bindings[binding]
        var u := RDUniform.new()
        u.binding = binding
        u.uniform_type = RenderingDevice.UNIFORM_TYPE_ACCELERATION_STRUCTURE if rid == tlas else RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
        u.add_id(rid)
        bindings.append(u)
    var image_uniform := RDUniform.new()
    image_uniform.binding = 7
    image_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
    var entries := textures.duplicate()
    if entries.is_empty():
        entries.append({"image": Image.create(1, 1, false, Image.FORMAT_RGBA8), "srgb": false,
            "repeat": true, "linear": true})
    for entry: Dictionary in entries:
        var image: Image = entry.image
        var format := RDTextureFormat.new()
        format.texture_type = RenderingDevice.TEXTURE_TYPE_2D
        format.width = image.get_width()
        format.height = image.get_height()
        format.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_SRGB if entry.srgb else RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
        format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
        var texture := _keep(rd.texture_create(format, RDTextureView.new(), [image.get_data()]))
        var state := RDSamplerState.new()
        state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR if entry.linear else RenderingDevice.SAMPLER_FILTER_NEAREST
        state.min_filter = state.mag_filter
        state.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT if entry.repeat else RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
        state.repeat_v = state.repeat_u
        var sampler := _keep(rd.sampler_create(state))
        image_uniform.add_id(sampler)
        image_uniform.add_id(texture)
    bindings.append(image_uniform)
    var alias_uniform := RDUniform.new()
    alias_uniform.binding = 9
    alias_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
    alias_uniform.add_id(alias_buffer)
    bindings.append(alias_uniform)
    var env_image := environment_image if environment_image else Image.create(1, 1, false, Image.FORMAT_RGBAF)
    var env_format := RDTextureFormat.new()
    env_format.texture_type = RenderingDevice.TEXTURE_TYPE_2D
    env_format.width = env_image.get_width()
    env_format.height = env_image.get_height()
    env_format.format = RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT
    env_format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
    var env_texture := _keep(rd.texture_create(env_format, RDTextureView.new(), [env_image.get_data()]))
    var env_state := RDSamplerState.new()
    env_state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
    env_state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
    env_state.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
    env_state.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
    var env_sampler := _keep(rd.sampler_create(env_state))
    var env_uniform := RDUniform.new()
    env_uniform.binding = 10
    env_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
    env_uniform.add_id(env_sampler)
    env_uniform.add_id(env_texture)
    bindings.append(env_uniform)
    var uniforms := _keep(rd.uniform_set_create(bindings, shader, 0))
    if not uniforms.is_valid():
        return {}
    # std430: Sun at 0; sample/triangle/bounce/min counts at 32/36/40/44;
    # Camera at 48; Environment width/height at 112/116; error at 120.
    var values := PackedFloat32Array([direction.x, direction.y, direction.z, 0,
        irradiance.x, irradiance.y, irradiance.z, 0, 0, 0, 0, 0])
    if camera_mode:
        for name in ["eye", "right", "up", "forward"]:
            var v: Vector3 = camera[name]
            values.append_array(PackedFloat32Array([v.x, v.y, v.z, 0]))
    values.resize(31)
    var params := values.to_byte_array()
    params.encode_u32(32, sample_count)
    params.encode_u32(36, indices.size() / 12)
    params.encode_u32(40, max_bounces)
    params.encode_u32(44, min_samples)
    params.encode_u32(112, environment_image.get_width() if environment_image else 0)
    params.encode_u32(116, environment_image.get_height() if environment_image else 0)
    params.encode_float(120, relative_error)
    var list := rd.raytracing_list_begin()
    rd.raytracing_list_bind_raytracing_pipeline(list, pipeline)
    rd.raytracing_list_bind_uniform_set(list, uniforms, 0)
    rd.raytracing_list_set_push_constant(list, params, params.size())
    rd.raytracing_list_trace_rays(list, 0, sbt, size.x, size.y, 1)
    rd.raytracing_list_end()
    rd.submit()
    rd.sync()
    var result := {"lighting": rd.buffer_get_data(output).to_vector3_array()}
    if not camera_mode:
        result["sample_counts"] = rd.buffer_get_data(sample_counts).to_int32_array()
        result["location_bitmasks"] = rd.buffer_get_data(inputs).to_int64_array()
        result["triangle_indices"] = rd.buffer_get_data(locations).to_int32_array()
    return result

func _coverage(rd: RenderingDevice, geometry: RID, tris: RID, masks: RID, indices: RID, size: Vector2i, count: int) -> bool:
    var source := RDShaderSource.new()
    source.source_compute = shader_source("coverage.comp")
    var spirv := rd.shader_compile_spirv_from_source(source)
    if not spirv.compile_error_compute.is_empty():
        push_error(spirv.compile_error_compute)
        return false
    var shader := _keep(rd.shader_create_from_spirv(spirv))
    var pipeline := _keep(rd.compute_pipeline_create(shader))
    if not pipeline.is_valid():
        return false
    var bindings: Array[RDUniform] = []
    for buffer: RID in [geometry, tris, masks, indices]:
        var u := RDUniform.new()
        u.binding = bindings.size()
        u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
        u.add_id(buffer)
        bindings.append(u)
    var uniforms := _keep(rd.uniform_set_create(bindings, shader, 0))
    if not uniforms.is_valid():
        return false
    var params := PackedInt32Array([size.x, size.y, count]).to_byte_array()
    var list := rd.compute_list_begin()
    rd.compute_list_bind_compute_pipeline(list, pipeline)
    rd.compute_list_bind_uniform_set(list, uniforms, 0)
    rd.compute_list_set_push_constant(list, params, params.size())
    rd.compute_list_dispatch(list, count, 1, 1)
    rd.compute_list_end()
    return true
