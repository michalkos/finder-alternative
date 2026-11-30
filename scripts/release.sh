#!/bin/bash
# Builds a FinderAlt release: archive → sign → notarize → staple → zip + dmg.
# Called by .github/workflows/release.yml; also runs locally. See docs/RELEASING.md.
#
# Usage:
#   scripts/release.sh --dry-run [--version 1.2.3]   # ad-hoc signed, no notarization, no secrets
#   scripts/release.sh --version 1.2.3               # Developer ID signed + notarized
#
# Signed mode reads (env):
#   APPLE_TEAM_ID         required, 10-char team id
#   SIGNING_IDENTITY      optional, default "Developer ID Application" (must be in a searchable keychain)
#   Notarization credentials, one of:
#     NOTARY_KEYCHAIN_PROFILE                       profile saved by `xcrun notarytool store-credentials`
#     ASC_API_KEY_PATH + ASC_API_KEY_ID + ASC_API_ISSUER_ID   App Store Connect API key (.p8)
#   BUILD_NUMBER          optional CFBundleVersion, default: commit count of HEAD
#
# Outputs in build-release/dist/: FinderAlt-<version>.zip, FinderAlt-<version>.dmg, SHA256SUMS.txt
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
OUT="$ROOT/build-release"
DIST="$OUT/dist"
APP_NAME=FinderAlt

dry_run=false
version=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) dry_run=true; shift ;;
    --version) version="${2:?--version needs a value}"; shift 2 ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 64 ;;
  esac
done

if [[ -z "$version" ]]; then
  if tag=$(git describe --tags --exact-match 2>/dev/null); then
    version="${tag#v}"
  elif $dry_run; then
    version="0.0.0"
  else
    echo "No --version given and HEAD has no tag." >&2; exit 64
  fi
fi
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "Version '$version' is not semver (1.2.3 or 1.2.3-beta.1)." >&2; exit 64
fi
build_number="${BUILD_NUMBER:-$(git rev-list --count HEAD)}"

identity="${SIGNING_IDENTITY:-Developer ID Application}"
if ! $dry_run; then
  : "${APPLE_TEAM_ID:?APPLE_TEAM_ID is required for a signed release (or pass --dry-run)}"
  if [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
    notary_auth=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
  elif [[ -n "${ASC_API_KEY_PATH:-}" && -n "${ASC_API_KEY_ID:-}" && -n "${ASC_API_ISSUER_ID:-}" ]]; then
    notary_auth=(--key "$ASC_API_KEY_PATH" --key-id "$ASC_API_KEY_ID" --issuer "$ASC_API_ISSUER_ID")
  else
    echo "Set NOTARY_KEYCHAIN_PROFILE or ASC_API_KEY_PATH/ASC_API_KEY_ID/ASC_API_ISSUER_ID." >&2; exit 64
  fi
fi

step() { printf '\n==> %s\n' "$*"; }

step "FinderAlt $version ($build_number), $($dry_run && echo 'dry run: ad-hoc, not notarized' || echo "signed: $identity")"
rm -rf "$OUT/$APP_NAME.xcarchive" "$DIST"
mkdir -p "$DIST"

step "Generate project"
xcodegen generate --quiet

# The Info.plist is generated from project.yml with a literal version, so stamp a copy
# and point the build at it instead of editing tracked files.
# (Not at the derived-data root: xcodebuild writes its own Info.plist there.)
plist="$OUT/stamped/Info.plist"
mkdir -p "$OUT/stamped"
cp Sources/App/Info.plist "$plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" -c "Set :CFBundleVersion $build_number" "$plist"

if $dry_run; then
  signing=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual)
else
  # Developer ID + secure timestamp + no get-task-allow: what notarization requires.
  # Hardened Runtime comes from project.yml.
  signing=(
    CODE_SIGN_IDENTITY="$identity" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$APPLE_TEAM_ID"
    OTHER_CODE_SIGN_FLAGS=--timestamp CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
  )
fi

step "Archive"
xcodebuild archive \
  -scheme "$APP_NAME" \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$OUT" \
  -archivePath "$OUT/$APP_NAME.xcarchive" \
  INFOPLIST_FILE="$plist" \
  "${signing[@]}" \
  -quiet

# The archive's app is already signed with the final identity, so no -exportArchive step.
app="$DIST/$APP_NAME.app"
ditto "$OUT/$APP_NAME.xcarchive/Products/Applications/$APP_NAME.app" "$app"

if ! $dry_run; then
  # Xcode re-signs Sparkle.framework but not its nested helpers, which ship ad-hoc signed;
  # notarization rejects those. Sign inside-out (Sparkle's documented order), then the app again.
  step "Sign Sparkle helpers"
  sparkle="$app/Contents/Frameworks/Sparkle.framework"
  sign=(codesign --force --sign "$identity" --options runtime --timestamp)
  "${sign[@]}" "$sparkle/Versions/B/XPCServices/Installer.xpc"
  "${sign[@]}" --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
  "${sign[@]}" "$sparkle/Versions/B/Autoupdate"
  "${sign[@]}" "$sparkle/Versions/B/Updater.app"
  "${sign[@]}" "$sparkle"
  "${sign[@]}" --preserve-metadata=entitlements,requirements,flags "$app"
fi

step "Verify signature"
codesign --verify --deep --strict --verbose=2 "$app"
codesign -dv "$app" 2>&1 | grep -E '^(Identifier|Authority|TeamIdentifier|Signature|Runtime|Timestamp)' || true

zip_path="$DIST/$APP_NAME-$version.zip"
dmg_path="$DIST/$APP_NAME-$version.dmg"

step "Create dmg"
staging="$OUT/dmg-staging"
rm -rf "$staging"
mkdir -p "$staging"
ditto "$app" "$staging/$APP_NAME.app"
ln -s /Applications "$staging/Applications"
hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$staging" -fs APFS -format UDZO -ov "$dmg_path"
rm -rf "$staging"

if ! $dry_run; then
  codesign --sign "$identity" --timestamp "$dmg_path"

  # Notarizing the dmg also notarizes the app inside it, so one submission covers both
  # and the app can be stapled afterwards.
  step "Notarize (this waits for Apple, usually a few minutes)"
  # Check the status ourselves and print Apple's log on rejection; otherwise the failure
  # only surfaces later as an opaque stapler error.
  result=$(xcrun notarytool submit "$dmg_path" "${notary_auth[@]}" --wait --timeout 30m --output-format json) || true
  echo "$result"
  status=$(plutil -extract status raw - <<< "$result" 2>/dev/null || echo unknown)
  if [[ "$status" != Accepted ]]; then
    if submission=$(plutil -extract id raw - <<< "$result" 2>/dev/null); then
      xcrun notarytool log "$submission" "${notary_auth[@]}" || true
    fi
    echo "Notarization failed (status: $status)." >&2; exit 1
  fi

  step "Staple"
  xcrun stapler staple "$dmg_path"
  xcrun stapler staple "$app"
  spctl --assess --type execute --verbose=2 "$app"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg_path"
fi

step "Create zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip_path"
rm -rf "$app"

(cd "$DIST" && shasum -a 256 "$(basename "$zip_path")" "$(basename "$dmg_path")" > SHA256SUMS.txt)

step "Done"
ls -lh "$DIST"
