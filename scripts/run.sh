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

note() { printf '\033[33mnote:\033[0m %s\n' "$1" >&2; }

AD_HOC=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)

# macOS remembers "Always Allow" for MiQat's Keychain item only while the app's signature stays the same.
# An Apple Development certificate (free with an Apple ID in Xcode › Settings › Accounts) gives every build
# the same signature. Without one the app is signed ad hoc and macOS asks again after each build.
# Set MIQAT_SIGN_IDENTITY to pick a certificate, or to - for ad hoc signing.
signing() {
    local identity="${MIQAT_SIGN_IDENTITY:-}" team=""
    if [[ -z "$identity" ]]; then
        identity="$(security find-identity -v -p codesigning 2>/dev/null \
            | sed -n 's/.*"\(Apple Development: .*\)"$/\1/p' | head -n 1)"
    fi
    if [[ -n "$identity" && "$identity" != "-" ]]; then
        team="$(security find-certificate -c "$identity" -p 2>/dev/null \
            | openssl x509 -noout -subject 2>/dev/null \
            | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p' | head -n 1)"
    fi
    if [[ -n "$team" ]]; then
        SIGN=(CODE_SIGN_IDENTITY="$identity" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$team" PROVISIONING_PROFILE_SPECIFIER=)
        SIGNED_BY="$identity"
    else
        SIGN=("${AD_HOC[@]}")
        SIGNED_BY=""
    fi
}

xcbuild() {
    xcodebuild -project MiQat.xcodeproj -scheme MiQat -configuration Debug \
        -destination 'platform=macOS' -derivedDataPath "$BUILD_DIR" "$@" -quiet build
}

build() {
    check_xcode
    generate
    signing
    step "Building MiQat (first build downloads dependencies and takes a few minutes)"
    if [[ -n "$SIGNED_BY" ]]; then
        step "Signing with $SIGNED_BY"
        if ! xcbuild "${SIGN[@]}"; then
            note "Signing with $SIGNED_BY failed, building with an ad hoc signature instead."
            SIGNED_BY=""
            xcbuild "${AD_HOC[@]}"
        fi
    else
        xcbuild "${AD_HOC[@]}"
    fi
    [[ -d "$APP" ]] || fail "The build finished but $APP is missing."
    step "Built $APP"
    if [[ -z "$SIGNED_BY" ]]; then
        note "Signed ad hoc: macOS asks for the Keychain once after each build. Sign in with your Apple ID in Xcode › Settings › Accounts so it asks only once."
    fi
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
