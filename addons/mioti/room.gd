class_name MiotiRoom
extends RefCounted

## A MIOTI multiplayer room: one host and up to three guests (five in a six-seat room), over WebRTC.
## Get one from `await Mioti.create_room()`, `Mioti.join_room(code)` or `Mioti.find_room()`.
##
## Guests connect to the host only, and the host connects to every guest. Every message from a peer
## is untrusted: only the host should advance the game.
##
## Messages go on one of two channels: `"game"` (the default) is reliable and ordered; `"fast"` is
## unordered and never retransmits, for snapshots and inputs where only the newest one matters. A
## message is a `PackedByteArray` or any value `JSON.stringify` takes, up to 16 KiB.
##
## In the editor and other exports than the web, rooms run over ENet on this computer instead, so a
## game can be tested with several instances (Debug > Customize Run Instances). Any code joins the
## room hosted on this computer.
##
## For Godot's high-level multiplayer (`@rpc`, `MultiplayerSynchronizer`), use
## `MiotiMultiplayerPeer`, which runs on a room.

## A peer arrived (`online` true) or left. Guests see only `"host"`.
signal peer(id: String, online: bool)
## A message arrived. `data` is a `PackedByteArray` or a decoded JSON value.
signal message(from: String, data: Variant, channel: String)
## `connected`, `reconnecting`, `locked`, `unlocked`, `closed`, `negotiation_failed`,
## `peer_unavailable`, `overflow`, or a room error code.
signal status(status: String)

const MAX_MESSAGE := 16384
const CHANNELS: Array[String] = ["game", "fast"]

## The seven-character code others join with.
var code := ""
## Your own seat: `"host"`, or an opaque guest ID.
var id := ""
var is_host := false
## A locked room admits nobody new.
var locked := false
## Connected peers' IDs.
var peers: PackedStringArray = []
## False once the room has closed.
var is_open := true

var _backend: RefCounted


func _init(backend: RefCounted, info: Dictionary) -> void:
	_backend = backend
	code = str(info.get("code", ""))
	id = str(info.get("id", ""))
	is_host = bool(info.get("isHost", false))
	locked = bool(info.get("locked", false))


## Sends to one peer, with the frame's other messages. False if the peer isn't connected or the
## message is over 16 KiB. A congested channel drops the message later: `fast` whenever it's
## behind, `game` once 64 KiB are waiting.
func send(to: String, data: Variant, channel: String = "game") -> bool:
	return _queue(to, data, channel)


## Sends to every connected peer, encoding the message once.
func broadcast(data: Variant, channel: String = "game") -> void:
	_queue("*", data, channel)


## The host can stop new players joining, and let them in again.
func lock(value: bool = true) -> void:
	if is_host and is_open:
		_backend.lock(value)


## Reconnects now instead of waiting. Brief drops reconnect by themselves.
func reconnect() -> void:
	if is_open:
		_backend.reconnect()


## Leaves the room. If the host leaves, the room closes for everyone.
func close() -> void:
	if not is_open:
		return
	is_open = false
	_backend.close()
	peers = []
	status.emit("closed")


func _queue(to: String, data: Variant, channel: String) -> bool:
	assert(channel in CHANNELS, "channel must be \"game\" or \"fast\"")
	if not is_open or not channel in CHANNELS:
		return false
	var item := {"to": to, "ch": channel}
	if data is PackedByteArray:
		if data.size() > MAX_MESSAGE:
			return false
		item.b64 = Marshalls.raw_to_base64(data)
	else:
		var text := JSON.stringify(data)
		if text.to_utf8_buffer().size() > MAX_MESSAGE:
			return false
		item.value = data
	if to != "*" and not to in peers:
		return false
	return _backend.queue(item)


## Called by the `Mioti` autoload once a frame: sends what was queued, then delivers what arrived.
func _pump() -> void:
	if not is_open:
		return
	_backend.flush()
	var batch: Variant = _backend.poll()
	if batch == null:
		is_open = false
		peers = []
		status.emit("closed")
		return
	locked = bool(batch.get("locked", locked))
	for event: Dictionary in batch.get("events", []):
		match str(event.get("t", "")):
			"peer":
				var who := str(event.id)
				var online := bool(event.online)
				if online and not who in peers:
					peers.append(who)
				elif not online and who in peers:
					peers.remove_at(peers.find(who))
				peer.emit(who, online)
			"msg":
				var data: Variant = Marshalls.base64_to_raw(event.b64) if event.has("b64") else event.get("value")
				message.emit(str(event.from), data, str(event.ch))
			"status":
				var what := str(event.status)
				if what == "locked" or what == "unlocked":
					locked = what == "locked"
				status.emit(what)
				if what == "closed":
					is_open = false
					peers = []
					_backend.close()
					return
