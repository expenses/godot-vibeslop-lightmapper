@tool
extends EditorPlugin

const MENU := "Bake and Apply Sun Lightmap"
const Apply = preload("res://addons/lightmap/apply.gd")
const SceneBake = preload("res://addons/lightmap/scene_bake.gd")

func _enter_tree() -> void:
    add_tool_menu_item(MENU, _bake)

func _exit_tree() -> void:
    remove_tool_menu_item(MENU)

func _bake() -> void:
    var root := EditorInterface.get_edited_scene_root()
    if not root or root.scene_file_path.is_empty():
        push_error("Save the scene before baking.")
        return
    var baker := SceneBake.new()
    baker.sun.max_bounces = int(ProjectSettings.get_setting("lightmap/max_bounces", 1))
    baker.sun.sample_count = int(ProjectSettings.get_setting("lightmap/max_samples", 512))
    baker.sun.min_samples = int(ProjectSettings.get_setting("lightmap/min_samples", 64))
    baker.sun.relative_error = float(ProjectSettings.get_setting("lightmap/relative_error", 0.05))
    baker.sun.environment_path = str(ProjectSettings.get_setting("lightmap/environment_map", ""))
    var result := baker.bake(root)
    if result.is_empty():
        return
    print("%d instances, %d seams, RMS %.7f -> %.7f" % [
        baker.tiles.size(), result.seams, result.rms_before, result.rms_after])
    Apply.apply(root, baker, result.image, get_undo_redo())
    EditorInterface.get_resource_filesystem().scan()
