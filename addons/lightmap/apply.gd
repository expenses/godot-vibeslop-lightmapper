@tool
extends RefCounted

# Paths in LightmapGIData are relative to the LightmapGI, not the scene root.
static func make_data(image: Image, tiles: Array, gi: LightmapGI, gi_world: Transform3D) -> LightmapGIData:
    var layer := image.duplicate() as Image
    layer.convert(Image.FORMAT_RGBAH)
    var texture := Texture2DArray.new()
    var err := texture.create_from_images([layer])
    if err != OK:
        push_error(error_string(err))
        return null
    var data := LightmapGIData.new()
    data.set_uses_spherical_harmonics(false)
    data.lightmap_textures = [texture]
    var size := Vector2(image.get_size())
    var to_local := gi_world.affine_inverse()
    var bounds: AABB
    for i in tiles.size():
        var tile: Dictionary = tiles[i]
        var local_bounds: AABB = (to_local * tile.world) * tile.mesh.get_aabb()
        bounds = local_bounds if i == 0 else bounds.merge(local_bounds)
        var rect := Rect2(tile.rect)
        var uv := Rect2(rect.position / size, rect.size / size)
        var path := gi.get_path_to(tile.node) if gi.is_inside_tree() else NodePath("../" + tile.path)
        data.add_user(path, uv, 0, -1)

    # Godot culls the lightmap separately from its receivers. It resets the
    # renderer bounds to zero if the serialized capture has no points.
    bounds = bounds.grow(maxf(0.01, bounds.size.length() * 0.001))
    var corners := PackedVector3Array()
    for i in 8:
        corners.append(bounds.get_endpoint(i))
    var sh := PackedColorArray()
    sh.resize(9 * corners.size())
    # These points establish bounds only, not interpolated lighting for dynamic objects.
    data.set("probe_data", {"bounds": bounds, "points": corners, "sh": sh,
        "tetrahedra": PackedInt32Array(), "bsp": PackedInt32Array(),
        "interior": false, "baked_exposure": 1.0})
    return data

static func apply(root: Node, baker, image: Image, undo: EditorUndoRedoManager) -> void:
    var nodes := root.find_children("*", "LightmapGI", true, false)
    if root is LightmapGI:
        nodes.append(root)
    if nodes.size() > 1:
        push_error("Cannot choose between multiple LightmapGI nodes.")
        return
    for tile in baker.tiles:
        if not tile.node is MeshInstance3D:
            push_error("Native application needs individual MeshInstance3D nodes: " + tile.path)
            return
    var create := nodes.is_empty()
    var gi: LightmapGI = LightmapGI.new() if create else nodes[0]
    if create:
        gi.name = "LightmapGI"
    # A new GI will be an identity-transform child of the edited scene root.
    var gi_world := Transform3D.IDENTITY
    if not create:
        gi_world = gi.global_transform
    elif root is Node3D:
        gi_world = root.global_transform
    var data := make_data(image, baker.tiles, gi, gi_world)
    var path := root.scene_file_path.get_basename() + "_sun.lmbake"
    if not data or ResourceSaver.save(data, path, ResourceSaver.FLAG_COMPRESS) != OK:
        if create:
            gi.free()
        push_error("Cannot save " + path)
        return
    data.take_over_path(path)
    undo.create_action("Apply baked sun lightmap", UndoRedo.MERGE_DISABLE, root)
    if create:
        undo.add_do_method(root, "add_child", gi, true)
        undo.add_do_property(gi, "owner", root)
        undo.add_do_reference(gi)
    for tile in baker.tiles:
        var node: MeshInstance3D = tile.node
        if node.mesh != tile.mesh:
            undo.add_do_property(node, "mesh", tile.mesh)
            undo.add_undo_property(node, "mesh", node.mesh)
    # Static lights are skipped for lightmapped geometry, avoiding double lighting.
    if baker.light:
        undo.add_do_property(baker.light, "light_bake_mode", Light3D.BAKE_STATIC)
        undo.add_undo_property(baker.light, "light_bake_mode", baker.light.light_bake_mode)
    undo.add_do_property(gi, "light_data", data)
    undo.add_undo_property(gi, "light_data", gi.light_data)
    if create:
        undo.add_undo_method(root, "remove_child", gi)
    undo.commit_action()
    print("Applied ", path, " to ", data.get_user_count(), " meshes. Save the scene to keep it.")
