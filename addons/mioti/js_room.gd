extends RefCounted

## A room in a web export, through the browser SDK's `Mioti.rooms`: one call per frame to send and
## one to receive.

var _rooms: JavaScriptObject
var _handle: float
var _outbox: Array = []


func _init(rooms: JavaScriptObject, handle: float) -> void:
	_rooms = rooms
	_handle = handle


func queue(item: Dictionary) -> bool:
	_outbox.append(item)
	return true


func flush() -> void:
	if _outbox.is_empty():
		return
	_rooms.send(_handle, JSON.stringify(_outbox))
	_outbox.clear()


## `{"events": […], "locked": bool, "peers": […]}`, or null once the room is gone.
func poll() -> Variant:
	return JSON.parse_string(str(_rooms.poll(_handle)))


func lock(value: bool) -> void:
	_rooms.lock(_handle, value)


func reconnect() -> void:
	_rooms.reconnect(_handle)


func close() -> void:
	_outbox.clear()
	_rooms.close(_handle)
