extends Node

## Headless checks of the addon in mock mode. Run from the repository root:
##     godot --headless --path . --import
##     godot --headless --path . res://tests/run.tscn
## Exits with 0 when every check passes, 1 otherwise.

const SdkSource := preload("res://addons/mioti/sdk_source.gd")
const WebExport := preload("res://addons/mioti/web_export.gd")
const Echo := preload("res://tests/echo.gd")
const Stats := preload("res://addons/mioti/stats.gd")
const PORT := 24689

var _failures := 0


func _ready() -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Mioti.MOCK_PATH))
	Mioti._mock = {"saves": {}, "boards": {}}
	await _run()
	await _stats()
	_declarations()
	_web_export()
	await _rooms()
	await _multiplayer_peer()
	print("%s" % ("All checks passed" if _failures == 0 else "%d checks failed" % _failures))
	get_tree().quit(1 if _failures else 0)


func _run() -> void:
	_expect(Mioti.mode == "mock", "mock mode outside the web")
	_expect(Mioti.sdk_version == SdkSource.SDK_VERSION, "sdk_version comes from the embedded SDK")
	var source := Marshalls.base64_to_raw(SdkSource.SOURCE_BASE64)
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(source)
	_expect(hashing.finish().hex_encode() == SdkSource.SDK_SHA256, "embedded SDK matches its pinned SHA-256")

	var ready := await Mioti.ready()
	_expect(ready.ok and ready.value.signedIn, "ready() resolves signed in")
	var hint := await Mioti.input_hint()
	_expect(hint.ok and hint.value.pointer in ["coarse", "fine"] and hint.value.gamepads >= 0, "input_hint() describes the device")
	_expect((await Mioti.set_input_mode("gamepad")).ok, "set_input_mode() takes gamepad")
	_expect((await Mioti.set_input_mode("mouse")).code == "invalid", "set_input_mode() refuses anything else")

	var saved := await Mioti.save(0, "hello")
	_expect(saved.ok and saved.value.version == 1, "save() returns version 1")
	var loaded := await Mioti.load_save(0)
	_expect(loaded.ok and loaded.value.data == "hello", "load_save() returns the string")

	var bytes := PackedByteArray([0, 1, 2, 255])
	await Mioti.save(1, bytes)
	loaded = await Mioti.load_save(1)
	_expect(loaded.ok and loaded.value.data == bytes, "binary saves round-trip")

	var conflict := await Mioti.save(0, "again", 5)
	_expect(not conflict.ok and conflict.code == "version_conflict", "a stale expected_version conflicts")
	var updated := await Mioti.save(0, "again", 1)
	_expect(updated.ok and updated.value.version == 2, "a current expected_version saves")

	var bad := await Mioti.save(5, "x")
	_expect(not bad.ok and bad.code == "invalid", "slot 5 is invalid")

	var listed := await Mioti.list_saves()
	_expect(listed.ok and listed.value.size() == 2, "list_saves() lists both slots")
	await Mioti.delete_save(1)
	loaded = await Mioti.load_save(1)
	_expect(loaded.ok and loaded.value == null, "delete_save() removes the slot")

	var first := await Mioti.submit_score("main", 42)
	_expect(first.ok and first.value.isNewBest, "the first score is a new best")
	var lower := await Mioti.submit_score("main", 10)
	_expect(lower.ok and not lower.value.isNewBest and lower.value.bestScore == 42, "a lower score keeps the best")
	var top := await Mioti.get_leaderboard("main")
	_expect(top.ok and top.value.size() == 1 and top.value[0].score == 42, "the leaderboard shows the best")
	_expect(top.ok and Time.get_unix_time_from_datetime_string(str(top.value[0].achievedAt)) > 0, "achievedAt is a timestamp")


## Points the mock at a declaration and forgets what it read and warned about.
func _use_declaration(path: String) -> void:
	Mioti._declaration_path = path
	Mioti._declaration = null
	Mioti._discovered = {}


func _value(result: Dictionary, id: String) -> Variant:
	return result.value.stats[id].value if result.ok and result.value.stats.has(id) else null


func _stats() -> void:
	Mioti._mock.erase("stats")
	_use_declaration("res://tests/stats/mioti.json")
	var failures := []
	var on_failed := func(method: String, code: String, _message: String) -> void: failures.append([method, code])
	Mioti.failed.connect(on_failed)

	_expect((await Mioti.report_stats({})).code == "invalid", "report_stats() refuses no stats")
	var many := {}
	for i in 17:
		many["s%d" % i] = 1
	_expect((await Mioti.report_stats(many)).code == "invalid", "report_stats() refuses more than 16 stats")
	_expect((await Mioti.report_stats({"Kills": 1})).code == "invalid", "stat IDs must match the pattern")
	_expect((await Mioti.report_stats({"kills\n": 1})).code == "invalid", "a stat ID can't end in a newline")
	_expect((await Mioti.report_stats({"kills": -1})).code == "invalid", "a negative value is refused")
	_expect((await Mioti.report_stats({"kills": 1.5})).code == "invalid", "a float is refused")
	_expect((await Mioti.report_stats({"kills": Stats.MAX_VALUE + 1})).code == "invalid", "a value over 2^53 - 1 is refused")
	_expect((await Mioti.report_stats({"kills": "7"})).code == "invalid", "a string value is refused")
	_expect(failures.size() == 8 and failures[0] == ["reportStats", "invalid"], "refused calls emit failed")

	var first := await Mioti.report_stats({"kills": 7, &"match-won": true, "fastest-exfil-ms": 5000, "best-round": 3, "level": 4})
	_expect(first.ok and _value(first, "kills") == 7, "a sum starts at the first report")
	_expect(first.ok and first.value.stats["match-won"] == {"value": 1, "current": 1}, "a streak starts at 1, with current")
	_expect(first.ok and not first.value.stats.kills.has("current"), "only streaks carry current")
	_expect(first.ok and typeof(_value(first, "kills")) == TYPE_INT, "values are ints")
	var second := await Mioti.report_stats({"kills": 5, "match-won": true, "fastest-exfil-ms": 9000, "best-round": 2, "level": 2})
	_expect(_value(second, "kills") == 12, "sum adds")
	_expect(_value(second, "match-won") == 2, "streak counts up")
	_expect(_value(second, "fastest-exfil-ms") == 5000, "min keeps the smaller")
	_expect(_value(second, "best-round") == 3, "max keeps the larger")
	_expect(_value(second, "level") == 2, "last keeps the latest")
	var lost := await Mioti.report_stats({"match-won": false, "fastest-exfil-ms": 3000})
	_expect(lost.ok and lost.value.stats["match-won"] == {"value": 2, "current": 0}, "false resets current and keeps the best streak")
	_expect(_value(lost, "fastest-exfil-ms") == 3000, "min takes a lower value")
	_expect(_value(lost, "kills") == 12, "the result holds every stat")

	failures.clear()
	var over := await Mioti.report_stats({"kills": 41})
	_expect(over.code == "invalid" and "at most 40" in over.message, "a value over the stat's maximum is refused")
	_expect((await Mioti.report_stats({"match-won": 1})).code == "invalid", "a streak takes only a bool")
	_expect((await Mioti.report_stats({"kills": true})).code == "invalid", "a sum takes only a number")
	_expect((await Mioti.report_stats({"kills": 1, "match-won": 3})).code == "invalid", "one bad entry refuses the report")
	_expect(failures.size() == 4, "refused reports emit failed")
	var stats := await Mioti.get_stats()
	_expect(stats.ok and _value(stats, "kills") == 12, "get_stats() reads the stats, and a refused report changed nothing")

	var kills := await Mioti.get_leaderboard("kills")
	_expect(kills.ok and kills.value.size() == 1 and kills.value[0].score == 12, "a declared board shows the stored value")
	_expect(kills.ok and Time.get_unix_time_from_datetime_string(str(kills.value[0].achievedAt)) > 0, "a declared board has achievedAt")
	var fastest := await Mioti.get_leaderboard("fastest-exfil")
	_expect(fastest.ok and fastest.value.size() == 1 and fastest.value[0].score == 3000, "a min board shows the lowest value")
	_expect((await Mioti.get_leaderboard("win-streak")).value[0].score == 2, "a streak board shows the best streak")
	_expect((await Mioti.get_leaderboard("rounds-won")).value.is_empty(), "a board whose stat was never reported is empty")
	await Mioti.report_stats({"rounds-won": 0})
	_expect((await Mioti.get_leaderboard("rounds-won")).value.is_empty(), "a higher-first board lists nobody at 0")
	var fed := await Mioti.submit_score("kills", 5)
	_expect(fed.code == "invalid" and fed.message == "`kills` is fed by the stat `kills`; report stats instead.", "submit_score() refuses a declared board")
	_expect((await Mioti.submit_score("main", 50)).ok, "submit_score() still takes other boards")

	var found := await Mioti.report_stats({"headshots": 3})
	_expect(found.ok and _value(found, "headshots") == 3, "an undeclared stat is accepted in mock mode")
	_expect(Mioti._discovered == {"headshots": "sum"}, "an undeclared stat is discovered once")
	_expect((await Mioti.report_stats({"headshots": true})).code == "invalid", "a discovered sum takes only numbers")
	_expect(Stats.suggestion("headshots", 3) == "\"headshots\": { \"aggregate\": \"sum\" }", "the warning suggests a sum for a number")
	_expect(Stats.suggestion("won", true) == "\"won\": { \"aggregate\": \"streak\" }", "the warning suggests a streak for a bool")

	Mioti._load_mock()
	stats = await Mioti.get_stats()
	_expect(stats.ok and typeof(_value(stats, "kills")) == TYPE_INT and _value(stats, "kills") == 12, "stats survive a reload, as ints")
	_expect(Stats.as_ints({"stats": {"a": {"value": 3.0, "current": 1.0}}}) == {"stats": {"a": {"value": 3, "current": 1}}}, "results from the browser become ints")

	var room := await Mioti.report_room_result([{"seat": "host", "stats": {"kills": 1}}])
	_expect(room.code == "not_supported", "report_room_result() isn't supported yet")
	_expect((await Mioti.report_room_result([])).code == "invalid", "report_room_result() needs a result")
	_expect((await Mioti.report_room_result([{"seat": "", "stats": {"kills": 1}}])).code == "invalid", "a result needs a seat")
	_expect((await Mioti.report_room_result([{"seat": "host", "stats": {"kills": -1}}])).code == "invalid", "a result's stats are checked")

	_use_declaration("res://tests/stats/changed.json")
	var changed := await Mioti.report_stats({"kills": 1})
	_expect(changed.code == "invalid" and "`kills` was declared as `sum` by an earlier build" in changed.message, "an aggregate can't change between builds")
	_expect((await Mioti.get_stats()).code == "invalid", "a refused declaration refuses get_stats() too")
	_expect((await Mioti.submit_score("kills", 1)).ok, "with a refused declaration, no board is declared")

	_use_declaration("res://tests/stats/none.json")
	var none := await Mioti.report_stats({"won": true})
	_expect(none.ok and none.value.stats.won == {"value": 1, "current": 1}, "with no mioti.json, stats are discovered")
	_expect(Mioti._discovered == {"won": "streak"}, "a bool is discovered as a streak")

	Mioti.failed.disconnect(on_failed)
	_use_declaration(Mioti.DECLARATION_PATH)


func _declared(stats: String, boards: String = "") -> Dictionary:
	var text := "{\"mioti\": 1, \"stats\": %s%s}" % [stats, ", \"boards\": " + boards if boards else ""]
	return Stats.parse(text)


func _declarations() -> void:
	var example := Stats.parse(FileAccess.get_file_as_string("res://tests/stats/mioti.json"))
	_expect(example.ok and example.boards.size() == 4 and example.boards[3].format == "duration", "the design's example is accepted")
	_expect(example.ok and example.stats.kills.maximum == 40 and example.stats.level.maximum == Stats.MAX_VALUE, "maximum defaults to 2^53 - 1")
	_expect(example.ok and example.unknown == ["later"], "unknown top-level fields are ignored and listed")
	_expect(example.ok and example.boards[0].format == "number", "format defaults to number")
	var bad := {
		"not JSON": Stats.parse("{"),
		"not an object": Stats.parse("[]"),
		"mioti not 1": Stats.parse("{\"mioti\": 2, \"stats\": {\"a\": {\"aggregate\": \"sum\"}}}"),
		"no stats": _declared("{}"),
		"a bad stat ID": _declared("{\"A\": {\"aggregate\": \"sum\"}}"),
		"an unknown aggregate": _declared("{\"a\": {\"aggregate\": \"avg\"}}"),
		"an unknown stat field": _declared("{\"a\": {\"aggregate\": \"sum\", \"x\": 1}}"),
		"a maximum on a streak": _declared("{\"a\": {\"aggregate\": \"streak\", \"maximum\": 3}}"),
		"a maximum of 0": _declared("{\"a\": {\"aggregate\": \"sum\", \"maximum\": 0}}"),
		"a fractional maximum": _declared("{\"a\": {\"aggregate\": \"sum\", \"maximum\": 1.5}}"),
		"a board of an undeclared stat": _declared("{\"a\": {\"aggregate\": \"sum\"}}", "[{\"id\": \"b\", \"stat\": \"x\", \"title\": \"B\"}]"),
		"a stat feeding two boards": _declared("{\"a\": {\"aggregate\": \"sum\"}}", "[{\"id\": \"b\", \"stat\": \"a\", \"title\": \"B\"}, {\"id\": \"c\", \"stat\": \"a\", \"title\": \"C\"}]"),
		"a board ID twice": _declared("{\"a\": {\"aggregate\": \"sum\"}, \"b\": {\"aggregate\": \"sum\"}}", "[{\"id\": \"b\", \"stat\": \"a\", \"title\": \"B\"}, {\"id\": \"b\", \"stat\": \"b\", \"title\": \"C\"}]"),
		"an empty title": _declared("{\"a\": {\"aggregate\": \"sum\"}}", "[{\"id\": \"b\", \"stat\": \"a\", \"title\": \"\"}]"),
		"a 41-unit title": _declared("{\"a\": {\"aggregate\": \"sum\"}}", "[{\"id\": \"b\", \"stat\": \"a\", \"title\": \"%s\"}]" % "x".repeat(41)),
		"a control character in a title": _declared("{\"a\": {\"aggregate\": \"sum\"}}", "[{\"id\": \"b\", \"stat\": \"a\", \"title\": \"a\\u0007\"}]"),
		"an unknown format": _declared("{\"a\": {\"aggregate\": \"sum\"}}", "[{\"id\": \"b\", \"stat\": \"a\", \"title\": \"B\", \"format\": \"time\"}]"),
		"an unknown board field": _declared("{\"a\": {\"aggregate\": \"sum\"}}", "[{\"id\": \"b\", \"stat\": \"a\", \"title\": \"B\", \"order\": \"lower\"}]"),
		"over 16 KiB": Stats.parse("{\"mioti\": 1, \"stats\": {\"a\": {\"aggregate\": \"sum\"}}, \"x\": \"%s\"}" % "y".repeat(16384)),
	}
	for what: String in bad:
		_expect(not bad[what].ok and bad[what].reason != "", "a declaration with %s is refused" % what)
	var seventeen := {}
	for i in 17:
		seventeen["s%d" % i] = {"aggregate": "sum"}
	_expect(not _declared(JSON.stringify(seventeen)).ok, "a declaration with 17 stats is refused")
	var nine := []
	var nine_stats := {}
	for i in 9:
		nine_stats["s%d" % i] = {"aggregate": "sum"}
		nine.append({"id": "b%d" % i, "stat": "s%d" % i, "title": "B"})
	_expect(not _declared(JSON.stringify(nine_stats), JSON.stringify(nine)).ok, "a declaration with 9 boards is refused")
	_expect(_declared("{\"a\": {\"aggregate\": \"sum\"}}", "[{\"id\": \"b\", \"stat\": \"a\", \"title\": \"%s\"}]" % "é".repeat(40)).ok, "a title counts UTF-16 units")
	_expect(not _declared("{\"a\": {\"aggregate\": \"sum\"}}", "[{\"id\": \"b\", \"stat\": \"a\", \"title\": \"%s\"}]" % "😀".repeat(21)).ok, "an emoji is two UTF-16 units")
	_expect(_declared("{\"a\": {\"aggregate\": \"sum\", \"maximum\": 9007199254740991}}").ok, "maximum can be 2^53 - 1")
	_expect(Stats.registry_problem({"kills": {"aggregate": "sum"}}, {"kills": "sum", "other": "max"}) == "", "the same aggregate again is fine")


func _web_export() -> void:
	var empty := ConfigFile.new()
	_expect(WebExport.problems(empty, true).size() == 1, "no Web preset is a problem")
	_expect(WebExport.problems(empty, false).size() == 2, "ETC2/ASTC import off is a problem")
	WebExport.fix_presets(empty)
	_expect(WebExport.problems(empty, true).is_empty(), "the added Web preset is ready")
	_expect(empty.get_value("preset.0", "export_path") == "build/web/index.html", "the added preset exports index.html")

	var existing := ConfigFile.new()
	existing.set_value("preset.0", "name", "Linux")
	existing.set_value("preset.0", "platform", "Linux")
	existing.set_value("preset.0.options", "variant/thread_support", true)
	existing.set_value("preset.1", "name", "My web")
	existing.set_value("preset.1", "platform", "Web")
	existing.set_value("preset.1", "export_path", "out/game.html")
	existing.set_value("preset.1.options", "variant/thread_support", true)
	existing.set_value("preset.1.options", "vram_texture_compression/for_mobile", false)
	existing.set_value("preset.1.options", "html/head_include", "<meta name=x>")
	_expect(WebExport.problems(existing, true).size() == 2, "threads and missing mobile textures are problems")
	WebExport.fix_presets(existing)
	_expect(WebExport.problems(existing, true).is_empty(), "the fixed Web preset is ready")
	_expect(not existing.has_section("preset.2"), "fixing doesn't add a second Web preset")
	_expect(existing.get_value("preset.1", "export_path") == "out/game.html", "fixing keeps the export path")
	_expect(existing.get_value("preset.1.options", "html/head_include") == "<meta name=x>", "fixing keeps other options")
	_expect(existing.get_value("preset.0.options", "variant/thread_support") == true, "fixing leaves other platforms alone")

	var desktop_only := ConfigFile.new()
	desktop_only.set_value("preset.0", "platform", "Linux")
	WebExport.fix_presets(desktop_only)
	_expect(desktop_only.get_value("preset.1", "platform") == "Web", "a Web preset is added after the others")


func _until(condition: Callable, frames: int = 180) -> bool:
	for i in frames:
		if condition.call():
			return true
		await get_tree().process_frame
	return condition.call()


func _rooms() -> void:
	var opened := await Mioti.create_room({"mock_port": PORT})
	_expect(opened.ok, "create_room() hosts a local room")
	var host: MiotiRoom = opened.value
	_expect(host.is_host and host.id == "host" and host.code.length() == 7, "the host's room has a code")
	var host_log := []
	host.message.connect(func(from: String, data: Variant, channel: String) -> void: host_log.append([from, data, channel]))
	var host_peers := []
	host.peer.connect(func(id: String, online: bool) -> void: host_peers.append([id, online]))

	var joined := await Mioti.join_room("ANYCODE", {"mock_port": PORT})
	_expect(joined.ok, "join_room() joins the local room")
	var guest: MiotiRoom = joined.value
	var guest_log := []
	guest.message.connect(func(from: String, data: Variant, channel: String) -> void: guest_log.append([from, data, channel]))
	_expect(not guest.is_host and guest.id.begins_with("local-"), "the guest has its own seat")
	_expect(await _until(func() -> bool: return host.peers.size() == 1 and guest.peers == PackedStringArray(["host"])), "both sides see each other")
	var both := [{"id": "host", "name": "Mock Player"}, {"id": guest.id, "name": "Mock Player 2"}]
	_expect(await _until(func() -> bool: return host.roster == both and guest.roster == both), "both sides get the roster")

	_expect(host.send(guest.id, {"hp": 3}), "the host sends JSON")
	host.broadcast(PackedByteArray([1, 2, 3]), "fast")
	_expect(guest.send("host", PackedByteArray([9])), "the guest sends bytes")
	_expect(not guest.send("someone", 1), "sending to an unknown peer fails")
	_expect(not host.send(guest.id, _big()), "a message over 16 KiB fails")
	_expect(await _until(func() -> bool: return guest_log.size() == 2 and host_log.size() == 1), "messages arrive")
	_expect(guest_log.has(["host", {"hp": 3.0}, "game"]), "JSON arrives on the game channel")
	_expect(guest_log.has(["host", PackedByteArray([1, 2, 3]), "fast"]), "bytes arrive on the fast channel")
	_expect(host_log == [[guest.id, PackedByteArray([9]), "game"]], "the host gets the guest's bytes")

	host.lock(true)
	var refused := await Mioti.join_room("ANYCODE", {"mock_port": PORT})
	_expect(not refused.ok, "a locked room admits nobody")
	host.lock(false)
	var third := await Mioti.join_room("ANYCODE", {"mock_port": PORT})
	_expect(third.ok, "an unlocked room admits again")
	third.value.close()
	_expect(await _until(func() -> bool: return host_peers.count([third.value.id, false]) == 1), "the host sees a guest leave")
	_expect(await _until(func() -> bool: return host.roster.size() == 2), "the roster drops a guest who leaves")
	_expect(not (await guest.share()).ok, "only the host can share")
	_expect((await host.share()).ok and (await host.invite_link()).value == null, "share and invite_link answer in mock mode")

	var guest_status := []
	guest.status.connect(func(s: String) -> void: guest_status.append(s))
	host.close()
	_expect(await _until(func() -> bool: return not guest.is_open), "the guest's room closes when the host leaves")
	_expect("closed" in guest_status, "the guest gets the closed status")

	var invalid_queue := await Mioti.create_room({"mock_port": PORT + 1, "queue": "Casual", "capacity": 2,
		"publicRoom": true})
	_expect(not invalid_queue.ok and invalid_queue.code == "invalid", "queued room options are validated")
	var queued := await Mioti.create_room({"mock_port": PORT + 1, "queue": "casual-1v1", "capacity": 2,
		"publicRoom": true})
	_expect(queued.ok, "a named two-player queue hosts in mock mode")
	var queued_host: MiotiRoom = queued.value
	var queued_status: Array[String] = []
	queued_host.status.connect(func(s: String) -> void: queued_status.append(s))
	var matched := await Mioti.find_room({"mock_port": PORT + 1, "queue": "casual-1v1"})
	_expect(matched.ok, "find_room joins the named local queue")
	_expect(await _until(func() -> bool: return "full" in queued_status and queued_host.locked),
		"a queued room locks and reports full at capacity")
	var too_late := await Mioti.find_room({"mock_port": PORT + 1, "queue": "casual-1v1"})
	_expect(not too_late.ok, "a full queued room admits nobody else")
	queued_host.close()


func _big() -> PackedByteArray:
	var data := PackedByteArray()
	data.resize(MiotiRoom.MAX_MESSAGE + 1)
	return data


func _multiplayer_peer() -> void:
	var sides := {}
	for side in ["Host", "Guest"]:
		var root := Node.new()
		root.name = side
		add_child(root)
		var echo := Echo.new()
		echo.name = "Echo"
		root.add_child(echo)
		var api := SceneMultiplayer.new()
		get_tree().set_multiplayer(api, root.get_path())
		sides[side] = {"root": root, "echo": echo, "api": api, "peer": MiotiMultiplayerPeer.new()}
	var host_peer: MiotiMultiplayerPeer = sides.Host.peer
	var guest_peer: MiotiMultiplayerPeer = sides.Guest.peer
	_expect((await host_peer.host({"mock_port": PORT + 1})).ok, "MiotiMultiplayerPeer hosts")
	sides.Host.api.multiplayer_peer = host_peer
	_expect((await guest_peer.join("ANYCODE", {"mock_port": PORT + 1})).ok, "MiotiMultiplayerPeer joins")
	sides.Guest.api.multiplayer_peer = guest_peer
	var guest_id := MiotiMultiplayerPeer.peer_id(guest_peer.room.id)
	_expect(await _until(func() -> bool: return sides.Host.api.get_peers().has(guest_id) and sides.Guest.api.get_peers().has(1)), "Godot sees both peers")
	_expect(await _until(func() -> bool: return host_peer.name_of(guest_id) == "Mock Player 2" and guest_peer.name_of(1) == "Mock Player"), "name_of reads the roster")
	_expect(sides.Guest.api.get_unique_id() == guest_id and sides.Host.api.is_server(), "peer IDs: 1 for the host, the seat's for the guest")
	sides.Guest.echo.ping.rpc_id(1, 7)
	sides.Guest.echo.fast_ping.rpc_id(1, 8)
	sides.Host.echo.ping.rpc(9)
	_expect(await _until(func() -> bool: return sides.Host.echo.got.size() == 2 and sides.Guest.echo.got.size() == 1), "RPCs arrive both ways")
	_expect(sides.Host.echo.got.has(["reliable", guest_id, 7]), "a reliable RPC from the guest")
	_expect(sides.Host.echo.got.has(["unreliable", guest_id, 8]), "an unreliable RPC from the guest")
	_expect(sides.Guest.echo.got == [["reliable", 1, 9]], "an RPC from the host")
	var gone := []
	sides.Guest.api.server_disconnected.connect(func() -> void: gone.append(true))
	host_peer.close()
	_expect(await _until(func() -> bool: return not gone.is_empty()), "the guest sees the server go")
	for side in sides.values():
		get_tree().set_multiplayer(null, side.root.get_path())
		side.root.queue_free()


func _expect(condition: bool, what: String) -> void:
	if condition:
		print("ok   ", what)
	else:
		_failures += 1
		printerr("FAIL ", what)
