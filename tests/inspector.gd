@tool
extends SceneTree

const Inspector = preload("res://addons/lightmap/inspector.gd")
const Addon = preload("res://addons/lightmap/plugin.gd")

func _initialize() -> void:
    run.call_deferred()

func run() -> void:
    var scene := Node3D.new()
    scene.name = "Fixture"
    root.add_child(scene)
    var gi := LightmapGI.new()
    gi.name = "LightmapGI"
    scene.add_child(gi)
    gi.owner = scene
    var addon := Addon.new()
    root.add_child(addon)
    var inspector := EditorInspector.create_default_inspector()
    root.add_child(inspector)
    inspector.edit(gi)
    await process_frame
    var section: FoldableContainer
    for child: Node in inspector.find_children("*", "FoldableContainer", true, false):
        if child.title == "Standalone Lightmapper":
            section = child
            break
    if not section:
        push_error("Standalone Lightmapper inspector section is missing")
        quit(1)
        return
    var spins := section.find_children("*", "SpinBox", true, false)
    assert(spins.size() == 4)
    spins[0].value = 3
    assert(Inspector.setting(gi, "max_bounces") == 3)
    var flat := Color(0.3, 0.4, 0.5)
    var picker := section.find_children("*", "ColorPickerButton", true, false)[0] as ColorPickerButton
    picker.color_changed.emit(flat)
    assert(Inspector.setting(gi, "environment_color") == flat)
    var environment_path: LineEdit
    for child: Node in section.find_children("*", "LineEdit", true, false):
        if child.placeholder_text == "None — use flat color":
            environment_path = child
            break
    assert(environment_path != null)
    environment_path.text_submitted.emit("res://tests/fixtures/qwantani_1k.exr")
    assert(Inspector.setting(gi, "environment_map") == "res://tests/fixtures/qwantani_1k.exr")
    assert(picker.disabled)
    for child: Node in section.find_children("*", "Button", true, false):
        if child.tooltip_text == "Clear environment map and use the flat color":
            child.pressed.emit()
            break
    assert(Inspector.setting(gi, "environment_map") == "")
    assert(not picker.disabled)
    var packed := PackedScene.new()
    assert(packed.pack(scene) == OK)
    var restored := packed.instantiate()
    assert(Inspector.setting(restored.get_node("LightmapGI"), "max_bounces") == 3)
    assert(Inspector.setting(restored.get_node("LightmapGI"), "environment_color") == flat)
    restored.free()
    print("LightmapGI inspector controls and saved settings passed")
    # Let the editor's background file scan complete before closing the test.
    await create_timer(1.0).timeout
    quit()
