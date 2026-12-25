#!/bin/bash
# Packages Drive Manager for a release: a universal build (Apple silicon and Intel), signed and
# notarized, then a DMG, a ZIP and checksums in build/release/. Usage: VERSION=1.2.3 scripts/package.sh
#
# SIGN_IDENTITY   Developer ID Application certificate (hash or name). Unset: ad hoc signature,
#                 no notarization, and Gatekeeper will warn on other Macs.
# Notarization needs SIGN_IDENTITY and one of:
#   NOTARY_PROFILE                              a notarytool keychain profile (local use)
#   NOTARY_KEY, NOTARY_KEY_ID, NOTARY_ISSUER    an App Store Connect API key file (CI)
set -euo pipefail
cd "$(dirname "$0")/.."

: "${VERSION:?Set VERSION, for example VERSION=1.2.3}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "VERSION must be x.y.z" >&2; exit 1; }
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
ARCHS="arm64 x86_64"
export VERSION SIGN_IDENTITY ARCHS

notary=()
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  notary=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${NOTARY_KEY:-}" ]]; then
  notary=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
fi
if [[ "$SIGN_IDENTITY" == "-" && ${#notary[@]} -gt 0 ]]; then
  echo "Notarization needs SIGN_IDENTITY" >&2; exit 1
fi

notarize() {
  local log="$OUT/$(basename "$1")-notarization.json"
  xcrun notarytool submit "$1" "${notary[@]}" --wait --output-format json | tee "$log" || true
  grep -Eq '"status" *: *"Accepted"' "$log" || {
    id="$(sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' "$log" | head -1)"
    [[ -n "$id" ]] && xcrun notarytool log "$id" "${notary[@]}" || true
    echo "Apple did not accept $1" >&2; exit 1
  }
}

./build.sh
APP="build/Drive Manager.app"
OUT="build/release"
NAME="DriveManager-$VERSION-universal"
rm -rf "$OUT"; mkdir -p "$OUT"

archs="$(lipo -archs "$APP/Contents/MacOS/DriveManager" | tr ' ' '\n' | sort | xargs)"
[[ "$archs" == "arm64 x86_64" ]] || { echo "Expected arm64 and x86_64, got: $archs" >&2; exit 1; }
codesign --verify --strict --deep "$APP"

if [[ ${#notary[@]} -gt 0 ]]; then
  ditto -c -k --keepParent "$APP" "$OUT/notary-upload.zip"
  notarize "$OUT/notary-upload.zip"
  rm "$OUT/notary-upload.zip"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  spctl --assess --type execute --verbose "$APP"
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Drive Manager.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Drive Manager $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$OUT/$NAME.dmg"
hdiutil verify "$OUT/$NAME.dmg"
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  codesign --force --sign "$SIGN_IDENTITY" --timestamp "$OUT/$NAME.dmg"
fi
if [[ ${#notary[@]} -gt 0 ]]; then
  notarize "$OUT/$NAME.dmg"
  xcrun stapler staple "$OUT/$NAME.dmg"
  xcrun stapler validate "$OUT/$NAME.dmg"
fi

ditto -c -k --keepParent "$APP" "$OUT/$NAME.zip"
(cd "$OUT" && shasum -a 256 "$NAME.dmg" "$NAME.zip" > SHA256SUMS.txt)
echo "Packaged $OUT/$NAME.dmg and $OUT/$NAME.zip"
