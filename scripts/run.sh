#!/usr/bin/env bash
# Builds MiQat from source and opens it. Usage: scripts/run.sh [build|run|test|clean]
set -euo pipefail

cd "$(dirname "$0")/.."
BUILD_DIR="build"
APP="$BUILD_DIR/Build/Products/Debug/MiQat.app"

fail() { printf '\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\033[1m==> %s\033[0m\n' "$1"; }

check_xcode() {
    # Command Line Tools alone can't build a macOS app: the full Xcode is needed.
    local developer
    developer="$(xcode-select -p 2>/dev/null || true)"
    if [[ -z "$developer" || "$developer" == *CommandLineTools* ]]; then
        if [[ -d /Applications/Xcode.app ]]; then
            fail "Xcode is installed but not selected. Run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
        fi
        fail "Xcode is required (the Command Line Tools are not enough). Install it from the App Store, open it once, then run this again."
    fi
    xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1 \
        || fail "Xcode needs to finish its setup. Run: sudo xcodebuild -runFirstLaunch"
}

generate() {
    if ! command -v xcodegen >/dev/null 2>&1; then
        command -v brew >/dev/null 2>&1 || fail "XcodeGen is missing. Install Homebrew (https://brew.sh), then run: brew install xcodegen"
        step "Installing XcodeGen"
        brew install xcodegen
    fi
    step "Generating MiQat.xcodeproj"
    xcodegen generate --quiet
}

build() {
    check_xcode
    generate
    step "Building MiQat (first build downloads dependencies and takes a few minutes)"
    # Signed ad hoc ("Sign to Run Locally"), so no Apple developer account is needed.
    xcodebuild -project MiQat.xcodeproj -scheme MiQat -configuration Debug \
        -destination 'platform=macOS' -derivedDataPath "$BUILD_DIR" \
        CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
        -quiet build
    [[ -d "$APP" ]] || fail "The build finished but $APP is missing."
    step "Built $APP"
}

case "${1:-run}" in
    build) build ;;
    run)
        build
        step "Opening MiQat"
        open "$APP"
        ;;
    test)
        check_xcode
        (cd Packages/MiQatKit && swift test)
        ;;
    clean) rm -rf "$BUILD_DIR" MiQat.xcodeproj ;;
    *) fail "Unknown command '$1'. Use: build, run, test or clean." ;;
esac
