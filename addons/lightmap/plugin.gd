@tool
extends EditorPlugin

const Apply = preload("res://addons/lightmap/apply.gd")
const SceneBake = preload("res://addons/lightmap/scene_bake.gd")
const Inspector = preload("res://addons/lightmap/inspector.gd")
var inspector: EditorInspectorPlugin

func _enter_tree() -> void:
    inspector = Inspector.new()
    inspector.editor_plugin = self
    add_inspector_plugin(inspector)

func _exit_tree() -> void:
    remove_inspector_plugin(inspector)

func bake_lightmap(gi: LightmapGI) -> void:
    var root := EditorInterface.get_edited_scene_root()
    if not root or root.scene_file_path.is_empty():
        push_error("Save the scene before baking.")
        return
    var nodes := root.find_children("*", "LightmapGI", true, false)
    if root is LightmapGI:
        nodes.append(root)
    if nodes.size() != 1 or nodes[0] != gi:
        push_error("Bake using the single LightmapGI node in the edited scene.")
        return
    var baker := SceneBake.new()
    baker.sun.max_bounces = int(Inspector.setting(gi, "max_bounces"))
    baker.sun.sample_count = int(Inspector.setting(gi, "max_samples"))
    baker.sun.min_samples = int(Inspector.setting(gi, "min_samples"))
    baker.sun.relative_error = float(Inspector.setting(gi, "relative_error"))
    baker.sun.environment_path = str(Inspector.setting(gi, "environment_map"))
    baker.sun.environment_color = Inspector.setting(gi, "environment_color")
    if baker.sun.min_samples > baker.sun.sample_count:
        push_error("Minimum rays per texel must not exceed maximum rays per texel.")
        return
    var result := baker.bake(root)
    if result.is_empty():
        return
    print("%d instances, %d seams, RMS %.7f -> %.7f" % [
        baker.tiles.size(), result.seams, result.rms_before, result.rms_after])
    Apply.apply(root, baker, result.image, get_undo_redo())
    EditorInterface.get_resource_filesystem().scan()
