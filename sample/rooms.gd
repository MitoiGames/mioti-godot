extends Control

## A room demo: host, join by code or find a public room, then press Ping to send an RPC that
## every player counts. Open it from main.tscn. In the editor, run two instances (Debug > Customize
## Run Instances): rooms run over ENet on this computer. On the web, try it with
## `mioti preview game.zip --players 2`.

var _peer: MiotiMultiplayerPeer
var _log: Label
var _code: LineEdit
var _pings := 0


func _ready() -> void:
	var box := VBoxContainer.new()
	box.position = Vector2(16, 16)
	box.custom_minimum_size = Vector2(420, 0)
	add_child(box)
	_code = LineEdit.new()
	_code.placeholder_text = "Room code"
	for item: Array in [["Host", _host], ["Host a public room", _host_public], ["Join", _join], ["Find a public room", _find], ["Ping", _ping], ["Leave", _leave]]:
		var button := Button.new()
		button.text = item[0]
		button.pressed.connect(item[1])
		box.add_child(button)
		if item[0] == "Host a public room":
			box.add_child(_code)
	_log = Label.new()
	box.add_child(_log)
	multiplayer.peer_connected.connect(func(id: int) -> void: _line("peer %d joined" % id))
	multiplayer.peer_disconnected.connect(func(id: int) -> void: _line("peer %d left" % id))
	multiplayer.server_disconnected.connect(func() -> void: _line("the host left"))
	# A player who opened an invite link joins that room.
	var invited: Dictionary = await Mioti.invited_room()
	if invited.ok and invited.value:
		_code.text = str(invited.value)
		_join()


func _host() -> void:
	_open(func(peer: MiotiMultiplayerPeer) -> Dictionary: return await peer.host())


func _host_public() -> void:
	_open(func(peer: MiotiMultiplayerPeer) -> Dictionary: return await peer.host({"publicRoom": true}))


func _join() -> void:
	_open(func(peer: MiotiMultiplayerPeer) -> Dictionary: return await peer.join(_code.text))


func _find() -> void:
	_open(func(peer: MiotiMultiplayerPeer) -> Dictionary: return await peer.find())


func _open(how: Callable) -> void:
	_leave()
	_peer = MiotiMultiplayerPeer.new()
	var result: Dictionary = await how.call(_peer)
	if not result.ok:
		_line("couldn't open a room: %s" % result.code)
		return
	multiplayer.multiplayer_peer = _peer
	_line("in room %s as %s (peer %d)" % [_peer.room.code, _peer.room.id, multiplayer.get_unique_id()])


func _ping() -> void:
	if _peer and _peer.room and _peer.room.is_open:
		_count.rpc()


func _leave() -> void:
	if _peer:
		_peer.close()
		multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
		_peer = null


@rpc("any_peer", "call_local", "reliable")
func _count() -> void:
	_pings += 1
	_line("ping %d from peer %d" % [_pings, multiplayer.get_remote_sender_id()])


func _line(text: String) -> void:
	_log.text += text + "\n"
	print(text)
