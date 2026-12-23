extends RefCounted

## A room on this computer, over ENet, for the editor and exports other than the web. The host
## listens on 127.0.0.1; guests connect to it whatever code they enter. Same events and limits as a
## MIOTI room, so a game runs the same code in the editor as on the platform.

const DEFAULT_PORT := 24680
const CODE := "LOCALGM"
const KIND_JSON := 0
const KIND_BYTES := 1
const KIND_HELLO := 2
const KIND_ROSTER := 3
const KIND_STATUS := 4
## Names in the local roster: the host is "Mock Player", guests "Mock Player 2" and so on.
const NAME := "Mock Player"
const JOIN_TIMEOUT_MS := 3000

var _conn := ENetConnection.new()
var _host_peer: ENetPacketPeer
var _is_host := false
var _guests := {}  # ENetPacketPeer -> guest ID
var _next_guest := 0
var _max_guests := 3
var _locked := false
var _events: Array = []
var _outbox: Array = []
var _hello := {}
var _closed := false


## Opens a room: `kind` is `create`, `join` or `find`. Resolves to `{"ok": true, "value":
## {"backend", "code", "id", "isHost", "locked"}}` or `{"ok": false, "code", "message"}`.
static func open(kind: String, options: Dictionary, tree: SceneTree) -> Dictionary:
	var room := new()
	var port := int(options.get("mock_port", DEFAULT_PORT))
	if kind == "create":
		room._is_host = true
		var queue: Variant = options.get("queue")
		if queue != null:
			if not _valid_queue(queue) or options.get("publicRoom") != true or not options.get("capacity") in [2, 4] \
					or options.has("maxPlayers"):
				return {"ok": false, "code": "invalid", "message": "Queued rooms need a valid queue, publicRoom true and capacity 2 or 4."}
			room._max_guests = int(options.capacity) - 1
		else:
			room._max_guests = 5 if int(options.get("maxPlayers", 4)) == 6 else 3
		var error := room._conn.create_host_bound("127.0.0.1", port, room._max_guests + 1, 2)
		if error != OK:
			return {"ok": false, "code": "unavailable", "message": "Can't host on port %d: is another instance already hosting?" % port}
		room._events.append({"t": "status", "status": "connected"})
		room._share_roster()
		return {"ok": true, "value": {"backend": room, "code": CODE, "id": "host", "isHost": true, "locked": false}}
	if room._conn.create_host(1, 2) != OK:
		return {"ok": false, "code": "unavailable", "message": "Can't open a local connection."}
	room._host_peer = room._conn.connect_to_host("127.0.0.1", port, 2)
	if room._host_peer == null:
		return {"ok": false, "code": "unavailable", "message": "Can't open a local connection."}
	var deadline := Time.get_ticks_msec() + JOIN_TIMEOUT_MS
	while room._hello.is_empty() and not room._closed and Time.get_ticks_msec() < deadline:
		room._service()
		await tree.process_frame
	if room._hello.is_empty():
		room.close()
		var reason := "locked" if room._closed and room._locked else "not_found"
		return {"ok": false, "code": reason, "message": "No room is hosted on this computer (port %d)." % port}
	room._events.push_front({"t": "status", "status": "connected"})
	return {"ok": true, "value": {"backend": room, "code": CODE, "id": room._hello.id, "isHost": false,
			"locked": bool(room._hello.locked)}}


static func _valid_queue(value: Variant) -> bool:
	if not value is String or not (1 <= (value as String).length() and (value as String).length() <= 32):
		return false
	for character: String in value:
		if not (character >= "a" and character <= "z") and not (character >= "0" and character <= "9") \
				and character != "-":
			return false
	return true


func queue(item: Dictionary) -> bool:
	_outbox.append(item)
	return true


func flush() -> void:
	for item: Dictionary in _outbox:
		var body: PackedByteArray
		if item.has("b64"):
			body = PackedByteArray([KIND_BYTES]) + Marshalls.base64_to_raw(item.b64)
		else:
			body = PackedByteArray([KIND_JSON]) + JSON.stringify(item.get("value")).to_utf8_buffer()
		var fast: bool = item.ch == "fast"
		var channel := 1 if fast else 0
		var flags := ENetPacketPeer.FLAG_UNSEQUENCED if fast else ENetPacketPeer.FLAG_RELIABLE
		for target in _targets(str(item.to)):
			target.send(channel, body, flags)
	_outbox.clear()


func poll() -> Variant:
	if _closed and _events.is_empty():
		return null
	_service()
	var events := _events
	_events = []
	return {"events": events, "locked": _locked}


func lock(value: bool) -> void:
	if _is_host and _locked != value:
		_locked = value
		_events.append({"t": "status", "status": "locked" if value else "unlocked"})


func reconnect() -> void:
	pass


func close() -> void:
	if _closed:
		return
	_closed = true
	for peer: ENetPacketPeer in _conn.get_peers():
		peer.peer_disconnect_now()
	_conn.destroy()


## The host tells itself and every guest who is in the room, as the room service does.
func _share_roster() -> void:
	var seats := [{"id": "host", "name": NAME}]
	for guest: String in _guests.values():
		seats.append({"id": guest, "name": "%s %s" % [NAME, int(guest.trim_prefix("local-")) + 1]})
	_events.append({"t": "roster", "seats": seats})
	var body := PackedByteArray([KIND_ROSTER]) + JSON.stringify(seats).to_utf8_buffer()
	for peer: ENetPacketPeer in _guests.keys():
		peer.send(0, body, ENetPacketPeer.FLAG_RELIABLE)


func _share_status(what: String) -> void:
	_events.append({"t": "status", "status": what})
	var body := PackedByteArray([KIND_STATUS]) + what.to_utf8_buffer()
	for peer: ENetPacketPeer in _guests.keys():
		peer.send(0, body, ENetPacketPeer.FLAG_RELIABLE)


func _targets(to: String) -> Array:
	if not _is_host:
		return [_host_peer] if to in ["host", "*"] and _host_peer else []
	if to == "*":
		return _guests.keys()
	return _guests.keys().filter(func(p: ENetPacketPeer) -> bool: return _guests[p] == to)


func _service() -> void:
	if _closed:
		return
	while true:
		var event := _conn.service(0)
		var kind: ENetConnection.EventType = event[0]
		var peer: ENetPacketPeer = event[1]
		if kind == ENetConnection.EVENT_NONE or kind == ENetConnection.EVENT_ERROR:
			return
		if kind == ENetConnection.EVENT_CONNECT and _is_host:
			if _locked or _guests.size() >= _max_guests:
				peer.peer_disconnect_later()
				continue
			_next_guest += 1
			var guest := "local-%d" % _next_guest
			_guests[peer] = guest
			var hello := JSON.stringify({"id": guest, "locked": _locked}).to_utf8_buffer()
			peer.send(0, PackedByteArray([KIND_HELLO]) + hello, ENetPacketPeer.FLAG_RELIABLE)
			_events.append({"t": "peer", "id": guest, "online": true})
			_share_roster()
			if _guests.size() >= _max_guests:
				_locked = true
				_share_status("full")
		elif kind == ENetConnection.EVENT_DISCONNECT:
			if _is_host:
				if _guests.has(peer):
					_events.append({"t": "peer", "id": _guests[peer], "online": false})
					_guests.erase(peer)
					_share_roster()
			else:
				if not _hello.is_empty():
					_events.append({"t": "peer", "id": "host", "online": false})
					_events.append({"t": "status", "status": "closed"})
				_closed = true
				_conn.destroy()
				return
		elif kind == ENetConnection.EVENT_RECEIVE:
			_receive(peer, peer.get_packet(), int(event[3]))


func _receive(peer: ENetPacketPeer, packet: PackedByteArray, channel: int) -> void:
	if packet.is_empty() or packet.size() > 1 + 16384:
		return
	var from := "host"
	if _is_host:
		if not _guests.has(peer):
			return
		from = _guests[peer]
	var body := packet.slice(1)
	match packet[0]:
		KIND_HELLO:
			if not _is_host and _hello.is_empty():
				var hello: Variant = JSON.parse_string(body.get_string_from_utf8())
				if hello is Dictionary and hello.has("id"):
					_hello = hello
					_events.append({"t": "peer", "id": "host", "online": true})
		KIND_ROSTER:
			if not _is_host:
				var seats: Variant = JSON.parse_string(body.get_string_from_utf8())
				if seats is Array:
					_events.append({"t": "roster", "seats": seats})
		KIND_STATUS:
			if not _is_host:
				var what := body.get_string_from_utf8()
				if what == "full":
					_locked = true
					_events.append({"t": "status", "status": what})
		KIND_BYTES:
			if not _hello.is_empty() or _is_host:
				_events.append({"t": "msg", "from": from, "ch": "fast" if channel == 1 else "game",
						"b64": Marshalls.raw_to_base64(body)})
		KIND_JSON:
			if not _hello.is_empty() or _is_host:
				var json := JSON.new()
				if json.parse(body.get_string_from_utf8()) == OK:
					_events.append({"t": "msg", "from": from, "ch": "fast" if channel == 1 else "game",
							"value": json.data})
