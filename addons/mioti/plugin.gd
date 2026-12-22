@tool
extends EditorPlugin

## Adds the `Mioti` autoload while the plugin is enabled, and checks the Web export setup: when the
## plugin is enabled, and from Project > Tools > MIOTI: Check web export.

const WebExport := preload("res://addons/mioti/web_export.gd")
const MENU_ITEM := "MIOTI: Check web export…"

var _dialog: ConfirmationDialog


func _enable_plugin() -> void:
	add_autoload_singleton("Mioti", "res://addons/mioti/mioti.gd")
	_check(false)


func _disable_plugin() -> void:
	remove_autoload_singleton("Mioti")


func _enter_tree() -> void:
	# Version 0.1.0 added the autoload here and removed it on exit, so a project upgraded from it
	# may have lost it.
	if not ProjectSettings.has_setting("autoload/Mioti"):
		add_autoload_singleton("Mioti", "res://addons/mioti/mioti.gd")
	add_tool_menu_item(MENU_ITEM, _check.bind(true))


func _exit_tree() -> void:
	remove_tool_menu_item(MENU_ITEM)
	if _dialog:
		_dialog.queue_free()
		_dialog = null


func _check(report_ready: bool) -> void:
	var presets := _load_presets()
	var found := WebExport.problems(presets, ProjectSettings.get_setting(WebExport.ETC2_ASTC, false))
	if found.is_empty():
		if report_ready:
			_show("MIOTI web export", "The Web export is ready for MIOTI.", "OK", Callable())
		return
	var text := "To run on MIOTI:\n\n• %s\n\nFix this now? The project's Web export presets and the ETC2/ASTC import setting change; nothing else does." % "\n• ".join(found)
	_show("MIOTI web export", text, "Fix", _fix)


func _fix() -> void:
	var presets := _load_presets()
	WebExport.fix_presets(presets)
	var error := presets.save(WebExport.PRESETS_PATH)
	if error != OK:
		_show("MIOTI web export", "Couldn't write export_presets.cfg (%s)." % error_string(error), "OK", Callable())
		return
	ProjectSettings.set_setting(WebExport.ETC2_ASTC, true)
	ProjectSettings.save()
	# The editor reads export_presets.cfg when it starts.
	_show("MIOTI web export", "Done. Restart the editor to load the new export settings.", "Restart now",
			func() -> void: EditorInterface.restart_editor(true))


func _load_presets() -> ConfigFile:
	var presets := ConfigFile.new()
	if FileAccess.file_exists(WebExport.PRESETS_PATH):
		presets.load(WebExport.PRESETS_PATH)
	return presets


func _show(title: String, text: String, ok: String, on_ok: Callable) -> void:
	if _dialog:
		_dialog.hide()
		_dialog.queue_free()
	_dialog = ConfirmationDialog.new()
	_dialog.title = title
	_dialog.dialog_text = text
	_dialog.dialog_autowrap = true
	_dialog.min_size = Vector2i(520, 0)
	_dialog.ok_button_text = ok
	_dialog.get_cancel_button().visible = on_ok.is_valid()
	if on_ok.is_valid():
		_dialog.confirmed.connect(on_ok)
	EditorInterface.get_base_control().add_child(_dialog)
	_dialog.popup_centered()
