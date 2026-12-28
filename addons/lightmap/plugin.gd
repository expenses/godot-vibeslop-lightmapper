@tool
extends EditorPlugin

const MENU := "Bake Face Normals"
var dialog: EditorFileDialog
var mesh: ArrayMesh

func _enter_tree() -> void:
    add_tool_menu_item(MENU, _choose_output)
    dialog = EditorFileDialog.new()
    dialog.file_mode = EditorFileDialog.FILE_MODE_SAVE_FILE
    dialog.access = EditorFileDialog.ACCESS_RESOURCES
    dialog.add_filter("*.exr", "Normal atlas")
    dialog.file_selected.connect(_bake)
    add_child(dialog)

func _exit_tree() -> void:
    remove_tool_menu_item(MENU)
    dialog.queue_free()

func _choose_output() -> void:
    var nodes := EditorInterface.get_selection().get_selected_nodes()
    if nodes.size() != 1 or not nodes[0] is MeshInstance3D or not nodes[0].mesh is ArrayMesh:
        push_error("Select one MeshInstance3D with an ArrayMesh.")
        return
    mesh = nodes[0].mesh
    dialog.current_file = str(nodes[0].name) + "_normals.exr"
    dialog.popup_centered_ratio(0.6)

func _bake(path: String) -> void:
    var result := FaceNormalBaker.bake(mesh, Vector2i.ZERO)
    if result.is_empty():
        return
    var err: Error = result.image.save_exr(path)
    if err != OK:
        push_error(error_string(err))
        return
    print("%s: %d seams, bilinear RMS %.7f -> %.7f" % [path, result.seams, result.rms_before, result.rms_after])
    EditorInterface.get_resource_filesystem().scan()
