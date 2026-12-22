extends Node

## The MIOTI Games SDK for Godot 4, as the autoload `Mioti`.
##
## In a web export it talks to the platform through the JavaScript SDK, which it loads itself. In
## the editor and in other exports it runs in mock mode: saves in `user://mioti_mock.json` and a
## local leaderboard.
##
## Every call returns a Dictionary: `{ "ok": true, "value": ... }` or
## `{ "ok": false, "code": "...", "message": "..." }`. Await it:
##     var result = await Mioti.save(0, "progress")
##
## Rooms: `create_room`, `join_room` and `find_room` give a `MiotiRoom`, and `MiotiMultiplayerPeer`
## runs Godot's high-level multiplayer on one. In mock mode rooms run over ENet on this computer.

const PROTOCOL := 1
const SdkSource := preload("res://addons/mioti/sdk_source.gd")
const JsRoom := preload("res://addons/mioti/js_room.gd")
const LocalRoom := preload("res://addons/mioti/local_room.gd")
const MOCK_PATH := "user://mioti_mock.json"

## The SDK version this addon carries.
var sdk_version: String = SdkSource.SDK_VERSION
## `bridge` inside the platform, `mock` otherwise.
var mode := "mock"

## Emitted after `ready()` resolves.
signal connected(signed_in: bool, display_name: String)
## Emitted for every failed call.
signal failed(method: String, code: String, message: String)

var _glue: JavaScriptObject
var _mock := {"saves": {}, "boards": {}}
var _rooms: Array[MiotiRoom] = []


class _Pending:
	signal finished(result: Dictionary)
	var _callback: JavaScriptObject

	func _init(promise: JavaScriptObject) -> void:
		_callback = JavaScriptBridge.create_callback(_on_done)
		promise.then(_callback)

	func _on_done(args: Array) -> void:
		var parsed = JSON.parse_string(str(args[0]))
		finished.emit(parsed if parsed is Dictionary else {"ok": false, "code": "unavailable", "message": "Bad response."})


func _ready() -> void:
	# Rooms send and receive after the game's own _process, once a frame.
	process_priority = 1000
	if OS.has_feature("web"):
		var source := Marshalls.base64_to_utf8(SdkSource.SOURCE_BASE64)
		JavaScriptBridge.eval("if (!window.Mioti) {" + source + "; window.Mioti = Mioti;}", true)
		_glue = JavaScriptBridge.get_interface("Mioti")
		mode = str(JavaScriptBridge.eval("window.Mioti.getMioti().mode", true))
	else:
		_load_mock()


func ready() -> Dictionary:
	var result := await _call("ready", [])
	if result.ok:
		var player = result.value.get("player")
		connected.emit(result.value.get("signedIn", false), player.get("displayName", "") if player is Dictionary else "")
	return result


func player() -> Dictionary:
	return await _call("player", [])


## `data` is a String or a PackedByteArray.
func save(slot: int, data, expected_version: int = -1) -> Dictionary:
	var options := {} if expected_version < 0 else {"expectedVersion": expected_version}
	return await _call("save", [slot, _encode(data), options])


## `value` is `null` or `{ "meta": {...}, "data": String or PackedByteArray }`.
func load_save(slot: int) -> Dictionary:
	var result := await _call("load", [slot])
	if result.ok and result.value is Dictionary:
		result.value.data = _decode(result.value.data)
	return result


func list_saves() -> Dictionary:
	return await _call("listSaves", [])


func delete_save(slot: int) -> Dictionary:
	return await _call("deleteSave", [slot])


func submit_score(board: String, score: int) -> Dictionary:
	return await _call("submitScore", [board, score])


func get_leaderboard(board: String, limit: int = 10) -> Dictionary:
	return await _call("getLeaderboard", [board, {"limit": limit}])


## Hosts a room. Options: `publicRoom` (true lets `find_room` match it), `maxPlayers` (4, or 6),
## `relayOnly` (always use the relay), and in mock mode `mock_port`. `value` is a `MiotiRoom`.
## Players must be signed in: guests get `unauthenticated`, and the platform asks them to sign in.
func create_room(options: Dictionary = {}) -> Dictionary:
	return await _open_room("create", "", options)


## Joins the room with this code, typed by the player or from `invited_room()`. Fails with
## `not_found`, `full`, `locked`, `host_away`, `duplicate` or `unauthenticated`.
func join_room(code: String, options: Dictionary = {}) -> Dictionary:
	return await _open_room("join", code, options)


## Joins an open public room of this game and build, or fails with `not_found`: then host one.
func find_room(options: Dictionary = {}) -> Dictionary:
	return await _open_room("find", "", options)


## The room code from an invite link the player opened, or null. Opens no connection.
func invited_room() -> Dictionary:
	if not _glue:
		await get_tree().process_frame
		return {"ok": true, "value": null}
	var result: Dictionary = await _Pending.new(_glue.rooms.invited()).finished
	return result


func _open_room(kind: String, code: String, options: Dictionary) -> Dictionary:
	var result: Dictionary
	if _glue:
		var picked := {}
		for key in ["publicRoom", "maxPlayers", "relayOnly"]:
			if options.has(key):
				picked[key] = options[key]
		result = await _Pending.new(_glue.rooms.open(kind, code, JSON.stringify(picked))).finished
		if result.get("ok", false):
			result.value.backend = JsRoom.new(_glue.rooms, float(result.value.handle))
	else:
		result = await LocalRoom.open(kind, options, get_tree())
	if not result.get("ok", false):
		failed.emit(kind + "_room", str(result.get("code", "unavailable")), str(result.get("message", "")))
		return result
	var room := MiotiRoom.new(result.value.backend, result.value, self)
	_rooms.append(room)
	return {"ok": true, "value": room}


## Tells MIOTI what the player is using now: `kbm`, `gamepad` or `touch`. MIOTI fades its own
## fullscreen controls for gamepad and touch players. At most four a second.
func set_input_mode(mode: String) -> Dictionary:
	return await _call("setInputMode", [mode])


## What MIOTI knows about the device before the game reads any input, as `value`:
## `{"touch": bool, "pointer": "coarse" or "fine", "gamepads": int}`.
func input_hint() -> Dictionary:
	var result := await _call("ready", [])
	if not result.ok:
		return result
	var hint: Variant = result.value.get("input")
	return {"ok": true, "value": hint if hint is Dictionary else _local_hint()}


func _local_hint() -> Dictionary:
	var touch := DisplayServer.is_touchscreen_available()
	return {"touch": touch, "pointer": "coarse" if touch else "fine", "gamepads": mini(Input.get_connected_joypads().size(), 16)}


func _process(_delta: float) -> void:
	for room in _rooms.duplicate():
		room._pump()
		if not room.is_open:
			_rooms.erase(room)


func _call(method: String, args: Array) -> Dictionary:
	var result: Dictionary
	if _glue:
		var pending := _Pending.new(_glue.callJson(method, JSON.stringify(args)))
		result = await pending.finished
	else:
		await get_tree().process_frame
		result = _mock_call(method, args)
	if not result.get("ok", false):
		failed.emit(method, str(result.get("code", "unavailable")), str(result.get("message", "")))
	return result


func _encode(data):
	if data is PackedByteArray:
		return {"$bytes": Marshalls.raw_to_base64(data)}
	return str(data)


func _decode(data):
	if data is Dictionary and data.has("$bytes"):
		return Marshalls.base64_to_raw(data["$bytes"])
	return data


# ---- Mock mode ----

func _load_mock() -> void:
	if FileAccess.file_exists(MOCK_PATH):
		var parsed = JSON.parse_string(FileAccess.get_file_as_string(MOCK_PATH))
		if parsed is Dictionary:
			_mock = parsed


func _store_mock() -> void:
	var file := FileAccess.open(MOCK_PATH, FileAccess.WRITE)
	if file:
		file.store_string(JSON.stringify(_mock))


func _mock_size(data) -> int:
	if data is Dictionary and data.has("$bytes"):
		return Marshalls.base64_to_raw(data["$bytes"]).size()
	return str(data).to_utf8_buffer().size()


## The mock's best entry on a board, or an empty Dictionary. Older mock files stored a bare score.
func _mock_best(board: String) -> Dictionary:
	var entry = _mock.boards.get(board)
	if entry is Dictionary:
		return entry
	if entry != null:
		return {"score": int(entry), "achievedAt": "1970-01-01T00:00:00Z"}
	return {}


func _err(code: String, message: String) -> Dictionary:
	return {"ok": false, "code": code, "message": message}


func _mock_call(method: String, args: Array) -> Dictionary:
	var player_info := {"displayName": "Mock Player"}
	match method:
		"ready":
			return {"ok": true, "value": {"protocol": PROTOCOL, "signedIn": true, "player": player_info, "input": _local_hint()}}
		"setInputMode":
			if not str(args[0]) in ["kbm", "gamepad", "touch"]:
				return _err("invalid", "mode must be \"kbm\", \"gamepad\" or \"touch\"")
			return {"ok": true, "value": null}
		"multiplayerShare":
			return {"ok": true, "value": null}
		"multiplayerInviteLink":
			return {"ok": true, "value": null}
		"player":
			return {"ok": true, "value": player_info}
		"save", "load", "deleteSave":
			var slot := int(args[0])
			if slot < 0 or slot > 4:
				return _err("invalid", "slot must be 0 to 4")
			var key := str(slot)
			if method == "load":
				return {"ok": true, "value": _mock.saves.get(key)}
			if method == "deleteSave":
				_mock.saves.erase(key)
				_store_mock()
				return {"ok": true, "value": null}
			var current = _mock.saves.get(key)
			var version := int(current.meta.version) if current else 0
			if args[2].has("expectedVersion") and int(args[2].expectedVersion) != version:
				return _err("version_conflict", "The save changed since it was read.")
			var meta := {"slot": slot, "version": version + 1, "updatedAt": Time.get_datetime_string_from_system(true) + "Z", "sizeBytes": _mock_size(args[1])}
			_mock.saves[key] = {"meta": meta, "data": args[1]}
			_store_mock()
			return {"ok": true, "value": meta}
		"listSaves":
			var metas := []
			for save in _mock.saves.values():
				metas.append(save.meta)
			return {"ok": true, "value": metas}
		"submitScore":
			var board := str(args[0])
			var best := _mock_best(board)
			var score := int(args[1])
			if best and score <= int(best.score):
				return {"ok": true, "value": {"bestScore": int(best.score), "isNewBest": false}}
			_mock.boards[board] = {"score": score, "achievedAt": Time.get_datetime_string_from_system(true) + "Z"}
			_store_mock()
			return {"ok": true, "value": {"bestScore": score, "isNewBest": true}}
		"getLeaderboard":
			var best := _mock_best(str(args[0]))
			if not best:
				return {"ok": true, "value": []}
			return {"ok": true, "value": [{"rank": 1, "displayName": "Mock Player", "score": int(best.score), "achievedAt": best.achievedAt}]}
	return _err("invalid", "Unknown method.")
