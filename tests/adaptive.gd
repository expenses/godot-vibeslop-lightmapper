extends SceneTree

const SceneBake = preload("res://addons/lightmap/scene_bake.gd")

func _initialize() -> void:
    run.call_deferred()

func run() -> void:
    var scene := Node3D.new()
    root.add_child(scene)
    var source := PlaneMesh.new()
    source.size = Vector2(2, 2)
    var arrays := source.get_mesh_arrays()
    arrays[Mesh.ARRAY_TEX_UV2] = arrays[Mesh.ARRAY_TEX_UV]
    var mesh := ArrayMesh.new()
    mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
    mesh.lightmap_size_hint = Vector2i(64, 64)
    var plane := MeshInstance3D.new()
    plane.mesh = mesh
    scene.add_child(plane)
    var sun := DirectionalLight3D.new()
    sun.rotation_degrees = Vector3(-90, 0, 0)
    scene.add_child(sun)

    var baker := SceneBake.new()
    baker.sun.max_bounces = 1
    baker.sun.sample_count = 512
    baker.sun.min_samples = 64
    var results := []
    for error in [0.05, 0.0]:
        baker.sun.relative_error = error
        var captured := {"trace": {}}
        var baked := baker.bake(scene, func(vertices: PackedByteArray, tris: PackedByteArray,
                size: Vector2i, positions: PackedVector3Array, indices: PackedByteArray) -> Dictionary:
            var trace := baker.sun.shade(vertices, tris, size, positions, indices)
            captured["trace"] = trace.duplicate()
            return trace
        )
        assert(not baked.is_empty())
        results.append(captured.trace)
    var adaptive: Dictionary = results[0]
    var fixed: Dictionary = results[1]
    if not adaptive.has("sample_counts") or not fixed.has("sample_counts"):
        push_error("Adaptive test received no ray counts: %s / %s" % [adaptive.keys(), fixed.keys()])
        quit(1)
        return
    var early := 0
    var valid := 0
    for i in adaptive.sample_counts.size():
        if adaptive.location_bitmasks[i] == 0:
            assert(adaptive.sample_counts[i] == 0)
            continue
        valid += 1
        var count: int = adaptive.sample_counts[i]
        assert(count > 0 and count <= baker.sun.sample_count)
        assert(count <= fixed.sample_counts[i])
        if count < fixed.sample_counts[i]:
            early += 1
        # No geometry above the receiver: all secondary rays miss, so
        # early stopping cannot change the direct-only lighting result.
        assert(adaptive.lighting[i].distance_to(fixed.lighting[i]) < 0.00001)
    assert(valid > 0 and early > valid / 2)

    # A lit shadow-only reflector introduces spatially varying bounce
    # variance without adding a second UV2 tile to the receiver atlas.
    var wall := MeshInstance3D.new()
    var wall_mesh := BoxMesh.new()
    wall_mesh.size = Vector3(0.1, 1.0, 2.0)
    wall.mesh = wall_mesh
    wall.position = Vector3(0.45, 0.5, 0)
    wall.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
    scene.add_child(wall)
    sun.quaternion = Quaternion(Vector3.BACK, Vector3(-0.7, 0.7, 0).normalized())
    baker.sun.relative_error = 0.05
    var varied := {"trace": {}}
    var bounce_bake := baker.bake(scene, func(vertices: PackedByteArray, tris: PackedByteArray,
            size: Vector2i, positions: PackedVector3Array, indices: PackedByteArray) -> Dictionary:
        var trace := baker.sun.shade(vertices, tris, size, positions, indices)
        varied["trace"] = trace.duplicate()
        return trace
    )
    assert(not bounce_bake.is_empty())
    var minimum := baker.sun.sample_count
    var maximum := 0
    for i in varied.trace.sample_counts.size():
        if varied.trace.location_bitmasks[i] != 0:
            var count: int = varied.trace.sample_counts[i]
            minimum = mini(minimum, count)
            maximum = maxi(maximum, count)
    assert(minimum < maximum and maximum <= baker.sun.sample_count)
    print("Adaptive bake passed: %d / %d empty texels stopped early; bounce samples %d–%d" % [
        early, valid, minimum, maximum])
    quit()
