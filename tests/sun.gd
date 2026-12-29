extends SceneTree

const SceneBake = preload("res://addons/lightmap/scene_bake.gd")
var scene_bake := SceneBake.new()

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
    var output_dir: String = args[0]
    DirAccess.make_dir_recursive_absolute(output_dir)
    var scene: Node3D = fixture() if args.size() == 1 else Node3D.new()
    if args.size() > 1:
        scene.add_child(load(args[1]).instantiate())
        var sun := DirectionalLight3D.new()
        sun.quaternion = Quaternion(Vector3.BACK, Vector3(-0.49, 0.834, -0.252).normalized())
        sun.light_energy = 10.0
        scene.add_child(sun)
    root.add_child(scene)
    scene_bake.sun.sample_count = 0 # Exercise sun visibility without bounce noise.
    var result := scene_bake.bake(scene)
    if result.is_empty() or result.image.save_exr(output_dir.path_join("sun.exr")) != OK:
        quit(1)
        return
    if args.size() == 1:
        if scene_bake.tiles.size() != 5:
            quit(1)
            return
        var floor: Rect2i = scene_bake.tiles[0].rect
        var shadow: Color = result.image.get_pixelv(floor.position + floor.size / 2)
        var lit: Color = result.image.get_pixelv(floor.position + Vector2i(4, 4))
        if lit.r < 0.1 or shadow.r > 0.25 * lit.r:
            push_error("Expected a direct sun shadow on the floor: shadow %s, lit %s" % [shadow, lit])
            quit(1)
            return
    else:
        var lit_samples := 0
        var shadow_samples := 0
        for y in range(0, result.image.get_height(), 8):
            for x in range(0, result.image.get_width(), 8):
                if result.image.get_pixel(x, y).r > 0.1:
                    lit_samples += 1
                else:
                    shadow_samples += 1
        if scene_bake.tiles.is_empty() or lit_samples == 0 or shadow_samples == 0:
            push_error("Expected both sunlight and shadows on castle geometry.")
            quit(1)
            return
    print("Sun bake passed: ", scene_bake.tiles.size(), " meshes; ", result.image.get_size(), " atlas")
    quit()
