@tool
extends EditorPlugin

const MENU := "Bake and Apply Direct Sun"
const EXPORT := "Export Direct Sun Atlas"
const Apply = preload("res://addons/lightmap/apply.gd")
const SceneBake = preload("res://addons/lightmap/scene_bake.gd")

func _enter_tree() -> void:
    add_tool_menu_item(MENU, _bake.bind(true))
    add_tool_menu_item(EXPORT, _bake.bind(false))

func _exit_tree() -> void:
    remove_tool_menu_item(MENU)
    remove_tool_menu_item(EXPORT)

func _bake(apply_result: bool) -> void:
    var root := EditorInterface.get_edited_scene_root()
    if not root or root.scene_file_path.is_empty():
        push_error("Save the scene before baking.")
        return
    var baker := SceneBake.new()
    var result := baker.bake(root)
    if result.is_empty():
        return
    var base := root.scene_file_path.get_basename() + "_sun"
    var err: Error = result.image.save_exr(base + ".exr")
    if err != OK:
        push_error(error_string(err))
        return
    var layout := ConfigFile.new()
    for tile in baker.tiles:
        layout.set_value("tiles", tile.path, tile.rect)
    err = layout.save(base + ".cfg")
    if err != OK:
        push_error(error_string(err))
        return
    print("%s.exr: %d instances, %d seams, RMS %.7f -> %.7f" % [
        base, baker.tiles.size(), result.seams, result.rms_before, result.rms_after])
    if apply_result:
        Apply.apply(root, baker, result.image, get_undo_redo())
    EditorInterface.get_resource_filesystem().scan()
