extends SceneTree

const Apply = preload("res://addons/lightmap/apply.gd")
const SceneBake = preload("res://addons/lightmap/scene_bake.gd")

func _initialize() -> void:
    run.call_deferred()

func run() -> void:
    var scene := Node3D.new()
    root.add_child(scene)
    var plane := MeshInstance3D.new()
    plane.name = "Floor"
    # The whole floor is outside the frustum of a camera aimed at the GI origin.
    plane.position.x = 12
    plane.mesh = PlaneMesh.new()
    plane.mesh.size = Vector2(4, 4)
    var blocker := MeshInstance3D.new()
    blocker.mesh = BoxMesh.new()
    blocker.position = Vector3(12, 1, 0)
    blocker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
    var sun := DirectionalLight3D.new()
    sun.rotation_degrees.x = -90
    sun.shadow_enabled = true
    for node in [plane, blocker, sun]:
        scene.add_child(node)
    var baker := SceneBake.new()
    var result := baker.bake(scene)
    if result.is_empty():
        quit(1)
        return
    var gi := LightmapGI.new()
    gi.name = "LightmapGI"
    var data := Apply.make_data(result.image, baker.tiles, gi, scene.global_transform)
    var path := "user://apply_test.lmbake"
    if not data or ResourceSaver.save(data, path, ResourceSaver.FLAG_COMPRESS) != OK:
        quit(1)
        return
    gi.light_data = load(path)
    plane.mesh = baker.tiles[0].mesh
    scene.add_child(gi)
    plane.owner = scene
    gi.owner = scene
    # Save just the floor and LightmapGI. No sun or blocker exists at render time.
    var packed := PackedScene.new()
    var scene_path := "user://apply_test.scn"
    if packed.pack(scene) != OK or ResourceSaver.save(packed, scene_path) != OK:
        quit(1)
        return
    scene.free()
    var saved := ResourceLoader.load(scene_path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP) as PackedScene
    root.add_child(saved.instantiate())
    var camera := Camera3D.new()
    camera.projection = Camera3D.PROJECTION_ORTHOGONAL
    camera.size = 4
    camera.position = Vector3(12, 5, 0)
    camera.rotation_degrees.x = -90
    camera.environment = Environment.new()
    camera.environment.ambient_light_source = Environment.AMBIENT_SOURCE_DISABLED
    camera.environment.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
    root.add_child(camera)
    for i in 6:
        await RenderingServer.frame_post_draw
    var image := root.get_texture().get_image()
    var center := image.get_size() / 2
    var shadow := image.get_pixelv(center).r
    var lit := image.get_pixelv(center + Vector2i(0, center.y / 2)).r
    print("Lightmap only: shadow = ", shadow, ", lit = ", lit)
    quit(0 if shadow < 0.1 and lit > 0.7 else 1)
