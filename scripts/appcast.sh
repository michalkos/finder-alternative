#!/bin/bash
# Writes build-release/dist/appcast.xml for a release built by scripts/release.sh, so Sparkle
# can offer it as an update. Called by .github/workflows/release.yml; see docs/RELEASING.md.
#
# Usage:
#   scripts/appcast.sh --version 1.2.3
#
# Reads (env):
#   SPARKLE_ED_PRIVATE_KEY  required, private EdDSA key (as printed by `generate_keys -x`)
#   GITHUB_REPOSITORY       optional owner/repo, default: the `gh` CLI's current repo
#   GH_TOKEN                for `gh` to fetch the previous appcast (keeps older entries)
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
DIST="$ROOT/build-release/dist"
APP_NAME=FinderAlt
# release.sh archives with -derivedDataPath build-release, so the SPM artifacts land there.
generate_appcast="$ROOT/build-release/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast"

version=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) version="${2:?--version needs a value}"; shift 2 ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 64 ;;
  esac
done
: "${version:?--version is required}"
: "${SPARKLE_ED_PRIVATE_KEY:?SPARKLE_ED_PRIVATE_KEY is required}"
repo="${GITHUB_REPOSITORY:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"

zip="$DIST/$APP_NAME-$version.zip"
[[ -f "$zip" ]] || { echo "Missing $zip; run scripts/release.sh first." >&2; exit 1; }
[[ -x "$generate_appcast" ]] || { echo "Missing $generate_appcast; run scripts/release.sh first." >&2; exit 1; }

# generate_appcast takes a folder of archives; an appcast.xml already in it is extended, so
# start from the latest release's feed to keep older entries (none yet on the first release).
work="$ROOT/build-release/appcast"
rm -rf "$work"
mkdir -p "$work"
cp "$zip" "$work/"
gh release download --repo "$repo" --pattern appcast.xml --dir "$work" 2>/dev/null \
  || echo "No previous appcast found; starting a new one."

printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$generate_appcast" \
  --ed-key-file - \
  --download-url-prefix "https://github.com/$repo/releases/download/v$version/" \
  --link "https://github.com/$repo" \
  "$work"

# generate_appcast silently skips signing when the app's SUPublicEDKey is missing or invalid
# (and only warns on a mismatch); Sparkle would then reject the update, so fail here instead.
if ! grep -q "sparkle:edSignature=\"[^\"]*\"[^>]*url=\"[^\"]*$APP_NAME-$version.zip\"\|url=\"[^\"]*$APP_NAME-$version.zip\"[^>]*sparkle:edSignature=" "$work/appcast.xml"; then
  echo "The appcast entry for $version has no EdDSA signature: does SUPublicEDKey in project.yml match SPARKLE_ED_PRIVATE_KEY?" >&2
  exit 1
fi

cp "$work/appcast.xml" "$DIST/appcast.xml"
echo "Wrote $DIST/appcast.xml"
