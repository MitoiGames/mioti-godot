# Changelog

This project follows [semantic versioning](https://semver.org).

## 0.1.0

First release from this repository.

- The `Mioti` autoload: `ready`, `player`, `save`, `load_save`, `list_saves`, `delete_save`,
  `submit_score` and `get_leaderboard`, with the `connected` and `failed` signals. Saves take a
  `String` or a `PackedByteArray`.
- Mock mode in the editor and in exports other than the web. Leaderboard entries in mock mode now
  carry a real `achievedAt` time.
- Embeds `@mioti/sdk` 0.1.0, pinned by SHA-256 in `sdk.json`.
