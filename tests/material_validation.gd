extends SceneTree

const SceneBake = preload("res://addons/lightmap/scene_bake.gd")

func _initialize() -> void:
    run.call_deferred()

func run() -> void:
    var scene := Node3D.new()
    root.add_child(scene)
    var light := DirectionalLight3D.new()
    scene.add_child(light)
    var plane := PlaneMesh.new()
    var arrays := plane.get_mesh_arrays()
    arrays[Mesh.ARRAY_TEX_UV2] = arrays[Mesh.ARRAY_TEX_UV]
    var uv1: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
    arrays[Mesh.ARRAY_TEX_UV] = null
    var node := MeshInstance3D.new()
    scene.add_child(node)
    var mat := StandardMaterial3D.new()
    mat.albedo_texture = ImageTexture.create_from_image(Image.create(1, 1, false, Image.FORMAT_RGBA8))
    node.material_override = mat
    var missing_uv := ArrayMesh.new()
    missing_uv.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
    missing_uv.lightmap_size_hint = Vector2i(16, 16)
    node.mesh = missing_uv
    assert(SceneBake.new().bake(scene).is_empty(), "Textured mesh without UV1 must fail")

    arrays[Mesh.ARRAY_TEX_UV] = uv1
    var unsupported_filter := ArrayMesh.new()
    unsupported_filter.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
    unsupported_filter.lightmap_size_hint = Vector2i(16, 16)
    node.mesh = unsupported_filter
    mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
    assert(SceneBake.new().bake(scene).is_empty(), "Unsupported texture filtering must fail")
    mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
    mat.metallic_specular = 0.25
    assert(not SceneBake.new().bake(scene).is_empty(), "StandardMaterial3D specular strength must be supported")
    mat.diffuse_mode = BaseMaterial3D.DIFFUSE_TOON
    assert(SceneBake.new().bake(scene).is_empty(), "Unsupported diffuse mode must fail")
    mat.diffuse_mode = BaseMaterial3D.DIFFUSE_BURLEY
    mat.specular_mode = BaseMaterial3D.SPECULAR_TOON
    assert(SceneBake.new().bake(scene).is_empty(), "Unsupported specular mode must fail")
    print("Material validation passed")
    quit()
