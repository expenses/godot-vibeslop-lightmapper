extends SceneTree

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

func shade(samples: PackedVector3Array, size: Vector2i, _faces: PackedVector3Array, _hits: PackedVector3Array) -> PackedVector3Array:
    var lighting := PackedVector3Array()
    for i in size.x * size.y:
        lighting.append(Vector3.ONE * maxf(0, samples[2*i+1].z))
    return lighting

func bake(hard: bool) -> Dictionary:
    var tile := {"mesh": fixture(hard), "rect": Rect2i(0, 0, 64, 64), "world": Transform3D.IDENTITY}
    return SunAtlasBaker.bake([tile], Vector2i(64, 64), shade)

func _initialize() -> void:
    var hard := bake(true)
    var smooth := bake(false)
    if hard.seams != 0 or smooth.seams != 1 or smooth.rms_before < 0.1 or smooth.rms_after > 0.01:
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
