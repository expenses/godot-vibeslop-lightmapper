extends SceneTree
const SunBake = preload("res://addons/lightmap/sun.gd")
var tracer := SunBake.new()

# Same edge in opposite directions, on unrelated UV2 islands. The second
# triangle tilts toward +Y; its shading normals control the split.
func fixture(hard: bool) -> ArrayMesh:
    var data := []
    data.resize(Mesh.ARRAY_MAX)
    data[Mesh.ARRAY_VERTEX] = PackedVector3Array([
        Vector3.ZERO, Vector3.RIGHT, Vector3.DOWN,
        Vector3.RIGHT, Vector3.ZERO, Vector3(0, 1, -1)])
    var n := Vector3(0, 1, 1).normalized() if hard else Vector3.BACK
    data[Mesh.ARRAY_NORMAL] = PackedVector3Array([
        Vector3.BACK, Vector3.BACK, Vector3.BACK, n, n, n])
    data[Mesh.ARRAY_TEX_UV2] = PackedVector2Array([
        Vector2(0, 0), Vector2(0.375, 0), Vector2(0, 0.375),
        Vector2(0.75, 0.875), Vector2(0.75, 0.5), Vector2(1, 0.5)])
    var mesh := ArrayMesh.new()
    mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, data)
    mesh.lightmap_size_hint = Vector2i(64, 64)
    return mesh

func shade(vertices: PackedByteArray, indices: PackedByteArray, size: Vector2i, faces: PackedVector3Array, hits: PackedByteArray) -> Dictionary:
    return tracer.shade(vertices, indices, size, faces, hits)

func bake(hard: bool) -> Dictionary:
    var tile := {"mesh": fixture(hard), "rect": Rect2i(0, 0, 64, 64), "world": Transform3D.IDENTITY, "material_ids": PackedInt32Array([0])}
    return SunAtlasBaker.bake([tile], Vector2i(64, 64), shade)

func verify_masks(vertices: PackedByteArray, indices: PackedByteArray, size: Vector2i, faces: PackedVector3Array, hits: PackedByteArray) -> Dictionary:
    var result := tracer.shade(vertices, indices, size, faces, hits)
    var masks: PackedInt64Array = result.location_bitmasks
    for entry in [[Vector2i(32, 32), 16], [Vector2i(33, 32), 32]]:
        var count := 0
        var mask: int = masks[entry[0].y * size.x + entry[0].x]
        for bit in 64:
            if mask & (1 << bit):
                count += 1
        assert(count == entry[1], "Expected %d samples at %s; got %d" % [entry[1], entry[0], count])
    return result

func test_coverage() -> void:
    var data := []
    data.resize(Mesh.ARRAY_MAX)
    data[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3(0, 0, -31), Vector3(31, 0, 0)])
    data[Mesh.ARRAY_TEX_UV2] = PackedVector2Array([
        Vector2(32.5, 32.5) / 64.0, Vector2(32.5, 63.5) / 64.0, Vector2(63.5, 32.5) / 64.0])
    var mesh := ArrayMesh.new()
    mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, data)
    var result := SunAtlasBaker.bake([{"mesh": mesh, "rect": Rect2i(0, 0, 64, 64),
        "world": Transform3D.IDENTITY, "material_ids": PackedInt32Array([0])}], Vector2i(64, 64), verify_masks)
    assert(not result.is_empty())

func _initialize() -> void:
    tracer.sample_count = 0
    tracer.direction = Vector3.BACK
    tracer.irradiance = Vector3.ONE
    test_coverage()
    var hard := bake(true)
    var smooth := bake(false)
    # Interpolated normals remove the artificial flat-face lighting jump.
    if hard.seams != 0 or smooth.seams != 1 or smooth.rms_after > 0.01:
        print(hard, smooth)
        quit(1)
        return
    var image: Image = smooth.image
    var a := image.get_pixel(10, 0).lerp(image.get_pixel(11, 0), 0.5)
    var b := image.get_pixel(47, 42).lerp(image.get_pixel(48, 42), 0.5)
    if abs(a.g - b.g) > 0.01 or not image.get_pixel(3, 3).is_equal_approx(Color.WHITE):
        print(a, b, image.get_pixel(3, 3))
        quit(1)
        return
    print("Seam test passed: ", smooth)
    quit()
