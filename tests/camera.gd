extends SceneTree

const SceneBake = preload("res://addons/lightmap/scene_bake.gd")
const SIZE := Vector2i(1280, 720)
const EYE := Vector3(0, 1.6, 5.2)
const TARGET := Vector3(0, 1.3, -0.4)
const FOV := 55.0
const SUN_DIRECTION := Vector3(0.4, 0.8, 0.35)
const CAMERA_SAMPLES := 128
var baker := SceneBake.new()
var output_path: String
var lambert_mode := false
var environment_mode := false

func _initialize() -> void:
    run.call_deferred()

func box(scene: Node3D, name: String, size: Vector3, position: Vector3, color: Color) -> void:
    var node := MeshInstance3D.new()
    node.name = name
    var mesh := BoxMesh.new()
    mesh.size = size
    node.mesh = mesh
    node.position = position
    var mat: BaseMaterial3D = ORMMaterial3D.new() if name == "Short block" else StandardMaterial3D.new()
    mat.albedo_color = color.linear_to_srgb()
    mat.roughness = 1.0
    if name == "Short block":
        var orm := Image.create(2, 2, false, Image.FORMAT_RGBA8)
        for y in 2:
            for x in 2:
                orm.set_pixel(x, y, Color8(255, 220 if x == 0 else 255, 15 if y == 0 else 40))
        mat.metallic = 1.0 # Multiplied by the ORM texture's blue channel.
        mat.orm_texture = ImageTexture.create_from_image(orm)
        mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
    if lambert_mode:
        mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
        mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
    if name == "Tall block":
        var normals := Image.create(2, 2, false, Image.FORMAT_RGBA8)
        for y in 2:
            for x in 2:
                normals.set_pixel(x, y, Color8(138 if x == 0 else 118, 138 if y == 0 else 118, 254))
        mat.normal_enabled = true
        mat.normal_texture = ImageTexture.create_from_image(normals)
        mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
    if name == "Back":
        var pixels := Image.create(4, 4, false, Image.FORMAT_RGBA8)
        for y in 4:
            for x in 4:
                pixels.set_pixel(x, y, Color8(215, 180, 145) if (x + y) % 2 == 0 else Color8(140, 185, 215))
        mat.albedo_texture = ImageTexture.create_from_image(pixels)
        mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
        mat.uv1_scale = Vector3(1.3, 0.8, 1.0)
        mat.uv1_offset = Vector3(0.1, 0.2, 0.0)
    node.material_override = mat
    scene.add_child(node)

func run() -> void:
    var args := OS.get_cmdline_user_args()
    output_path = args[0]
    lambert_mode = args.size() > 1 and args[1] == "lambert"
    environment_mode = args.size() > 1 and args[1].begins_with("environment")
    if environment_mode:
        if args[1].begins_with("environment_flat"):
            # User-facing picker colors are sRGB; the shader receives linear radiance.
            baker.sun.environment_color = Color(0.04, 0.07, 0.10).linear_to_srgb()
        else:
            baker.sun.environment_path = "res://tests/fixtures/qwantani_1k.exr"
    var scene := Node3D.new()
    root.add_child(scene)
    # Cornell-style box with an open front and top for the directional sun.
    var white := Color(0.7, 0.7, 0.7)
    box(scene, "Floor", Vector3(4, 0.1, 4), Vector3(0, -0.05, 0), white)
    box(scene, "Left", Vector3(0.1, 3, 4), Vector3(-2, 1.5, 0), Color(0.8, 0.08, 0.07))
    box(scene, "Right", Vector3(0.1, 3, 4), Vector3(2, 1.5, 0), Color(0.07, 0.65, 0.12))
    box(scene, "Back", Vector3(4, 3, 0.1), Vector3(0, 1.5, -2), white)
    box(scene, "Short block", Vector3(0.85, 1.25, 0.85), Vector3(-0.6, 0.625, -0.65), white)
    box(scene, "Tall block", Vector3(0.7, 1.8, 0.7), Vector3(0.7, 0.9, -1.0), white)
    var sun := DirectionalLight3D.new()
    sun.quaternion = Quaternion(Vector3.BACK, SUN_DIRECTION.normalized())
    # No dummy sun in the environment-only fixture. Keep the real directional
    # light in environment_sun so the combined case is checked independently.
    if not environment_mode or args[1] in ["environment_sun", "environment_flat_sun"]:
        scene.add_child(sun)
    else:
        sun.free()
    if baker.bake(scene, capture).is_empty():
        quit(1)
        return
    print("Cornell-style camera test rendered: ", output_path)
    quit()

func capture(vertices: PackedByteArray, tris: PackedByteArray, size: Vector2i,
        positions: PackedVector3Array, indices: PackedByteArray) -> Dictionary:
    baker.sun.sample_count = 512 if environment_mode else CAMERA_SAMPLES
    var resolution := Vector2i(320, 180) if environment_mode else SIZE
    var frames: Array[PackedVector3Array] = []
    for depth in 6:
        baker.sun.max_bounces = depth
        var pixels := baker.sun.render_camera(vertices, tris, positions, indices, resolution, EYE, TARGET, FOV)
        if pixels.size() != resolution.x * resolution.y:
            return {}
        frames.append(pixels)
        Image.create_from_data(resolution.x, resolution.y, false, Image.FORMAT_RGBF, pixels.to_byte_array()).save_exr(
            output_path.get_basename() + "_%d_godot.exr" % depth)
    var records := baker.sun.material_data
    var file := FileAccess.open(output_path, FileAccess.WRITE)
    file.store_32(resolution.x)
    file.store_32(resolution.y)
    file.store_32(vertices.size())
    file.store_32(tris.size())
    file.store_32(records.size())
    file.store_32(frames.size())
    file.store_32(baker.sun.textures.size())
    file.store_buffer(vertices)
    file.store_buffer(tris)
    file.store_buffer(records)
    for entry: Dictionary in baker.sun.textures:
        var image: Image = entry.image
        file.store_32(image.get_width())
        file.store_32(image.get_height())
        file.store_32(int(entry.srgb) | (int(entry.repeat) << 1) | (int(entry.linear) << 2))
        file.store_buffer(image.get_data())
    file.store_buffer(PackedFloat32Array([EYE.x, EYE.y, EYE.z, TARGET.x, TARGET.y, TARGET.z,
        FOV, baker.sun.direction.x, baker.sun.direction.y, baker.sun.direction.z,
        baker.sun.irradiance.x, baker.sun.irradiance.y, baker.sun.irradiance.z]).to_byte_array())
    file.store_32(2 if baker.sun.environment_color != Color.BLACK else int(environment_mode))
    for pixels in frames:
        file.store_buffer(pixels.to_byte_array())

    if environment_mode:
        baker.sun.max_bounces = 0
        baker.sun.sample_count = 64
        var env_bake := baker.sun.shade(vertices, tris, size, positions, indices)
        if env_bake.is_empty():
            return {}
        var lit := 0
        for value: Vector3 in env_bake.lighting:
            if value.length() > 0.01:
                lit += 1
        assert(lit > 0, "Environment light must reach the baked receiver")
        baker.sun.max_bounces = 1
        var bounced := baker.sun.shade(vertices, tris, size, positions, indices)
        if bounced.is_empty():
            return {}
        var extra := 0.0
        for i in bounced.lighting.size():
            if env_bake.location_bitmasks[i] != 0:
                extra += (bounced.lighting[i] - env_bake.lighting[i]).length()
        assert(extra > 1.0, "Environment light must contribute through the bake's bounce rays")
        return bounced

    # The same depth setting must change the baked irradiance, not just the
    # diagnostic camera. All contributions are nonnegative in this scene.
    var previous := Vector3.ZERO
    var last_result := {}
    for depth in [0, 1, 2, 5]:
        baker.sun.max_bounces = depth
        last_result = baker.sun.shade(vertices, tris, size, positions, indices)
        if last_result.is_empty():
            return {}
        var lighting: PackedVector3Array = last_result.lighting
        var masks: PackedInt64Array = last_result.location_bitmasks
        var total := Vector3.ZERO
        var valid := 0
        for i in lighting.size():
            if masks[i] != 0:
                total += lighting[i]
                valid += 1
        var mean := total / float(maxi(valid, 1))
        print("Lightmap depth %d: mean irradiance %s" % [depth, mean])
        if depth > 0 and mean.x <= previous.x + 0.0001:
            push_error("Additional lightmap bounce contributed no light at depth %d" % depth)
            return {}
        previous = mean
    return last_result
