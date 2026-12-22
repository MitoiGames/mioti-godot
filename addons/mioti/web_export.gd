@tool
extends RefCounted

## Checks a project's Web export setup against what MIOTI can run, and fixes it.
##
## MIOTI serves games from an origin that isn't cross-origin isolated, so Web exports must not use
## threads. Godot also refuses Web exports unless ETC2/ASTC texture compression is imported.

const PRESETS_PATH := "res://export_presets.cfg"
const ETC2_ASTC := "rendering/textures/vram_compression/import_etc2_astc"

## A Web preset that runs on MIOTI, as `export_presets.cfg` stores it.
const PRESET := {
	"name": "Web",
	"platform": "Web",
	"runnable": true,
	"dedicated_server": false,
	"custom_features": "",
	"export_filter": "all_resources",
	"include_filter": "",
	"exclude_filter": "",
	"export_path": "build/web/index.html",
	"encryption_include_filters": "",
	"encryption_exclude_filters": "",
	"encrypt_pck": false,
	"encrypt_directory": false,
	"script_export_mode": 2,
}
const OPTIONS := {
	"custom_template/debug": "",
	"custom_template/release": "",
	"variant/extensions_support": false,
	"variant/thread_support": false,
	"vram_texture_compression/for_desktop": true,
	"vram_texture_compression/for_mobile": true,
	"html/export_icon": true,
	"html/custom_html_shell": "",
	"html/head_include": "",
	"html/canvas_resize_policy": 2,
	"html/focus_canvas_on_start": true,
	"html/experimental_virtual_keyboard": false,
	"progressive_web_app/enabled": false,
}


## Section names (`preset.N`) of every Web preset.
static func web_presets(presets: ConfigFile) -> PackedStringArray:
	var found := PackedStringArray()
	for section in presets.get_sections():
		if _is_preset(section) and presets.get_value(section, "platform", "") == "Web":
			found.append(section)
	return found


## What stops this project's Web export from running on MIOTI, one sentence each. Empty when it's
## ready.
static func problems(presets: ConfigFile, etc2_astc: bool) -> PackedStringArray:
	var found := PackedStringArray()
	var web := web_presets(presets)
	if web.is_empty():
		found.append("There's no Web export preset.")
	for section in web:
		var name := str(presets.get_value(section, "name", section))
		if presets.get_value(section + ".options", "variant/thread_support", false):
			found.append("The \"%s\" preset uses threads, which MIOTI can't serve." % name)
		if not presets.get_value(section + ".options", "vram_texture_compression/for_mobile", false):
			found.append("The \"%s\" preset doesn't export ETC2/ASTC textures, which phones need." % name)
	if not etc2_astc:
		found.append("ETC2/ASTC texture import is off, so Godot refuses Web exports.")
	return found


## Turns threads off and mobile textures on in every Web preset, or adds a Web preset if there's
## none. Leaves every other preset and option as it was.
static func fix_presets(presets: ConfigFile) -> void:
	var web := web_presets(presets)
	for section in web:
		presets.set_value(section + ".options", "variant/thread_support", false)
		presets.set_value(section + ".options", "vram_texture_compression/for_mobile", true)
	if not web.is_empty():
		return
	var index := 0
	while presets.has_section("preset.%d" % index):
		index += 1
	var section := "preset.%d" % index
	for key in PRESET:
		presets.set_value(section, key, PRESET[key])
	for key in OPTIONS:
		presets.set_value(section + ".options", key, OPTIONS[key])


static func _is_preset(section: String) -> bool:
	return section.begins_with("preset.") and section.trim_prefix("preset.").is_valid_int()
