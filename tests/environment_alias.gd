extends SceneTree

const SunBake = preload("res://addons/lightmap/sun.gd")

func _initialize() -> void:
    var image := Image.create(2, 2, false, Image.FORMAT_RGBAF)
    image.fill(Color.WHITE)
    var alias: PackedByteArray = SunAtlasBaker.environment_alias(image)
    assert(alias.size() == 4 * 12)
    for i in 4:
        assert(absf(alias.decode_float(i * 12) - 1.0) < 0.000001)
        assert(absf(alias.decode_float(i * 12 + 4) - 4.0 * PI) < 0.00001)

    image.fill(Color.BLACK)
    image.set_pixel(0, 0, Color.WHITE)
    alias = SunAtlasBaker.environment_alias(image)
    assert(absf(alias.decode_float(4) - PI) < 0.000001) # One pixel has probability 1.
    for i in range(1, 4):
        assert(alias.decode_float(i * 12 + 4) == 0.0)
        assert(alias.decode_u32(i * 12 + 8) == 0)
    image = Image.create(1, 1, false, Image.FORMAT_RGBAF)
    image.fill(Color(0.04, 0.07, 0.10))
    alias = SunAtlasBaker.environment_alias(image)
    assert(alias.size() == 12)
    assert(absf(alias.decode_float(4) - 4.0 * PI) < 0.00001) # Uniform sphere PDF.
    var bake := SunBake.new()
    bake.environment_color = Color(0.319, 0.423, 0.55)
    assert(bake.configure(null))
    assert(bake.environment_image.get_pixel(0, 0).is_equal_approx(bake.environment_color))
    print("Environment alias solid-angle PDFs passed")
    quit()
