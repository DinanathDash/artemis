#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Local Release build and in-place install into /Applications/Artemis.app
# without deleting or altering user settings or application data.
#
# Usage:
#   scripts/run_release.sh [options]
#
# Options:
#   --debug         Build Debug configuration instead of Release
#   --no-run        Build and install without launching /Applications/Artemis.app
#   --no-install    Build and sign into .build/ without updating /Applications/Artemis.app
#   --install-only  Skip xcodebuild and install the already-built product
#   --dry-run       Print resolved configuration and actions without modifying files or quitting the app
#   -h, --help      Show this help
set -euo pipefail

cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

CONFIG="Release"
BUILD=1
INSTALL=1
RUN=1
DRY_RUN=0

usage() {
  sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

while (($#)); do
  case "$1" in
    --debug) CONFIG="Debug" ;;
    --no-run) RUN=0 ;;
    --no-install) INSTALL=0; RUN=0 ;;
    --install-only) BUILD=0 ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help) usage 0 ;;
    *) echo "run_release.sh: unknown option: $1" >&2; usage 2 ;;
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

TARGET="/Applications/Artemis.app"
DERIVED=".build"
PRODUCTS_DIR="$DERIVED/Build/Products/$CONFIG"
PRODUCT="$PRODUCTS_DIR/Artemis.app"
ENTITLEMENTS="$DERIVED/Build/Intermediates.noindex/Artemis.build/$CONFIG/Artemis.build/Artemis.app.xcent"

# Resolve the release bundle ID so /Applications/Artemis.app stays attached to
# the user's real profile (`~/Library/Application Support/app.artemisbrowser.Artemis`)
# even if a prior build overwrote it with the xcodeproj default (`dev.findles.Artemis`).
RELEASE_BUNDLE_ID="app.artemisbrowser.Artemis"
INSTALLED_BUNDLE_ID=""
INSTALLED_MARKETING=""
INSTALLED_BUILD=""
if [[ -f "$TARGET/Contents/Info.plist" ]]; then
  INSTALLED_BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$TARGET/Contents/Info.plist" 2>/dev/null || true)
  INSTALLED_MARKETING=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$TARGET/Contents/Info.plist" 2>/dev/null || true)
  INSTALLED_BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$TARGET/Contents/Info.plist" 2>/dev/null || true)
fi

if [[ -n "${ARTEMIS_BUNDLE_ID:-}" ]]; then
  BUNDLE_ID="$ARTEMIS_BUNDLE_ID"
elif [[ -d "$HOME/Library/Application Support/$RELEASE_BUNDLE_ID" ]]; then
  BUNDLE_ID="$RELEASE_BUNDLE_ID"
elif [[ -n "$INSTALLED_BUNDLE_ID" ]]; then
  BUNDLE_ID="$INSTALLED_BUNDLE_ID"
else
  BUNDLE_ID="$RELEASE_BUNDLE_ID"
fi

if [[ -n "$INSTALLED_BUNDLE_ID" && "$INSTALLED_BUNDLE_ID" != "$BUNDLE_ID" ]]; then
  echo "run_release.sh: warning: $TARGET currently has bundle ID $INSTALLED_BUNDLE_ID; switching to $BUNDLE_ID." >&2
fi

if [[ "$INSTALLED_BUNDLE_ID" == "$BUNDLE_ID" ]]; then
  MARKETING_VER="${MARKETING_VERSION:-${INSTALLED_MARKETING:-1.0}}"
  BUILD_NUM="${CURRENT_PROJECT_VERSION:-${INSTALLED_BUILD:-1}}"
else
  MARKETING_VER="${MARKETING_VERSION:-1.0}"
  BUILD_NUM="${CURRENT_PROJECT_VERSION:-1}"
fi
IDENTITY=$(resolve_identity)

if [[ -z "$IDENTITY" ]]; then
  echo "run_release.sh: no Apple Development / Mac Developer signing identity found in Keychain." >&2
  echo "Set ARTEMIS_SIGN_IDENTITY or create .signing-identity (pack.sh requires a real certificate)." >&2
  exit 1
fi

GIT_SHA="$(git rev-parse --short=8 HEAD 2>/dev/null || echo unknown)$(git diff --quiet HEAD 2>/dev/null || echo -dirty)"

printf 'Config:     %s\n' "$CONFIG"
printf 'Bundle ID:  %s\n' "$BUNDLE_ID"
printf 'Version:    %s (%s)\n' "$MARKETING_VER" "$BUILD_NUM"
printf 'Git SHA:    %s\n' "$GIT_SHA"
printf 'Identity:   %s\n' "$IDENTITY"
printf 'Target:     %s\n' "$TARGET"
DATA_DIR_NAME="$BUNDLE_ID"
[[ "$BUNDLE_ID" == "dev.findles.Artemis" ]] && DATA_DIR_NAME="Artemis"
printf 'Data Dir:   %s\n' "$HOME/Library/Application Support/$DATA_DIR_NAME"

if (( DRY_RUN )); then
  printf '\n[dry-run] Would build Artemis (%s), embed signed add-ons, verify signature' "$CONFIG"
  if (( INSTALL )); then
    printf ', politely quit %s, swap %s via ditto without touching ~/Library' "${INSTALLED_BUNDLE_ID:-$BUNDLE_ID}" "$TARGET"
    (( RUN )) && printf ', and relaunch %s' "$TARGET"
  fi
  printf '.\n'
  exit 0
fi

if (( BUILD )); then
  step "Building Artemis ($CONFIG)"
  # Force relink so the dSYM matches the current binary before stripping/re-signing.
  rm -f "$PRODUCT/Contents/MacOS/Artemis"
  BUILD_LOG="$DERIVED/release-build.log"
  mkdir -p "$DERIVED"
  if ! xcodebuild \
    -scheme Artemis \
    -configuration "$CONFIG" \
    -destination 'platform=macOS' \
    -derivedDataPath "$DERIVED" \
    ARTEMIS_BUNDLE_ID="$BUNDLE_ID" \
    MARKETING_VERSION="$MARKETING_VER" \
    CURRENT_PROJECT_VERSION="$BUILD_NUM" \
    ARTEMIS_FEED_URL="" \
    ARTEMIS_CHANNEL="" \
    ARTEMIS_GIT_SHA="$GIT_SHA" \
    build 2>&1 | tee "$BUILD_LOG" | { grep -E "error:|warning: .*(unused|never)|BUILD" || true; }; then
    echo "run_release.sh: xcodebuild failed (tail of $BUILD_LOG):" >&2
    tail -n 40 "$BUILD_LOG" >&2
    exit 1
  fi

  [[ -d "$PRODUCT" ]] || { echo "run_release.sh: expected build product missing at $PRODUCT" >&2; exit 1; }
  /usr/libexec/PlistBuddy -c "Set :ArtemisGitSHA $GIT_SHA" "$PRODUCT/Contents/Info.plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :ArtemisGitSHA string $GIT_SHA" "$PRODUCT/Contents/Info.plist"

  if [[ "$CONFIG" == "Release" && -d "$PRODUCT.dSYM" ]]; then
    step "Archiving dSYM"
    for uuid in $(xcrun dwarfdump --uuid "$PRODUCT/Contents/MacOS/Artemis" | awk '{print $2}'); do
      dst="$HOME/Library/Developer/Artemis/dSYMs/$uuid/Artemis.app.dSYM"
      rm -rf "$dst"
      mkdir -p "$(dirname "$dst")"
      ditto "$PRODUCT.dSYM" "$dst"
    done
  fi

  step "Packing and signing embedded add-ons"
  tools/addons/pack.sh "$PRODUCT" "$PRODUCTS_DIR" "$DERIVED/addons" "$IDENTITY" --embed

  step "Signing app bundle ($IDENTITY)"
  codesign --force --deep --options runtime --sign "$IDENTITY" \
    --entitlements "$ENTITLEMENTS" --generate-entitlement-der "$PRODUCT"
fi

[[ -d "$PRODUCT" ]] || { echo "run_release.sh: product not found at $PRODUCT (run without --install-only)" >&2; exit 1; }
BUILT_BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$PRODUCT/Contents/Info.plist" 2>/dev/null || true)
if [[ "$BUILT_BUNDLE_ID" != "$BUNDLE_ID" ]]; then
  echo "run_release.sh: refusing to install: $PRODUCT has bundle ID '$BUILT_BUNDLE_ID', expected '$BUNDLE_ID' (rebuild without --install-only)." >&2
  exit 1
fi
codesign --verify --deep --strict "$PRODUCT"

if (( ! INSTALL )); then
  printf '\nBuilt and signed: %s (%s)\n' "$PRODUCT" "$GIT_SHA"
  exit 0
fi

step "Updating $TARGET in place (preserving user settings and data)"
if [[ -d "$TARGET" ]]; then
  QUIT_ID="${INSTALLED_BUNDLE_ID:-$BUNDLE_ID}"
  osascript -e "with timeout of 10 seconds" \
    -e "if application id \"$QUIT_ID\" is running then tell application id \"$QUIT_ID\" to quit" \
    -e "end timeout" 2>/dev/null || true
  for _ in {1..30}; do
    pgrep -qf "^$TARGET/Contents/MacOS/" || break
    sleep 1
  done
  if pgrep -qf "^$TARGET/Contents/MacOS/"; then
    pkill -f "^$TARGET/Contents/MacOS/" 2>/dev/null || true
    for _ in {1..10}; do
      pgrep -qf "^$TARGET/Contents/MacOS/" || break
      sleep 0.5
    done
  fi
fi

SWAPPING=0
restore_release_target() {
  (( SWAPPING )) || return 0
  SWAPPING=0
  if [[ -d "$TARGET.old" ]]; then
    rm -rf "$TARGET"
    mv "$TARGET.old" "$TARGET" 2>/dev/null || true
  fi
}
trap restore_release_target ERR INT TERM

rm -rf "$TARGET.old"
SWAPPING=1
mv "$TARGET" "$TARGET.old" 2>/dev/null || true
if ! ditto "$PRODUCT" "$TARGET"; then
  restore_release_target
  echo "run_release.sh: failed to copy $PRODUCT to $TARGET; restored previous app." >&2
  exit 1
fi
SWAPPING=0
trap - ERR INT TERM
rm -rf "$TARGET.old" 2>/dev/null || true
xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
touch "$TARGET"
codesign --verify --deep --strict "$TARGET"

if (( RUN )); then
  step "Launching $TARGET"
  open -a "$TARGET"
fi

printf '\nUpdated %s (%s, bundle %s %s (%s))\n' \
  "$TARGET" "$GIT_SHA" "$BUNDLE_ID" "$MARKETING_VER" "$BUILD_NUM"
