extends Node

## Headless checks of the addon in mock mode. Run from the repository root:
##     godot --headless --path . --import
##     godot --headless --path . res://tests/run.tscn
## Exits with 0 when every check passes, 1 otherwise.

const SdkSource := preload("res://addons/mioti/sdk_source.gd")
const WebExport := preload("res://addons/mioti/web_export.gd")
const Echo := preload("res://tests/echo.gd")
const PORT := 24689

var _failures := 0


func _ready() -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Mioti.MOCK_PATH))
	Mioti._mock = {"saves": {}, "boards": {}}
	await _run()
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
