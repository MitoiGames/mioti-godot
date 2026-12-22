#!/usr/bin/env bash
# Downloads Godot for CI, checks it against the release's SHA-512, and runs the headless checks.
set -euo pipefail
VERSION=4.8-stable
SHA512=3b56f9fe8f0ea24c9af9ed820d6f7897664aef4aa0fba5fa8cfc2ed6022782bba1a7a1ca69b940e680b0e942b3e154c651db1609c9eb9c96f31f2fad8352193b
file="Godot_v${VERSION}_linux.x86_64"
curl -sSfL -o "${RUNNER_TEMP}/godot.zip" "https://github.com/godotengine/godot/releases/download/${VERSION}/${file}.zip"
echo "${SHA512}  ${RUNNER_TEMP}/godot.zip" | sha512sum --check
unzip -q -o "${RUNNER_TEMP}/godot.zip" -d "${RUNNER_TEMP}"
godot="${RUNNER_TEMP}/${file}"
"${godot}" --headless --path . --import
"${godot}" --headless --path . res://tests/run.tscn
