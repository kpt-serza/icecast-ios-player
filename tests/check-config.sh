#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
{ printf 'import Foundation\n'; sed -n '/^struct StationConfig:/,/^struct Track:/p' IcecastRadio/RadioApp.swift | sed '$d'; cat <<'SWIFT'
precondition(StationConfig().stream.isEmpty)
precondition(!StationConfig().valid)
precondition(StationConfig.url("http://radio.example.com/live") == nil)
precondition(StationConfig.url("https://user:pass@radio.example.com/live") == nil)
precondition(StationConfig.url("https://radio.example.com/live?token=example") == nil)
precondition(StationConfig.url("https://radio.example.com/live") != nil)
var config = StationConfig()
config.stream = "https://radio.example.com/live"
precondition(config.valid)
config.status = "http://radio.example.com/status"
precondition(!config.valid)
print("Station configuration checks passed.")
SWIFT
} > "$work/main.swift"
swift "$work/main.swift"
