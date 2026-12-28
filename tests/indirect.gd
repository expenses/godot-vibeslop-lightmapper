extends SceneTree

const SceneBake = preload("res://addons/lightmap/scene_bake.gd")

func _initialize() -> void:
    run.call_deferred()

func plane(side: float, resolution: int) -> MeshInstance3D:
    var source := PlaneMesh.new()
    source.size = Vector2(side, side)
    var arrays := source.get_mesh_arrays()
    arrays[Mesh.ARRAY_TEX_UV2] = arrays[Mesh.ARRAY_TEX_UV]
    var node := MeshInstance3D.new()
    node.mesh = ArrayMesh.new()
    node.mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
    node.mesh.lightmap_size_hint = Vector2i(resolution, resolution)
    return node

func material(base: Color, metal: float, rough: float) -> StandardMaterial3D:
    var mat := StandardMaterial3D.new()
    mat.albedo_color = base.linear_to_srgb()
    mat.metallic = metal
    mat.roughness = rough
    return mat

func textured() -> ORMMaterial3D:
    var mat := ORMMaterial3D.new()
    var base := Image.create_empty(2, 2, false, Image.FORMAT_RGBA8)
    var orm := Image.create_empty(2, 2, false, Image.FORMAT_RGBA8)
    # The wall's UV.x increases with height. Test both texture sampling and
    # the glTF channel convention (roughness G, metallic B).
    for y in 2:
        base.set_pixel(0, y, Color8(200, 80, 20))
        base.set_pixel(1, y, Color8(50, 180, 240))
        orm.set_pixel(0, y, Color8(255, 180, 0))
        orm.set_pixel(1, y, Color8(255, 110, 255))
    mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
    mat.albedo_texture = ImageTexture.create_from_image(base)
    mat.orm_texture = ImageTexture.create_from_image(orm)
    return mat

func run() -> void:
    var scene := Node3D.new()
    root.add_child(scene)
    # A tiny diffuse receiver facing up and a vertical reflector at x = 1.
    var receiver := plane(0.02, 64)
    scene.add_child(receiver)
    var wall := plane(2.0, 64)
    wall.transform = Transform3D(Basis(Vector3.UP, Vector3.LEFT, Vector3.BACK), Vector3(1, 1, 0))
    scene.add_child(wall)
    var sun := DirectionalLight3D.new()
    sun.basis = Basis(Vector3(0.6, 0.8, 0), Vector3.FORWARD, Vector3(-0.8, 0.6, 0))
    sun.shadow_enabled = true
    scene.add_child(sun)
    var cases := {
        "matte": material(Color(0.8, 0.2, 0.05), 0.0, 1.0),
        "glossy": material(Color(0.1, 0.45, 0.7), 0.0, 0.3),
        "mixed": material(Color(0.6, 0.3, 0.1), 0.5, 0.6),
        "metal": material(Color(0.9, 0.55, 0.2), 1.0, 0.35),
        "rough_metal": material(Color(0.8, 0.8, 0.8), 1.0, 0.9),
        "textured": textured(),
    }
    var results := {}
    for name in cases:
        wall.material_override = cases[name]
        await RenderingServer.frame_post_draw
        var baker := SceneBake.new()
        var result := baker.bake(scene)
        if result.is_empty():
            quit(1)
            return
        var rect: Rect2i = baker.tiles[0].rect
        var sum := Vector3.ZERO
        for y in range(rect.position.y, rect.end.y):
            for x in range(rect.position.x, rect.end.x):
                var c: Color = result.image.get_pixel(x, y)
                sum += Vector3(c.r, c.g, c.b) - Vector3.ONE * 0.6
        var mean := sum / float(rect.get_area())
        results[name] = [mean.x, mean.y, mean.z]
        print(name, ": ", mean)
    var file := FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
    file.store_string(JSON.stringify(results))
    quit()
