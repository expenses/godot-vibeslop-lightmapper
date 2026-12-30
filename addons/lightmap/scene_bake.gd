@tool
extends RefCounted

const SunBake = preload("res://addons/lightmap/sun.gd")
const TEXEL_SIZE := 0.1
var sun := SunBake.new()
var light: DirectionalLight3D
var tiles: Array[Dictionary] = []
var occluders: Array[Dictionary] = []
var _prepared := {}

func bake(root: Node, capture := Callable()) -> Dictionary:
    tiles.clear()
    occluders.clear()
    _prepared.clear()
    var lights := root.find_children("*", "DirectionalLight3D", true, false)
    if root is DirectionalLight3D:
        lights.append(root)
    lights = lights.filter(func(light): return light.is_visible_in_tree())
    var has_environment: bool = not sun.environment_path.is_empty() or sun.environment_color.r > 0.0 or \
        sun.environment_color.g > 0.0 or sun.environment_color.b > 0.0
    if lights.size() > 1 or (lights.is_empty() and not has_environment):
        push_error("Lightmap baking requires an environment map, a flat environment color, or one visible DirectionalLight3D.")
        return {}
    light = lights[0] if not lights.is_empty() else null
    if not sun.configure(light):
        return {}
    var nodes := root.find_children("*", "Node3D", true, false)
    if root is Node3D:
        nodes.push_front(root)
    for node: Node3D in nodes:
        if not node.is_visible_in_tree():
            continue
        var path := str(root.get_path_to(node))
        if node is MeshInstance3D and node.mesh:
            if not _add(node, node.mesh, node.global_transform, path):
                return {}
        elif node is MultiMeshInstance3D and node.multimesh:
            var mm: MultiMesh = node.multimesh
            if not mm.mesh or mm.transform_format != MultiMesh.TRANSFORM_3D:
                continue
            var count := mm.instance_count if mm.visible_instance_count < 0 else mm.visible_instance_count
            for i in count:
                var world := node.global_transform * mm.get_instance_transform(i)
                if not _add(node, mm.mesh, world, "%s:%d" % [path, i]):
                    return {}
        elif node is GridMap or (node is CSGShape3D and node.is_root_shape()):
            var meshes: Array = node.get_meshes()
            for i in range(0, meshes.size(), 2):
                var world: Transform3D = node.global_transform * meshes[i]
                if not _add(node, meshes[i+1], world, "%s:%d" % [path, i/2]):
                    return {}
    if tiles.is_empty():
        push_error("No visible triangle meshes to bake.")
        return {}
    var size := _pack()
    if size.x > 8192 or size.y > 8192:
        push_error("Scene exceeds the 8192px atlas limit.")
        return {}
    return SunAtlasBaker.bake(tiles + occluders, size, capture if capture.is_valid() else sun.shade)

func _add(node: Node3D, mesh: Mesh, world: Transform3D, path: String) -> bool:
    if world.basis.determinant() == 0.0 or mesh.get_surface_count() == 0:
        return true
    var geometry := node as GeometryInstance3D
    if geometry and geometry.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
        push_error("Non-shadow-casting mesh is not supported: " + path)
        return false
    var shadow_only := geometry and geometry.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
    if shadow_only:
        var shadow_ids := _material_ids(node, mesh, path)
        if shadow_ids.is_empty():
            return false
        occluders.append({"path": path, "mesh": mesh, "world": world, "shadow_only": true, "material_ids": shadow_ids})
        return true
    var scale_factor := geometry.gi_lightmap_texel_scale if geometry else 1.0
    var key := [mesh, world.basis.get_scale().abs(), scale_factor]
    if not _prepared.has(key):
        _prepared[key] = _prepare(mesh, world, scale_factor)
    var prepared: Dictionary = _prepared[key]
    if prepared.is_empty():
        push_error("Could not prepare lightmap UV2 for " + path)
        return false
    var ids := _material_ids(node, prepared.mesh, path)
    if ids.is_empty():
        return false
    tiles.append({"path": path, "node": node, "mesh": prepared.mesh, "world": world,
        "material_ids": ids, "rect": Rect2i(Vector2i.ZERO, prepared.size)})
    return true

func _material_ids(node: Node3D, mesh: Mesh, path: String) -> PackedInt32Array:
    var ids := PackedInt32Array()
    for i in mesh.get_surface_count():
        var material: Material = null
        if node is MeshInstance3D:
            material = node.get_active_material(i)
        elif node is GeometryInstance3D:
            material = node.material_override
        if material == null:
            material = mesh.surface_get_material(i)
        if material is BaseMaterial3D:
            var mat := material as BaseMaterial3D
            var needs_uv1 := mat.albedo_texture != null or mat.metallic_texture != null or \
                mat.roughness_texture != null or mat.orm_texture != null or mat.normal_enabled
            if needs_uv1:
                var arrays := mesh.surface_get_arrays(i)
                var uv1: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV] if arrays[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
                if uv1.is_empty():
                    push_error("Textured mesh needs UV1: %s surface %d" % [path, i])
                    return PackedInt32Array()
                if mat.normal_enabled:
                    var tangents: PackedFloat32Array = arrays[Mesh.ARRAY_TANGENT]
                    if tangents.is_empty():
                        push_error("Normal-mapped mesh needs tangents: %s surface %d" % [path, i])
                        return PackedInt32Array()
        var id := sun.add_material(material, "%s surface %d" % [path, i])
        if id < 0:
            return PackedInt32Array()
        ids.append(id)
    return ids

func _prepare(source: Mesh, world: Transform3D, scale_factor: float) -> Dictionary:
    var size := source.get_lightmap_size_hint()
    var has_uv := source is ArrayMesh
    if has_uv:
        for i in source.get_surface_count():
            if not (source.surface_get_format(i) & Mesh.ARRAY_FORMAT_TEX_UV2):
                has_uv = false
                break
    if has_uv:
        if size.x < 1 or size.y < 1:
            var extent := (world.basis * source.get_aabb().size).length()
            size = Vector2i.ONE * maxi(16, ceili(extent / TEXEL_SIZE))
        return {"mesh": source, "size": Vector2i((Vector2(size) * scale_factor).ceil())}

    # Unwrap only a private copy. Imported and shared scene resources stay unchanged.
    var copy := ArrayMesh.new()
    for i in source.get_surface_count():
        if source is ArrayMesh and source.surface_get_primitive_type(i) != Mesh.PRIMITIVE_TRIANGLES:
            continue
        var arrays := source.surface_get_arrays(i)
        if arrays[Mesh.ARRAY_NORMAL] == null:
            var tool := SurfaceTool.new()
            tool.create_from(source, i)
            tool.generate_normals()
            arrays = tool.commit_to_arrays()
        copy.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
        copy.surface_set_material(copy.get_surface_count() - 1, source.surface_get_material(i))
    if copy.get_surface_count() == 0 or copy.lightmap_unwrap(world, TEXEL_SIZE / scale_factor) != OK:
        return {}
    return {"mesh": copy, "size": copy.get_lightmap_size_hint()}

func _pack() -> Vector2i:
    if tiles.size() == 1:
        return tiles[0].rect.size
    # Reserve separate bilinear gutters even when UVs extend to the tile border.
    var sizes := PackedVector2Array()
    for tile in tiles:
        sizes.append(Vector2(tile.rect.size) + Vector2(2, 2))
    var atlas := Geometry2D.make_atlas(sizes)
    for i in tiles.size():
        tiles[i].rect.position = Vector2i(atlas.points[i]) + Vector2i.ONE
    return atlas.size
