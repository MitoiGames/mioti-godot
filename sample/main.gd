extends Control

## Saves, loads, submits a score and reads the leaderboard, showing each result.

@onready var _log: Label = $Log


func _ready() -> void:
	var rooms := Button.new()
	rooms.text = "Open the rooms demo"
	rooms.position = Vector2(16, 400)
	rooms.pressed.connect(func() -> void: get_tree().change_scene_to_file("res://sample/rooms.tscn"))
	add_child(rooms)
	_line("mode: %s, sdk %s" % [Mioti.mode, Mioti.sdk_version])
	_line("ready: %s" % _show(await Mioti.ready()))
	_line("save: %s" % _show(await Mioti.save(0, "hello")))
	_line("load: %s" % _show(await Mioti.load_save(0)))
	_line("binary: %s" % _show(await Mioti.save(1, PackedByteArray([1, 2, 3]))))
	_line("score: %s" % _show(await Mioti.submit_score("main", 42)))
	_line("leaderboard: %s" % _show(await Mioti.get_leaderboard("main")))


func _show(result: Dictionary) -> String:
	return str(result.value) if result.ok else "error " + str(result.code)


func _line(text: String) -> void:
	_log.text += text + "\n"
	print(text)
