extends Node

## Headless checks of the addon in mock mode. Run from the repository root:
##     godot --headless --path . --import
##     godot --headless --path . res://tests/run.tscn
## Exits with 0 when every check passes, 1 otherwise.

const SdkSource := preload("res://addons/mioti/sdk_source.gd")

var _failures := 0


func _ready() -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Mioti.MOCK_PATH))
	Mioti._mock = {"saves": {}, "boards": {}}
	await _run()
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


func _expect(condition: bool, what: String) -> void:
	if condition:
		print("ok   ", what)
	else:
		_failures += 1
		printerr("FAIL ", what)
