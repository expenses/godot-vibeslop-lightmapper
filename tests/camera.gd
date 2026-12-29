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

func _initialize() -> void:
    run.call_deferred()

func box(scene: Node3D, name: String, size: Vector3, position: Vector3, color: Color) -> void:
    var node := MeshInstance3D.new()
    node.name = name
    var mesh := BoxMesh.new()
    mesh.size = size
    node.mesh = mesh
    node.position = position
    var mat := StandardMaterial3D.new()
    mat.albedo_color = color.linear_to_srgb()
    mat.roughness = 1.0
    node.material_override = mat
    scene.add_child(node)

func run() -> void:
    output_path = OS.get_cmdline_user_args()[0]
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
    scene.add_child(sun)
    baker.sun.sample_count = 0 # The capture renders the camera with bounce rays.
    if baker.bake(scene, capture).is_empty():
        quit(1)
        return
    print("Cornell-style camera test rendered: ", output_path)
    quit()

func capture(vertices: PackedByteArray, tris: PackedByteArray, size: Vector2i,
        positions: PackedVector3Array, indices: PackedByteArray) -> Dictionary:
    baker.sun.sample_count = CAMERA_SAMPLES
    var pixels := baker.sun.render_camera(vertices, tris, positions, indices, SIZE, EYE, TARGET, FOV)
    baker.sun.sample_count = 0
    var direct_pixels := baker.sun.render_camera(vertices, tris, positions, indices, SIZE, EYE, TARGET, FOV)
    if pixels.size() != SIZE.x * SIZE.y or direct_pixels.size() != pixels.size():
        return {}
    var records := baker.sun.material_data
    var file := FileAccess.open(output_path, FileAccess.WRITE)
    file.store_32(SIZE.x)
    file.store_32(SIZE.y)
    file.store_32(vertices.size())
    file.store_32(tris.size())
    file.store_32(records.size())
    file.store_buffer(vertices)
    file.store_buffer(tris)
    file.store_buffer(records)
    file.store_buffer(PackedFloat32Array([EYE.x, EYE.y, EYE.z, TARGET.x, TARGET.y, TARGET.z,
        FOV, baker.sun.direction.x, baker.sun.direction.y, baker.sun.direction.z,
        baker.sun.irradiance.x, baker.sun.irradiance.y, baker.sun.irradiance.z]).to_byte_array())
    file.store_buffer(direct_pixels.to_byte_array())
    file.store_buffer(pixels.to_byte_array())
    Image.create_from_data(SIZE.x, SIZE.y, false, Image.FORMAT_RGBF, direct_pixels.to_byte_array()).save_exr(
        output_path.get_basename() + "_direct_godot.exr")
    Image.create_from_data(SIZE.x, SIZE.y, false, Image.FORMAT_RGBF, pixels.to_byte_array()).save_exr(
        output_path.get_basename() + "_godot.exr")
    return baker.sun.shade(vertices, tris, size, positions, indices)
