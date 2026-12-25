#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Dev loop for Artemis: build Debug, install it as /Applications/Artemis Dev.app
# with its own isolated bundle ID (dev.findles.Artemis.dev), preferences, data folder,
# and Keychain items so /Applications/Artemis.app and its data are never touched.
#
# Usage:
#   scripts/quick_run.sh [options]
#
# Options:
#   --fast        Skip -O / whole-module optimization for faster incremental builds
#   --no-run      Build and install /Applications/Artemis Dev.app without launching it
#   --clean       Remove dev derived data and isolated dev data/preferences before building
#   --dry-run     Print resolved configuration and actions without building or modifying files
#   -h, --help    Show this help
set -euo pipefail

cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

APP_NAME="Artemis Dev"
BUNDLE_ID="${ARTEMIS_DEV_BUNDLE_ID:-dev.findles.Artemis.dev}"
DERIVED=".build/dev"
PRODUCTS_DIR="$DERIVED/Build/Products/Debug"
BUILT_APP="$PRODUCTS_DIR/Artemis.app"
STAGED_APP="$DERIVED/$APP_NAME.app"
ENTITLEMENTS="$DERIVED/Build/Intermediates.noindex/Artemis.build/Debug/Artemis.build/Artemis.app.xcent"
TARGET="/Applications/$APP_NAME.app"

OPTIMIZED=1
RUN=1
CLEAN=0
DRY_RUN=0

usage() {
  sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

while (($#)); do
  case "$1" in
    --fast) OPTIMIZED=0 ;;
    --no-run) RUN=0 ;;
    --clean) CLEAN=1 ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help) usage 0 ;;
    *) echo "quick_run.sh: unknown option: $1" >&2; usage 2 ;;
  esac
  shift
done

step() { printf '\n==> %s\n' "$1"; }

resolve_identity() {
  if [[ -n "${ARTEMIS_SIGN_IDENTITY:-}" ]]; then
    printf '%s\n' "$ARTEMIS_SIGN_IDENTITY"
    return
  fi
  local top common file
  top=$(git rev-parse --show-toplevel 2>/dev/null || true)
  common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
  for file in ${top:+"$top/.signing-identity"} ${common:+"$common/../.signing-identity"}; do
    if [[ -f "$file" ]]; then
      cat "$file"
      return
    fi
  done
  security find-identity -v -p codesigning 2>/dev/null \
    | grep -E '"(Apple Development|Mac Developer):' \
    | head -n 1 \
    | sed -E 's/.*"([^"]+)".*/\1/' || true
}

IDENTITY=$(resolve_identity)
if [[ -z "$IDENTITY" ]]; then
  echo "quick_run.sh: no Apple Development / Mac Developer signing identity found in Keychain." >&2
  echo "Set ARTEMIS_SIGN_IDENTITY or create .signing-identity (pack.sh requires a real certificate)." >&2
  exit 1
fi

GIT_SHA="$(git rev-parse --short=8 HEAD 2>/dev/null || echo unknown)$(git diff --quiet HEAD 2>/dev/null || echo -dirty)"

printf 'App Name:   %s\n' "$APP_NAME"
printf 'Bundle ID:  %s\n' "$BUNDLE_ID"
printf 'Config:     Debug%s\n' "$( (( OPTIMIZED )) && echo ' (-O, wholemodule)' || echo ' (-Onone, fast)' )"
printf 'Git SHA:    %s\n' "$GIT_SHA"
printf 'Identity:   %s\n' "$IDENTITY"
printf 'Target:     %s\n' "$TARGET"
printf 'Data Dir:   %s\n' "$HOME/Library/Application Support/$BUNDLE_ID"

if (( DRY_RUN )); then
  printf '\n[dry-run] Would build %s, embed signed add-ons, install to %s without touching /Applications/Artemis.app or ~/Library/Application Support/app.artemisbrowser.Artemis%s.\n' \
    "$APP_NAME" "$TARGET" "$( (( RUN )) && echo ', and relaunch it' || true )"
  exit 0
fi

stop_dev_app() {
  osascript -e "with timeout of 10 seconds" \
    -e "if application id \"$BUNDLE_ID\" is running then tell application id \"$BUNDLE_ID\" to quit" \
    -e "end timeout" 2>/dev/null || true
  for _ in {1..30}; do
    pgrep -qf "^$TARGET/Contents/MacOS/" || return 0
    sleep 1
  done
  pkill -f "^$TARGET/Contents/MacOS/" 2>/dev/null || true
  for _ in {1..10}; do
    pgrep -qf "^$TARGET/Contents/MacOS/" || return 0
    sleep 0.5
  done
  pkill -9 -f "^$TARGET/Contents/MacOS/" 2>/dev/null || true
}

if (( CLEAN )); then
  step "Cleaning dev build cache and isolated dev state ($BUNDLE_ID)"
  stop_dev_app
  defaults delete "$BUNDLE_ID" 2>/dev/null || true
  rm -rf "$DERIVED" \
    "$HOME/Library/WebKit/$BUNDLE_ID" \
    "$HOME/Library/Caches/$BUNDLE_ID" \
    "$HOME/Library/HTTPStorages/$BUNDLE_ID" \
    "$HOME/Library/HTTPStorages/$BUNDLE_ID.binarycookies" \
    "$HOME/Library/Application Support/$BUNDLE_ID" \
    "$HOME/Library/Preferences/$BUNDLE_ID.plist" \
    "$HOME/Library/Saved Application State/$BUNDLE_ID.savedState"
fi

OPT_FLAGS=()
if (( OPTIMIZED )); then
  OPT_FLAGS=(SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule)
fi

step "Building $APP_NAME (Debug)"
mkdir -p "$DERIVED"
BUILD_LOG="$DERIVED/dev-build.log"
rm -f "$BUILT_APP/Contents/MacOS/Artemis"
if ! xcodebuild \
  -scheme Artemis \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED" \
  ARTEMIS_BUNDLE_ID="$BUNDLE_ID" \
  ARTEMIS_FEED_URL="" \
  ARTEMIS_CHANNEL="" \
  ARTEMIS_GIT_SHA="$GIT_SHA" \
  "${OPT_FLAGS[@]+"${OPT_FLAGS[@]}"}" \
  build 2>&1 | tee "$BUILD_LOG" | { grep -E "error:|warning: .*(unused|never)|BUILD" || true; }; then
  echo "quick_run.sh: xcodebuild failed (tail of $BUILD_LOG):" >&2
  tail -n 40 "$BUILD_LOG" >&2
  exit 1
fi

[[ -d "$BUILT_APP" ]] || { echo "quick_run.sh: built app missing at $BUILT_APP" >&2; exit 1; }

step "Staging isolated $APP_NAME bundle"
rm -rf "$STAGED_APP"
ditto "$BUILT_APP" "$STAGED_APP"
mv "$STAGED_APP/Contents/MacOS/Artemis" "$STAGED_APP/Contents/MacOS/$APP_NAME"
/usr/libexec/PlistBuddy \
  -c "Set :CFBundleIdentifier $BUNDLE_ID" \
  -c "Set :CFBundleExecutable $APP_NAME" \
  -c "Set :CFBundleName $APP_NAME" \
  "$STAGED_APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $APP_NAME" "$STAGED_APP/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string $APP_NAME" "$STAGED_APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :ArtemisGitSHA $GIT_SHA" "$STAGED_APP/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :ArtemisGitSHA string $GIT_SHA" "$STAGED_APP/Contents/Info.plist"
# Keep macOS default-browser and document associations tied to the main /Applications/Artemis.app.
/usr/libexec/PlistBuddy -c "Delete :CFBundleURLTypes" "$STAGED_APP/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Delete :CFBundleDocumentTypes" "$STAGED_APP/Contents/Info.plist" 2>/dev/null || true

step "Packing add-ons and signing ($IDENTITY)"
tools/addons/pack.sh "$STAGED_APP" "$PRODUCTS_DIR" "$DERIVED/addons" "$IDENTITY" --embed
codesign --force --deep --options runtime --sign "$IDENTITY" \
  --entitlements "$ENTITLEMENTS" --generate-entitlement-der "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"

step "Installing $TARGET"
stop_dev_app

SWAPPING=0
restore_dev_target() {
  (( SWAPPING )) || return 0
  SWAPPING=0
  if [[ -d "$TARGET.old" ]]; then
    rm -rf "$TARGET"
    mv "$TARGET.old" "$TARGET" 2>/dev/null || true
  fi
}
trap restore_dev_target ERR INT TERM

rm -rf "$TARGET.old"
SWAPPING=1
mv "$TARGET" "$TARGET.old" 2>/dev/null || true
if ! ditto "$STAGED_APP" "$TARGET"; then
  restore_dev_target
  echo "quick_run.sh: failed to copy $STAGED_APP to $TARGET; restored previous copy." >&2
  exit 1
fi
SWAPPING=0
trap - ERR INT TERM
rm -rf "$TARGET.old" "$STAGED_APP" 2>/dev/null || true
xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
touch "$TARGET"
codesign --verify --deep --strict "$TARGET"

if (( RUN )); then
  step "Launching $TARGET"
  open -a "$TARGET"
fi

printf '\n%s ready at %s (%s)\n' "$APP_NAME" "$TARGET" "$GIT_SHA"
