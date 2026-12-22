class_name MiotiMultiplayerPeer
extends MultiplayerPeerExtension

## Godot's high-level multiplayer (`@rpc`, `MultiplayerSpawner`, `MultiplayerSynchronizer`) over a
## MIOTI room. In mock mode the room runs over ENet on this computer, so the same code runs in the
## editor.
##
##     var peer := MiotiMultiplayerPeer.new()
##     var result := await peer.host()          # or peer.join(code), peer.find()
##     if result.ok:
##         multiplayer.multiplayer_peer = peer
##         show_code(peer.room.code)
##
## The host is peer 1. Guests connect to the host only; Godot relays guest-to-guest messages through
## it (`SceneMultiplayer.server_relay`, on by default). Reliable transfers use the room's `game`
## channel, unreliable ones its `fast` channel. Every packet is at most 16 KiB.

## The room underneath, once `host`, `join` or `find` succeeded.
var room: MiotiRoom

var _packets: Array[Array] = []  # [peer, mode, data]
var _status := MultiplayerPeer.CONNECTION_DISCONNECTED
var _target := 0
var _mode := MultiplayerPeer.TRANSFER_MODE_RELIABLE
var _channel := 0
var _refusing := false
var _ids := {}  # seat ID -> peer ID
var _seats := {}  # peer ID -> seat ID


## Hosts a room. Same options as `Mioti.create_room`.
func host(options: Dictionary = {}) -> Dictionary:
	return _attach(await Mioti.create_room(options))


## Joins the room with this code. Same options as `Mioti.join_room`.
func join(code: String, options: Dictionary = {}) -> Dictionary:
	return _attach(await Mioti.join_room(code, options))


## Joins an open public room. Same options as `Mioti.find_room`.
func find(options: Dictionary = {}) -> Dictionary:
	return _attach(await Mioti.find_room(options))


## The display name of a Godot peer, from the room's roster, or "".
func name_of(peer: int) -> String:
	if room == null:
		return ""
	for seat in room.roster:
		if peer_id(seat.id) == peer:
			return seat.name
	return ""


## The Godot peer ID of a seat: 1 for the host, a stable positive number for each guest.
static func peer_id(seat: String) -> int:
	if seat == "host":
		return 1
	var h := 2166136261
	for byte in seat.to_utf8_buffer():
		h = ((h ^ byte) * 16777619) & 0xFFFFFFFF
	h &= 0x7FFFFFFF
	return h if h > 1 else h + 2


func _attach(result: Dictionary) -> Dictionary:
	if not result.get("ok", false):
		return result
	room = result.value
	# A guest is connected once its channel to the host opens, not when the room admits it.
	_status = MultiplayerPeer.CONNECTION_CONNECTED if room.is_host else MultiplayerPeer.CONNECTION_CONNECTING
	_remember(room.id)
	room.peer.connect(_on_peer)
	room.message.connect(_on_message)
	room.status.connect(_on_status)
	return result


func _remember(seat: String) -> int:
	var id := peer_id(seat)
	_ids[seat] = id
	_seats[id] = seat
	return id


func _on_peer(seat: String, online: bool) -> void:
	var id := _remember(seat)
	if online:
		if seat == "host":
			_status = MultiplayerPeer.CONNECTION_CONNECTED
		peer_connected.emit(id)
	else:
		peer_disconnected.emit(id)
		# Rooms have no host migration: without the host, a guest's game is over.
		if seat == "host":
			_status = MultiplayerPeer.CONNECTION_DISCONNECTED


func _on_message(seat: String, data: Variant, channel: String) -> void:
	# Plain room messages from other code aren't packets: only binary ones are.
	if data is PackedByteArray and _ids.has(seat):
		var mode := MultiplayerPeer.TRANSFER_MODE_RELIABLE if channel == "game" else MultiplayerPeer.TRANSFER_MODE_UNRELIABLE
		_packets.append([_ids[seat], mode, data])


func _on_status(what: String) -> void:
	if what == "closed":
		_status = MultiplayerPeer.CONNECTION_DISCONNECTED


func _get_available_packet_count() -> int:
	return _packets.size()


func _get_max_packet_size() -> int:
	return MiotiRoom.MAX_MESSAGE


func _get_packet_script() -> PackedByteArray:
	if _packets.is_empty():
		return PackedByteArray()
	return _packets.pop_front()[2]


func _put_packet_script(buffer: PackedByteArray) -> Error:
	if room == null or not room.is_open:
		return ERR_UNCONFIGURED
	if buffer.size() > MiotiRoom.MAX_MESSAGE:
		return ERR_OUT_OF_MEMORY
	var channel := "game" if _mode == MultiplayerPeer.TRANSFER_MODE_RELIABLE else "fast"
	if _target == 0:
		room.broadcast(buffer, channel)
	elif _target > 0:
		if not _seats.has(_target) or not room.send(_seats[_target], buffer, channel):
			return ERR_UNAVAILABLE
	else:
		for seat in room.peers:
			if _ids.get(seat, 0) != -_target:
				room.send(seat, buffer, channel)
	return OK


func _get_packet_channel() -> int:
	return 0


func _get_packet_mode() -> MultiplayerPeer.TransferMode:
	return _packets[0][1] if not _packets.is_empty() else MultiplayerPeer.TRANSFER_MODE_RELIABLE


func _get_packet_peer() -> int:
	return _packets[0][0] if not _packets.is_empty() else 0


func _set_transfer_channel(channel: int) -> void:
	_channel = channel


func _get_transfer_channel() -> int:
	return _channel


func _set_transfer_mode(mode: MultiplayerPeer.TransferMode) -> void:
	_mode = mode


func _get_transfer_mode() -> MultiplayerPeer.TransferMode:
	return _mode


func _set_target_peer(peer: int) -> void:
	_target = peer


func _is_server() -> bool:
	return room != null and room.is_host


func _is_server_relay_supported() -> bool:
	return true


func _get_unique_id() -> int:
	return _ids.get(room.id, 0) if room else 0


func _get_connection_status() -> MultiplayerPeer.ConnectionStatus:
	return _status


func _set_refuse_new_connections(enable: bool) -> void:
	_refusing = enable
	if room:
		room.lock(enable)


func _is_refusing_new_connections() -> bool:
	return _refusing


func _poll() -> void:
	# The Mioti autoload pumps the room once a frame; packets arrive through its signals.
	pass


func _disconnect_peer(peer: int, _force: bool) -> void:
	# Rooms can't remove a guest. Stop delivering to and from it here.
	if _seats.has(peer):
		var seat: String = _seats[peer]
		_ids.erase(seat)
		_seats.erase(peer)
		_packets = _packets.filter(func(p: Array) -> bool: return p[0] != peer)
		peer_disconnected.emit(peer)


func _close() -> void:
	if room:
		room.close()
	_status = MultiplayerPeer.CONNECTION_DISCONNECTED
	_packets.clear()
