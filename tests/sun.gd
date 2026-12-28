extends SceneTree

const SceneBake = preload("res://addons/lightmap/scene_bake.gd")
var scene_bake := SceneBake.new()
var baker := scene_bake.sun
var output_dir: String

func _initialize() -> void:
    run.call_deferred()

func fixture() -> Node3D:
    var scene := Node3D.new()
    var receiver := MeshInstance3D.new()
    var plane := PlaneMesh.new()
    plane.size = Vector2(4, 4)
    var arrays := plane.get_mesh_arrays()
    arrays[Mesh.ARRAY_TEX_UV2] = arrays[Mesh.ARRAY_TEX_UV]
    receiver.mesh = ArrayMesh.new()
    receiver.mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
    receiver.mesh.lightmap_size_hint = Vector2i(128, 128)
    scene.add_child(receiver)
    var box := MeshInstance3D.new()
    box.mesh = BoxMesh.new()
    box.position.y = 0.8
    scene.add_child(box)
    var parent := Node3D.new()
    parent.position = Vector3(6, 2, 0)
    parent.scale = Vector3(-1, 2, 0.5)
    scene.add_child(parent)
    var other := MeshInstance3D.new()
    other.mesh = receiver.mesh
    other.rotation_degrees.z = 45
    parent.add_child(other)
    var instances := MultiMeshInstance3D.new()
    var mm := MultiMesh.new()
    mm.transform_format = MultiMesh.TRANSFORM_3D
    mm.mesh = box.mesh
    mm.instance_count = 3
    mm.visible_instance_count = 2
    for i in 3:
        mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, Vector3(i * 2, 0, 0)))
    instances.multimesh = mm
    instances.position = Vector3(-5, 0, 0)
    scene.add_child(instances)
    var hidden := MeshInstance3D.new()
    hidden.mesh = receiver.mesh
    hidden.visible = false
    scene.add_child(hidden)
    var sun := DirectionalLight3D.new()
    sun.rotation_degrees = Vector3(-60, 30, 0)
    sun.shadow_enabled = true
    sun.light_color = Color(0.9, 0.6, 0.4)
    sun.light_energy = 3.0
    scene.add_child(sun)
    return scene

func run() -> void:
    var args := OS.get_cmdline_user_args()
    output_dir = args[0]
    DirAccess.make_dir_recursive_absolute(output_dir)
    var scene: Node = load(args[1]).instantiate() if args.size() > 1 else fixture()
    root.add_child(scene)
    # The direct-visibility reference evaluates geometry normals, not normal maps.
    if args.size() > 1:
        for node in scene.find_children("*", "MeshInstance3D", true, false):
            for surface in node.mesh.get_surface_count():
                var mat := node.get_active_material(surface) as BaseMaterial3D
                if mat and mat.normal_enabled:
                    var flat := mat.duplicate() as BaseMaterial3D
                    flat.normal_enabled = false
                    node.set_surface_override_material(surface, flat)
    baker.sample_count = 0 # Direct visibility regression, independent of indirect sampling.
    var result := scene_bake.bake(scene, capture)
    if args.size() == 1 and scene_bake.tiles.size() != 5:
        quit(1)
        return
    if result.is_empty() or result.image.save_exr(output_dir.path_join("sun.exr")) != OK:
        quit(1)
        return
    print(result)
    quit()

func capture(vertices: PackedByteArray, tris: PackedByteArray, size: Vector2i, positions: PackedVector3Array, indices: PackedByteArray) -> Dictionary:
    var traced := baker.shade(vertices, tris, size, positions, indices)
    if traced.is_empty():
        return {}
    var raw: PackedVector3Array = traced.lighting
    var faces := PackedVector3Array()
    for i in indices.size() / 4:
        faces.append(positions[indices.decode_u32(i * 4)])
    var file := FileAccess.open(output_dir.path_join("sun.bin"), FileAccess.WRITE)
    var fixture_scene := OS.get_cmdline_user_args().size() == 1
    file.store_32(int(fixture_scene))
    if fixture_scene:
        for i in [0, 2]:
            var rect: Rect2i = scene_bake.tiles[i].rect
            file.store_32(rect.position.x)
            file.store_32(rect.position.y)
    file.store_32(faces.size())
    file.store_32(size.x)
    file.store_32(size.y)
    file.store_buffer(PackedFloat32Array([baker.direction.x, baker.direction.y, baker.direction.z,
        baker.irradiance.x, baker.irradiance.y, baker.irradiance.z]).to_byte_array())
    file.store_buffer(faces.to_byte_array())
    var masks: PackedInt64Array = traced.location_bitmasks
    var ids: PackedInt32Array = traced.triangle_indices
    file.store_32(vertices.size())
    file.store_32(tris.size())
    file.store_buffer(masks.to_byte_array())
    file.store_buffer(ids.to_byte_array())
    file.store_buffer(vertices)
    file.store_buffer(tris)
    file.store_buffer(raw.to_byte_array())
    return traced
