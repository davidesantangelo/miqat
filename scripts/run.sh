#!/usr/bin/env bash
# Builds MiQat from source and opens it. Usage: scripts/run.sh [build|run|two|test|dmg|clean]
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

# A disk image to share MiQat with others: a universal Release build next to a link to /Applications.
# With a "Developer ID Application" certificate the app and the image are signed for distribution, and with
# MIQAT_NOTARY_PROFILE (made once with `xcrun notarytool store-credentials`) Apple notarizes the image, so it
# opens on any Mac without warnings. Otherwise the app is signed ad hoc and the recipient must approve it once.
dmg() {
    check_xcode
    generate
    local identity="${MIQAT_DIST_IDENTITY:-}" team="" args
    if [[ -z "$identity" ]]; then
        identity="$(security find-identity -v -p codesigning 2>/dev/null \
            | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -n 1)"
    fi
    if [[ -n "$identity" && "$identity" != "-" ]]; then
        team="$(security find-certificate -c "$identity" -p 2>/dev/null \
            | openssl x509 -noout -subject 2>/dev/null \
            | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p' | head -n 1)"
    fi
    if [[ -n "$team" ]]; then
        # Notarization requires the hardened runtime and a secure timestamp.
        args=(CODE_SIGN_IDENTITY="$identity" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$team"
              PROVISIONING_PROFILE_SPECIFIER= ENABLE_HARDENED_RUNTIME=YES "OTHER_CODE_SIGN_FLAGS=--timestamp")
        step "Signing for distribution with $identity"
    else
        args=("${AD_HOC[@]}")
        identity=""
    fi

    step "Building MiQat for release (Apple silicon and Intel)"
    xcodebuild -project MiQat.xcodeproj -scheme MiQat -configuration Release \
        -destination 'generic/platform=macOS' -derivedDataPath "$BUILD_DIR" "${args[@]}" -quiet build
    local app="$BUILD_DIR/Build/Products/Release/MiQat.app"
    [[ -d "$app" ]] || fail "The build finished but $app is missing."
    codesign --verify --deep --strict "$app" || fail "The app's signature is not valid."

    local version out stage
    version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null || true)"
    out="$BUILD_DIR/MiQat-${version:-1.0}.dmg"
    stage="$(mktemp -d)"
    ditto "$app" "$stage/MiQat.app"
    ln -s /Applications "$stage/Applications"
    step "Creating $out"
    rm -f "$out"
    hdiutil create -quiet -volname "MiQat" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$out"
    rm -rf "$stage"

    if [[ -n "$identity" ]]; then
        codesign --force --sign "$identity" --timestamp "$out"
        if [[ -n "${MIQAT_NOTARY_PROFILE:-}" ]]; then
            step "Notarizing (this usually takes a few minutes)"
            xcrun notarytool submit "$out" --keychain-profile "$MIQAT_NOTARY_PROFILE" --wait
            xcrun stapler staple "$out"
            step "Notarized $out"
        else
            note "Signed but not notarized. Set MIQAT_NOTARY_PROFILE so it opens without warnings on other Macs."
        fi
    else
        note "Signed ad hoc. The first time, the recipient opens MiQat, then clicks Open Anyway in System Settings › Privacy & Security."
    fi
    step "Ready to share: $out"
}

case "${1:-run}" in
    build) build ;;
    run)
        build
        step "Opening MiQat"
        open "$APP"
        ;;
    two)
        # A second, separate MiQat (its own identity, messages and port) next to the usual one,
        # to try a conversation on a single Mac.
        build
        step "Opening MiQat and a second profile, \"${MIQAT_PROFILE:-Second}\""
        open "$APP"
        open -n "$APP" --args -profile "${MIQAT_PROFILE:-Second}"
        ;;
    test)
        check_xcode
        (cd Packages/MiQatKit && swift test)
        ;;
    dmg) dmg ;;
    clean) rm -rf "$BUILD_DIR" MiQat.xcodeproj ;;
    *) fail "Unknown command '$1'. Use: build, run, two, test, dmg or clean." ;;
esac
