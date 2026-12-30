@tool
extends EditorInspectorPlugin

const DEFAULTS := {
    "max_bounces": 1,
    "max_samples": 512,
    "min_samples": 64,
    "relative_error": 0.05,
    "environment_map": "",
    "environment_color": Color.BLACK,
}
const PREFIX := "_standalone_lightmap_"
var editor_plugin: EditorPlugin

static func setting(gi: LightmapGI, name: String) -> Variant:
    return gi.get_meta(PREFIX + name, DEFAULTS[name])

func _can_handle(object: Object) -> bool:
    return object is LightmapGI

func _set_setting(value: Variant, gi: LightmapGI, name: String) -> void:
    var key := PREFIX + name
    if setting(gi, name) == value:
        return
    var undo := editor_plugin.get_undo_redo()
    undo.create_action("Change lightmap " + name.replace("_", " "), UndoRedo.MERGE_ENDS, gi)
    undo.add_do_method(gi, "set_meta", key, value)
    if gi.has_meta(key):
        undo.add_undo_method(gi, "set_meta", key, gi.get_meta(key))
    else:
        undo.add_undo_method(gi, "remove_meta", key)
    undo.commit_action()

func _row(parent: VBoxContainer, label: String, control: Control) -> void:
    var row := HBoxContainer.new()
    var title := Label.new()
    title.text = label
    title.custom_minimum_size.x = 110
    row.add_child(title)
    control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    row.add_child(control)
    parent.add_child(row)

func _spin(parent: VBoxContainer, gi: LightmapGI, name: String, label: String,
        minimum: float, maximum: float, step: float) -> SpinBox:
    var spin := SpinBox.new()
    spin.min_value = minimum
    spin.max_value = maximum
    spin.step = step
    spin.value = setting(gi, name)
    spin.value_changed.connect(func(value: float): _set_setting(int(value) if step == 1 else value, gi, name))
    _row(parent, label, spin)
    return spin

func _parse_end(object: Object) -> void:
    var gi := object as LightmapGI
    var section := FoldableContainer.new()
    section.title = "Standalone Lightmapper"
    var content := VBoxContainer.new()
    section.add_child(content)
    _spin(content, gi, "max_bounces", "Bounces", 0, 5, 1)
    _spin(content, gi, "min_samples", "Min rays/texel", 1, 65536, 1)
    _spin(content, gi, "max_samples", "Max rays/texel", 1, 65536, 1)
    var error := _spin(content, gi, "relative_error", "Relative error", 0, 1, 0.005)
    error.tooltip_text = "95% confidence target. Set to 0 to use the full ray budget."

    var path_controls := HBoxContainer.new()
    var path := LineEdit.new()
    path.text = setting(gi, "environment_map")
    path.placeholder_text = "None — use flat color"
    path.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    path_controls.add_child(path)
    var browse := Button.new()
    browse.text = "..."
    browse.tooltip_text = "Choose a linear HDR equirectangular EXR"
    path_controls.add_child(browse)
    var clear := Button.new()
    clear.text = "×"
    clear.tooltip_text = "Clear environment map and use the flat color"
    path_controls.add_child(clear)
    _row(content, "HDR EXR", path_controls)

    var picker := ColorPickerButton.new()
    picker.edit_alpha = false
    picker.color = setting(gi, "environment_color")
    picker.disabled = not path.text.is_empty()
    picker.tooltip_text = "Used when HDR EXR is empty; black means no environment."
    picker.color_changed.connect(func(color: Color): _set_setting(color, gi, "environment_color"))
    _row(content, "Flat environment", picker)

    var update_path := func(new_path: String) -> void:
        _set_setting(new_path, gi, "environment_map")
        path.text = new_path
        picker.disabled = not new_path.is_empty()
    path.text_submitted.connect(update_path)
    path.focus_exited.connect(func(): update_path.call(path.text))
    clear.pressed.connect(func(): update_path.call(""))
    var dialog := EditorFileDialog.new()
    dialog.access = EditorFileDialog.ACCESS_RESOURCES
    dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
    dialog.add_filter("*.exr", "HDR EXR")
    content.add_child(dialog)
    dialog.file_selected.connect(update_path)
    browse.pressed.connect(func(): dialog.popup_centered_ratio())

    var bake := Button.new()
    bake.text = "Bake and Apply with Standalone Lightmapper"
    bake.tooltip_text = "Uses these settings, not Godot's built-in LightmapGI bake settings."
    bake.pressed.connect(func(): editor_plugin.bake_lightmap(gi))
    content.add_child(bake)
    add_custom_control(section)
