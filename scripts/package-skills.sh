#!/usr/bin/env bash
# package-skills.sh: zip each skill for upload to the Claude desktop app
# (Plugins > Add > Upload plugin) or a GitHub Release.
#   scripts/package-skills.sh [out-dir]     (default: ./dist)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/dist}"; mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"   # absolute: zip runs from skills/
for d in "$ROOT"/skills/*/; do
  name="$(basename "$d")"
  [ -f "$d/SKILL.md" ] || continue
  rm -f "$OUT/$name.zip"
  (cd "$ROOT/skills" && zip -qr -X "$OUT/$name.zip" "$name" -x '*.DS_Store')
  echo "$OUT/$name.zip"
done
