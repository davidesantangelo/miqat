#!/usr/bin/env bash
# Captures the README screenshots from the real app, filled with the sample chats of demo mode (App/Sources/Demo.swift).
# The app draws its own window at twice its size, so the images are sharp on Retina displays even when the Mac
# running this has a standard display, as GitHub's macOS runners do.
# Usage: scripts/screenshots.sh [output folder, default docs/screenshots]
set -euo pipefail

cd "$(dirname "$0")/.."
OUT="${1:-docs/screenshots}"
APP="build/Build/Products/Debug/MiQat.app"
CONTAINER="$HOME/Library/Containers/com.miqat.MiQat/Data"
mkdir -p "$OUT"

scripts/run.sh build

capture() {
    local chat="$1" appearance="$2" name="$1-$2.png" pid=""
    rm -f "$CONTAINER/$name"
    # Opened with `open` so the app comes to the front and its window is active.
    open -n -F "$APP" --args -demo YES -demoChat "$chat" -appearance "$appearance" -demoSnapshot "$name" \
        -AppleShowScrollBars WhenScrolling -ApplePersistenceIgnoreState YES
    for _ in $(seq 1 60); do
        sleep 1
        pid="$(pgrep -n -f "$APP/Contents/MacOS/MiQat" || true)"
        [[ -z "$pid" && -f "$CONTAINER/$name" ]] && break
    done
    [[ -f "$CONTAINER/$name" ]] || { [[ -n "$pid" ]] && kill "$pid"; echo "error: no screenshot for $chat/$appearance" >&2; exit 1; }
    mv "$CONTAINER/$name" "$OUT/$name"
    echo "==> $OUT/$name"
}

for appearance in light dark; do
    capture code "$appearance"
    capture group "$appearance"
done
