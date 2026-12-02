#!/usr/bin/env bash
# Release build with the app-size flags, and Live Talk always off.
# Usage, from mobile/:
#   tool/build_release.sh ios       # App Store IPA
#   tool/build_release.sh android   # Google Play app bundle (.aab)
#   tool/build_release.sh apk       # one APK per CPU type, for direct installs
set -euo pipefail
cd "$(dirname "$0")/.."

platform="${1:-}"
case "$platform" in
  ios|android|apk) ;;
  *) echo "Usage: tool/build_release.sh ios|android|apk" >&2; exit 64 ;;
esac

flutter="./.tooling/flutter/bin/flutter"
[ -x "$flutter" ] || flutter="flutter"
src=".env.firebase-beta.json"
[ -f "$src" ] || { echo "Missing mobile/$src" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
defines="$tmp/defines.json"
python3 - "$src" "$defines" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
kept = {k: v for k, v in data.items() if not k.startswith('LIVE_CALL')}
json.dump(kept, open(sys.argv[2], 'w'))
left_out = sorted(set(data) - set(kept))
print('Live Talk keys left out of this release build:', ', '.join(left_out) or 'none')
PY

version="$(sed -n 's/^version:[[:space:]]*//p' pubspec.yaml | tr -d '[:space:]')"
symbols="symbols/$platform-$version"

case "$platform" in
  ios)
    "$flutter" build ipa --release --dart-define-from-file="$defines" --split-debug-info="$symbols" ;;
  android)
    "$flutter" build appbundle --release --dart-define-from-file="$defines" --split-debug-info="$symbols" ;;
  apk)
    "$flutter" build apk --release --split-per-abi --dart-define-from-file="$defines" --split-debug-info="$symbols" ;;
esac

echo "Dart debug symbols: mobile/$symbols (keep a copy with this release)"
