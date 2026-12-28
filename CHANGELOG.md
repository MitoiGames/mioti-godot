# Changelog

This project follows [semantic versioning](https://semver.org).

## 0.7.0

- Web exports load the browser SDK as an inline script instead of `JavaScriptBridge.eval`. MIOTI's
  game pages allow inline scripts but not `eval`, so 0.6.0 and earlier couldn't reach the platform
  there: rooms failed with "Can't host on port 24680", and saves, scores and stats stayed in the
  browser.
- On the web, if the browser SDK can't load, every call and room now fails with `unavailable`, and
  `Mioti.mode` is `unavailable`. It never falls back to mock mode in a browser.
- Embeds `@mioti/sdk` 0.6.0 (protocol schema revision 1.5.0), which adds build capabilities to
  `mioti.json`. Request `capabilities.online_multiplayer` there to use rooms on MIOTI.

## 0.6.0

- Named matchmaking queues: pass `queue` and 2/4-player `capacity` when hosting a public room, and the same `queue` to `find_room` / `MiotiMultiplayerPeer.find`. Queued rooms lock and emit `full` at capacity; local mock mode matches the behavior.
- Embeds `@mioti/sdk` 0.5.0 (protocol schema revision 1.4.0).

## 0.5.0

- Stats and declared leaderboards: `Mioti.report_stats(stats)`, `Mioti.get_stats()` and
  `Mioti.report_room_result(results)`, which fails with `not_supported` for now. The game declares
  its stats and boards in `mioti.json`; `mioti pack` puts it at the ZIP root. The addon checks each
  report's shape before sending it, and stats results hold ints.
- Mock mode keeps stats with the declaration's aggregates (`sum`, `max`, `min`, `last`, `streak`),
  read from `res://mioti.json`, and shows declared boards through `get_leaderboard`. It accepts
  undeclared stats with a warning, once per stat, that holds a declaration to paste. It refuses a
  declaration that breaks the rules or changes a stat's aggregate, and `submit_score` to a board a
  stat feeds.
- Embeds `@mioti/sdk` 0.4.0, which carries the stats calls and passes `not_supported` through.

## 0.4.1

- First public release. Release assets now carry GitHub build provenance attestations; check one with `gh attestation verify <file> -R MitoiGames/mioti-godot`. No code changes.

## 0.4.0

- Rooms: `MiotiRoom.roster` and `roster_changed`, who is in the room with display names, and
  `MiotiMultiplayerPeer.name_of(peer_id)`. Mock mode names players "Mock Player", "Mock Player 2"…
- Rooms: `room.share()` opens MIOTI's Invite panel from fullscreen, and `room.invite_link()` gives
  the link.
- `Mioti.set_input_mode(mode)` and `Mioti.input_hint()`.
- Embeds `@mioti/sdk` 0.3.0.

## 0.3.0

- Multiplayer rooms: `Mioti.create_room`, `join_room`, `find_room` and `invited_room`, and
  `MiotiRoom` with a reliable `game` channel and an unordered `fast` one, for JSON or bytes.
- `MiotiMultiplayerPeer`: Godot's high-level multiplayer over a room. The host is peer 1; reliable
  transfers use `game`, unreliable ones `fast`. A whole frame's messages cross to the browser SDK in
  one call each way.
- In mock mode, rooms run over ENet on 127.0.0.1, so two editor instances can play together.
- Embeds `@mioti/sdk` 0.2.0's engine script (`mioti-sdk-engine.iife.js`), which adds rooms.
- The sample opens a rooms demo.

## 0.2.0

- The plugin checks the Web export setup when you enable it, and from
  *Project → Tools → MIOTI: Check web export…*. It offers to fix what would stop the game running on
  MIOTI: it adds a Web preset if there's none, turns threads off and ETC2/ASTC textures on in Web
  presets, and turns on ETC2/ASTC import. Other presets and options stay as they were.
- The `Mioti` autoload is added when the plugin is enabled and removed when it's disabled, not on
  every editor start and exit. A project upgraded from 0.1.0 gets it back if it's missing.

## 0.1.0

First release from this repository.

- The `Mioti` autoload: `ready`, `player`, `save`, `load_save`, `list_saves`, `delete_save`,
  `submit_score` and `get_leaderboard`, with the `connected` and `failed` signals. Saves take a
  `String` or a `PackedByteArray`.
- Mock mode in the editor and in exports other than the web. Leaderboard entries in mock mode now
  carry a real `achievedAt` time.
- Embeds `@mioti/sdk` 0.1.0, pinned by SHA-256 in `sdk.json`.
