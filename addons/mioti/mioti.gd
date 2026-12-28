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
## Stats: `report_stats`, `get_stats` and `report_room_result`. The game declares its stats and
## boards in `mioti.json` at the build's root; in mock mode the addon reads `res://mioti.json`.
##
## Rooms: `create_room`, `join_room` and `find_room` give a `MiotiRoom`, and `MiotiMultiplayerPeer`
## runs Godot's high-level multiplayer on one. In mock mode rooms run over ENet on this computer.

const PROTOCOL := 1
const SdkSource := preload("res://addons/mioti/sdk_source.gd")
const JsRoom := preload("res://addons/mioti/js_room.gd")
const LocalRoom := preload("res://addons/mioti/local_room.gd")
const Stats := preload("res://addons/mioti/stats.gd")
const MOCK_PATH := "user://mioti_mock.json"
## Where mock mode reads the game's stats declaration.
const DECLARATION_PATH := "res://mioti.json"

## The SDK version this addon carries.
var sdk_version: String = SdkSource.SDK_VERSION
## `bridge` inside the platform, `mock` in the editor and other exports, `unavailable` on the web when
## the JavaScript SDK couldn't load.
var mode := "mock"

## Emitted after `ready()` resolves.
signal connected(signed_in: bool, display_name: String)
## Emitted for every failed call.
signal failed(method: String, code: String, message: String)

var _glue: JavaScriptObject
var _mock := {"saves": {}, "boards": {}}
var _rooms: Array[MiotiRoom] = []
# Mock mode: the declaration read from DECLARATION_PATH, or null until the first stats call.
var _declaration_path := DECLARATION_PATH
var _declaration: Variant = null
# Mock mode: stat ID -> the aggregate an undeclared stat is kept with, warned about once each.
var _discovered := {}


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
		_load_web_sdk()
		_glue = JavaScriptBridge.get_interface("Mioti")
		if _glue:
			mode = str(_glue.getMioti().mode)
		else:
			# Never fall back to mock mode on the web: saves and rooms would silently stay in
			# this browser, and rooms would try ENet, which browsers can't run.
			mode = "unavailable"
			push_error("MIOTI: the JavaScript SDK didn't load, so every call fails with `unavailable`.")
	else:
		_load_mock()


## Adds the embedded JavaScript SDK to the page as an inline script. Never `eval`: MIOTI's game
## pages allow inline scripts but not `eval`, so `JavaScriptBridge.eval` would be blocked.
func _load_web_sdk() -> void:
	var window := JavaScriptBridge.get_interface("window")
	if window == null or window.Mioti != null:
		return
	var document := JavaScriptBridge.get_interface("document")
	var script: JavaScriptObject = document.createElement("script")
	var source := Marshalls.base64_to_utf8(SdkSource.SOURCE_BASE64)
	script.text = "if (!window.Mioti) {" + source + "; window.Mioti = Mioti;}"
	document.head.appendChild(script)


## True on the web when the JavaScript SDK couldn't load. Every call then fails instead of using mock mode.
func _web_unavailable() -> bool:
	return OS.has_feature("web") and not _glue


const _UNAVAILABLE := {"ok": false, "code": "unavailable",
		"message": "MIOTI couldn't load in this page. Reload, or check the browser console."}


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


## Reports what happened in a match, as `{"kills": 7, "match-won": true}`: 1 to 16 stats declared
## in `mioti.json`, each an int from 0 to 2^53 - 1 or, for a `streak`, a bool. MIOTI adds them up and
## moves the boards they feed. `value` is `{"stats": {id: {"value": int, "current": int}}}` for every
## stat the player has, `current` only on streaks. Guests get `unauthenticated`, and a session that
## opened a room gets `invalid`, as scores do.
func report_stats(stats: Dictionary) -> Dictionary:
	var problem := Stats.shape_problem(stats)
	if problem:
		return await _refuse("reportStats", problem)
	return _stats_result(await _call("reportStats", [Stats.normalized(stats)]))


## The player's own stats, as `report_stats` gives them.
func get_stats() -> Dictionary:
	return _stats_result(await _call("getStats", []))


## For a host, what each seat did in a room's match: `[{"seat": id, "stats": {...}}]`, 1 to 16.
## Not available yet: always fails with `not_supported`.
func report_room_result(results: Array) -> Dictionary:
	var problem := Stats.results_problem(results)
	if problem:
		return await _refuse("reportRoomResult", problem)
	return await _call("reportRoomResult", [Stats.normalized_results(results)])


func _stats_result(result: Dictionary) -> Dictionary:
	if result.get("ok", false):
		result.value = Stats.as_ints(result.value)
	return result


## Fails a call the addon refused before sending it, a frame later, as any other call fails.
func _refuse(method: String, message: String) -> Dictionary:
	await get_tree().process_frame
	failed.emit(method, "invalid", message)
	return _err("invalid", message)


## Hosts a room. Options: `publicRoom` (true lets `find_room` match it), `maxPlayers` (4, or 6),
## `queue` plus `capacity` (2 or 4) for named matchmaking, `relayOnly` (always use the relay), and in
## mock mode `mock_port`. Queued rooms must be public and don't use `maxPlayers`. `value` is a
## `MiotiRoom`.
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
		if _web_unavailable():
			failed.emit("invited_room", _UNAVAILABLE.code, _UNAVAILABLE.message)
			return _UNAVAILABLE.duplicate()
		return {"ok": true, "value": null}
	var result: Dictionary = await _Pending.new(_glue.rooms.invited()).finished
	return result


func _open_room(kind: String, code: String, options: Dictionary) -> Dictionary:
	var result: Dictionary
	if _glue:
		var picked := {}
		for key in ["publicRoom", "maxPlayers", "queue", "capacity", "relayOnly"]:
			if options.has(key):
				picked[key] = options[key]
		result = await _Pending.new(_glue.rooms.open(kind, code, JSON.stringify(picked))).finished
		if result.get("ok", false):
			result.value.backend = JsRoom.new(_glue.rooms, float(result.value.handle))
	elif _web_unavailable():
		await get_tree().process_frame
		result = _UNAVAILABLE.duplicate()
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
	elif _web_unavailable():
		await get_tree().process_frame
		result = _UNAVAILABLE.duplicate()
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
			var fed := _mock_board(board)
			if fed:
				return _err("invalid", "`%s` is fed by the stat `%s`; report stats instead." % [board, fed.stat])
			var best := _mock_best(board)
			var score := int(args[1])
			if best and score <= int(best.score):
				return {"ok": true, "value": {"bestScore": int(best.score), "isNewBest": false}}
			_mock.boards[board] = {"score": score, "achievedAt": Time.get_datetime_string_from_system(true) + "Z"}
			_store_mock()
			return {"ok": true, "value": {"bestScore": score, "isNewBest": true}}
		"getLeaderboard":
			var fed := _mock_board(str(args[0]))
			if fed:
				return {"ok": true, "value": _mock_board_entries(fed)}
			var best := _mock_best(str(args[0]))
			if not best:
				return {"ok": true, "value": []}
			return {"ok": true, "value": [{"rank": 1, "displayName": "Mock Player", "score": int(best.score), "achievedAt": best.achievedAt}]}
		"reportStats":
			return _mock_report(args[0])
		"getStats":
			var declaration := _mock_declaration()
			if not declaration.ok:
				return _err("invalid", declaration.reason)
			return {"ok": true, "value": Stats.result(_mock_stats())}
		"reportRoomResult":
			return _err("not_supported", "Room results can't be reported yet.")
	return _err("invalid", "Unknown method.")


## The declaration from `res://mioti.json`, read once. With no file, every stat is undeclared.
func _mock_declaration() -> Dictionary:
	if _declaration is Dictionary:
		return _declaration
	if not FileAccess.file_exists(_declaration_path):
		_declaration = {"ok": true, "missing": true, "stats": {}, "boards": []}
		return _declaration
	_declaration = Stats.parse(FileAccess.get_file_as_string(_declaration_path))
	if _declaration.ok:
		var registry: Dictionary = _mock_stats().aggregates
		var problem := Stats.registry_problem(_declaration.stats, registry)
		if problem:
			_declaration = {"ok": false, "reason": problem + " (in mock mode, delete %s to start over)" % MOCK_PATH}
		else:
			for id: String in _declaration.stats:
				registry[id] = _declaration.stats[id].aggregate
			_store_mock()
			for key: String in _declaration.unknown:
				push_warning("MIOTI: %s has an unknown top-level field \"%s\"; it's ignored." % [_declaration_path, key])
	if not _declaration.ok:
		push_error("MIOTI: %s is refused, so every stats report fails: %s" % [_declaration_path, _declaration.reason])
	return _declaration


## The mock's stats store: `{"values", "current", "at", "aggregates"}`. Older mock files have none.
func _mock_stats() -> Dictionary:
	var store: Variant = _mock.get("stats")
	if not store is Dictionary:
		store = {}
		_mock.stats = store
	for key in ["values", "current", "at", "aggregates"]:
		if not store.get(key) is Dictionary:
			store[key] = {}
	return store


## The declared board with this ID, or an empty Dictionary.
func _mock_board(board: String) -> Dictionary:
	var declaration := _mock_declaration()
	if declaration.ok:
		for declared: Dictionary in declaration.boards:
			if declared.id == board:
				return declared
	return {}


## A declared board's entries: the mock player's stored value, once it's above 0 on a higher-first
## board or after the first report on a lower-first one.
func _mock_board_entries(board: Dictionary) -> Array:
	var store := _mock_stats()
	if not store.values.has(board.stat):
		return []
	var value := int(store.values[board.stat])
	var aggregate: String = _mock_declaration().stats[board.stat].aggregate
	if value <= 0 and not Stats.lower_first(aggregate):
		return []
	return [{"rank": 1, "displayName": "Mock Player", "score": value, "achievedAt": str(store.at.get(board.stat, "1970-01-01T00:00:00Z"))}]


func _mock_report(stats: Dictionary) -> Dictionary:
	var declaration := _mock_declaration()
	if not declaration.ok:
		return _err("invalid", declaration.reason)
	var aggregates := {}
	for id: String in stats:
		var value: Variant = stats[id]
		var stat: Variant = declaration.stats.get(id)
		if stat == null:
			stat = {"aggregate": _discover(id, value, declaration.has("missing")), "maximum": Stats.MAX_VALUE}
		var problem := Stats.value_problem(id, value, stat)
		if problem:
			return _err("invalid", problem)
		aggregates[id] = stat.aggregate
	var store := _mock_stats()
	var now := Time.get_datetime_string_from_system(true) + "Z"
	for id: String in stats:
		if Stats.apply(store, id, aggregates[id], stats[id]):
			store.at[id] = now
	_store_mock()
	return {"ok": true, "value": Stats.result(store)}


## The aggregate the mock keeps an undeclared stat with, warning once per stat with a declaration
## to paste. The platform refuses undeclared stats.
func _discover(id: String, value: Variant, no_file: bool) -> String:
	if _discovered.has(id):
		return _discovered[id]
	var aggregate := "streak" if value is bool else "sum"
	_discovered[id] = aggregate
	var entry := Stats.suggestion(id, value)
	var advice := "There's no %s, so MIOTI will refuse every stats report. Create it, for example:\n{ \"mioti\": 1, \"stats\": { %s } }" % [_declaration_path, entry]
	if not no_file:
		advice = "MIOTI will refuse it. Add it to \"stats\" in %s, for example:\n%s" % [_declaration_path, entry]
	var others := ", ".join(Stats.AGGREGATES.filter(func(other: String) -> bool: return other != aggregate))
	push_warning("MIOTI: the stat \"%s\" isn't declared. %s\nThe mock adds it up as a %s; the other aggregates are %s." % [id, advice, aggregate, others])
	return aggregate
