extends Node

## A node that records the RPCs it receives, for tests/run.gd.

var got: Array = []


@rpc("any_peer", "call_remote", "reliable")
func ping(value: int) -> void:
	got.append(["reliable", multiplayer.get_remote_sender_id(), value])


@rpc("any_peer", "call_remote", "unreliable")
func fast_ping(value: int) -> void:
	got.append(["unreliable", multiplayer.get_remote_sender_id(), value])
