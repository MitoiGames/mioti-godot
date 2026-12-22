# MIOTI Games SDK for Godot 4

Cloud saves, scores and leaderboards for Godot games on MIOTI Games, as the autoload `Mioti`. Works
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

In the editor and in exports other than the web, `Mioti` runs in mock mode: saves go to
`user://mioti_mock.json` and scores to a local leaderboard, so you can test without the platform.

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
`version_conflict`. Signals: `connected(signed_in, display_name)` and `failed(method, code, message)`.

`Mioti.sdk_version` reports the browser SDK version the addon carries. Exact message formats, limits
and error codes are in the browser SDK's
[protocol schema](https://github.com/MitoiGames/mioti-sdk-js/tree/main/schema).

Multiplayer rooms aren't in the Godot addon yet.

## Sample and tests

This repository is a Godot project. Open `project.godot` and run `sample/main.tscn`. The headless
checks run in mock mode:

```sh
godot --headless --path . --import
godot --headless --path . res://tests/run.tscn
python3 tools/embed_sdk.py --check
```

## Updating the embedded SDK

Set `version`, `sha256` and `url` in `sdk.json` from the new
[browser SDK release](https://github.com/MitoiGames/mioti-sdk-js/releases)'s `SHA256SUMS`, then run
`python3 tools/embed_sdk.py --fetch`. It downloads the release's `mioti-sdk.iife.js`, refuses it if
its checksum doesn't match, and rewrites `addons/mioti/sdk_source.gd`. CI fails if that file doesn't
match `sdk.json`.

## Releases

Releases are built by GitHub Actions from a signed `v*` tag on `main`, with `SHA256SUMS` and GitHub
artifact attestations. [SECURITY.md](SECURITY.md) shows how to verify one, and how to report a
vulnerability. Changes are in [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE)
