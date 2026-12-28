# MIOTI Games SDK for Godot 4

Cloud saves, scores, stats, leaderboards and multiplayer rooms for Godot games on MIOTI Games, as the
autoload `Mioti`. Works
with Godot 4.3 and later, and is tested on 4.8.

The addon embeds the [MIOTI browser SDK](https://github.com/MitoiGames/mioti-sdk-js), pinned by
version and SHA-256 in [`sdk.json`](sdk.json). It has no other dependencies.

## Install

1. Download `mioti-godot-<version>.zip` from a [release](https://github.com/MitoiGames/mioti-godot/releases)
   and check it against `SHA256SUMS`. It holds `addons/mioti/`.
2. Unzip it into your project, so the addon is at `res://addons/mioti/`.
3. Enable **MIOTI Games SDK** under *Project → Project Settings → Plugins*. This adds the `Mioti`
   autoload.
4. Accept the plugin's offer to set up the Web export, then restart the editor. It adds a Web preset
   (or fixes yours) with **Thread Support** off, which MIOTI needs, and turns on the ETC2/ASTC
   texture import that Godot needs for any Web export. Run it again any time from
   *Project → Tools → MIOTI: Check web export…*.
5. Export for the web. No HTML changes are needed: the addon loads the JavaScript SDK itself. Check
   and preview the export with [`mioti`](https://github.com/MitoiGames/mioti-cli):

   ```sh
   godot --headless --export-release "Web" build/web/index.html
   mioti pack build/web My-Game.zip
   mioti preview My-Game.zip --width 1280 --height 720
   ```

On the web the addon adds the JavaScript SDK as an inline script, never `eval`, because MIOTI's game
pages block `eval`. If it can't load, every call fails with `unavailable` instead of using mock mode.

To use rooms on MIOTI, request the capability in `mioti.json`:
`"capabilities": { "online_multiplayer": { "protocol": 1, "max_players": 4 } }` (4 or 6). MIOTI's
upload scanner grants it to that build; without it, rooms fail on the platform.

In the editor and in exports other than the web, `Mioti` runs in mock mode: saves go to
`user://mioti_mock.json` and scores and stats to a local leaderboard, so you can test without the
platform.

## Use

Every call is awaitable and returns `{ "ok": true, "value": … }` or
`{ "ok": false, "code": "…", "message": "…" }`.

```gdscript
var info = await Mioti.ready()                 # value: { signedIn, player: { displayName } | null }
await Mioti.save(0, JSON.stringify(state))     # a String or a PackedByteArray, up to 5 MB
var loaded = await Mioti.load_save(0)          # value: null or { meta, data }
await Mioti.submit_score("main", 1200)         # value: { bestScore, isNewBest }
var top = await Mioti.get_leaderboard("main", 10)
```

Slots are 0 to 4. Board names match `^[a-z0-9-]{1,32}$`. Error codes: `unauthenticated` (guests
can't submit scores), `quota_exceeded`, `rate_limited`, `too_large`, `invalid`, `unavailable`,
`version_conflict` and `not_supported`. Signals: `connected(signed_in, display_name)`
and `failed(method, code, message)`.

`Mioti.sdk_version` reports the browser SDK version the addon carries. Exact message formats, limits
and error codes are in the browser SDK's
[protocol schema](https://github.com/MitoiGames/mioti-sdk-js/tree/main/schema).

## Stats and leaderboards

The game reports what happened in a match, and MIOTI adds it up and keeps the boards on the game's
store page. Declare the stats and boards in `mioti.json` at the root of your project, next to
`project.godot`:

```json
{
  "mioti": 1,
  "stats": {
    "kills":            { "aggregate": "sum", "maximum": 40 },
    "match-won":        { "aggregate": "streak" },
    "fastest-exfil-ms": { "aggregate": "min", "maximum": 600000 }
  },
  "boards": [
    { "id": "kills", "stat": "kills", "title": "Kills" },
    { "id": "win-streak", "stat": "match-won", "title": "Best win streak" },
    { "id": "fastest-exfil", "stat": "fastest-exfil-ms", "title": "Fastest exfil", "format": "duration" }
  ]
}
```

- `stats`: 1 to 16 stat IDs (`^[a-z0-9-]{1,32}$`), each with an `aggregate`. `sum` adds,
  `max` keeps the highest, `min` the lowest, `last` the latest, and `streak` counts `true` reports
  in a row and keeps the best run. `maximum` (not on a streak) is the most one report may carry.
- `boards`: up to 8, in the order the store page shows them, each fed by one stat. A `min` board
  ranks the lowest value first; the others rank the highest first. `format` is `number` (the
  default) or `duration`, in milliseconds. `title` is 1 to 40 UTF-16 units, with no control characters.
- A stat's aggregate can never change once a build declares it: use a new stat ID instead.

`mioti pack build/web My-Game.zip`, run from the project root, puts `mioti.json` at the ZIP's root
and checks it; `mioti check` checks it alone. A build whose declaration is refused still publishes,
with every stats report failing with `invalid` and the reason.

```gdscript
var result = await Mioti.report_stats({"kills": 7, "match-won": true, "fastest-exfil-ms": 41250})
# value: {"stats": {"kills": {"value": 19}, "match-won": {"value": 3, "current": 2}, ...}}
var mine = await Mioti.get_stats()             # the same shape, without reporting
var top = await Mioti.get_leaderboard("kills") # a declared board, best first
```

A report holds 1 to 16 stats, each an `int` from 0 to 2^53 - 1, or a `bool` for a streak. The
addon refuses anything else with `invalid` before sending it, and MIOTI refuses the whole report
with `invalid` if any stat isn't declared, has the wrong type or is over its `maximum`. Guests get
`unauthenticated`; a session that opened a room and private tests get `invalid`.
`submit_score` to a board that a stat feeds fails with `invalid`; boards no stat feeds still take
`submit_score`.

`Mioti.report_room_result([{"seat": id, "stats": {...}}])` is for a host to report each seat of a
room's match. It always fails with `not_supported` for now.

In mock mode the addon reads `res://mioti.json` and applies the same aggregates and rules. A stat
you report without declaring it is kept anyway, as a `sum` or for a `bool` a `streak`, and the
Output panel shows a warning, once per stat, with a declaration to paste. MIOTI itself refuses
undeclared stats, so declare each one before you upload. Mock stats live in
`user://mioti_mock.json`: delete it to start over after changing an aggregate.

## Multiplayer

Rooms hold one host and up to three guests (five with `maxPlayers: 6`), connected over WebRTC.
Players must be signed in: for a guest, opening a room fails with `unauthenticated` and MIOTI asks
them to sign in. Offer local play or bots meanwhile.

With Godot's high-level multiplayer (`@rpc`, `MultiplayerSpawner`, `MultiplayerSynchronizer`):

```gdscript
var peer := MiotiMultiplayerPeer.new()
var result := await peer.host()                # or peer.join(code), peer.find()
if result.ok:
    multiplayer.multiplayer_peer = peer
    code_label.text = peer.room.code           # others join with this code
```

The host is peer 1, as with ENet. Guests connect only to the host, which relays anything between
guests (`SceneMultiplayer.server_relay`, on by default). Reliable RPCs travel on a reliable, ordered
channel; `unreliable` and `unreliable_ordered` ones on an unordered channel that never retransmits,
so a lost snapshot doesn't hold up the next. Packets are at most 16 KiB.

- `peer.host({"publicRoom": true})` lets `peer.find()` match the legacy unnamed room. Default rooms are code-only.
- Named matchmaking uses `peer.host({"publicRoom": true, "queue": "casual-1v1", "capacity": 2})`
  and `peer.find({"queue": "casual-1v1"})`. Queue names are lowercase slugs; capacity is 2 or 4.
  The room locks and emits status `full` at capacity. Discovery is exact by game, build and queue.
- `peer.host({"maxPlayers": 6})` makes six seats instead of four for a legacy custom room.
- `await Mioti.invited_room()` gives the code from an invite link the player opened, or `null`.
  When the host is in a room, MIOTI's Play bar shows an **Invite** button with a link and QR code.
  From inside the game, even in fullscreen, `await peer.room.share()` leaves fullscreen and opens
  that panel, and `await peer.room.invite_link()` gives the link to copy
  (`DisplayServer.clipboard_set`) or show in your lobby.
- `peer.room.roster` lists who is in the room, host first, as `[{"id", "name"}]`, and
  `roster_changed` fires when it changes. `peer.name_of(peer_id)` gives a peer's display name.
  Names aren't unique: tell players apart by peer ID.
- `peer.refuse_new_connections = true` locks the room.
- Handle `not_found`, `full`, `locked`, `host_away` and `duplicate`. There's no host migration: when
  the host leaves, guests get `server_disconnected`.
- Rooms are unranked: once a session opens a room, `submit_score` and `report_stats`
  fail with `invalid`.
- Every packet from a peer is untrusted. Let the host decide what happens.

Without the high-level API, `Mioti.create_room()`, `join_room(code)` and `find_room()` give a
`MiotiRoom`: `send(id, data, channel)`, `broadcast(data, channel)`, `lock()`, `close()`, and the
`peer`, `message` and `status` signals. `data` is a `PackedByteArray` or anything
`JSON.stringify` takes; `channel` is `"game"` (reliable) or `"fast"`.

**Testing.** In the editor and other exports than the web, rooms run over ENet on this computer:
run two instances (*Debug → Customize Run Instances*), host in one and join with any code in the
other. For the web export, [`mioti preview`](https://github.com/MitoiGames/mioti-cli) runs a local
room service, and `--players 2` opens a tab for each player.

## Input

`await Mioti.input_hint()` tells you about the device before the player presses anything:
`{"touch", "pointer" ("coarse" or "fine"), "gamepads"}`. When the player switches, call
`Mioti.set_input_mode("kbm" | "gamepad" | "touch")`: MIOTI fades its own fullscreen controls for
gamepad and touch players. At most four calls a second.

## Sample and tests

This repository is a Godot project. Open `project.godot` and run `sample/main.tscn`, which calls
the SDK and opens the rooms demo (`sample/rooms.tscn`). The headless checks run in mock mode,
including rooms and `MiotiMultiplayerPeer` over ENet:

```sh
godot --headless --path . --import
godot --headless --path . res://tests/run.tscn
python3 tools/embed_sdk.py --check
```

## Updating the embedded SDK

Set `version`, `sha256` and `url` in `sdk.json` from the new
[browser SDK release](https://github.com/MitoiGames/mioti-sdk-js/releases)'s `SHA256SUMS`, then run
`python3 tools/embed_sdk.py --fetch`. It downloads the release's `mioti-sdk-engine.iife.js`, refuses it if
its checksum doesn't match, and rewrites `addons/mioti/sdk_source.gd`. CI fails if that file doesn't
match `sdk.json`.

## Releases

Releases are built by GitHub Actions from a signed `v*` tag on `main`, with `SHA256SUMS` and GitHub
artifact attestations. [SECURITY.md](SECURITY.md) shows how to verify one, and how to report a
vulnerability. Changes are in [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE)
