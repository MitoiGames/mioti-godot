@tool
extends EditorPlugin

## Registers the `Mioti` autoload while the plugin is enabled.

func _enter_tree() -> void:
	add_autoload_singleton("Mioti", "res://addons/mioti/mioti.gd")


func _exit_tree() -> void:
	remove_autoload_singleton("Mioti")
