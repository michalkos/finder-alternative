#!/bin/bash
# CI only: imports the Developer ID Application certificate into a throwaway keychain so
# codesign can use it without prompts. Locally, scripts/release.sh uses your login keychain.
#
# Env: DEVELOPER_ID_P12_BASE64, DEVELOPER_ID_P12_PASSWORD, RUNNER_TEMP (set by GitHub Actions).
# `--cleanup` deletes the keychain again.
set -euo pipefail

keychain="$RUNNER_TEMP/release-signing.keychain-db"

if [[ "${1:-}" == "--cleanup" ]]; then
  security delete-keychain "$keychain" 2>/dev/null || true
  exit 0
fi

: "${DEVELOPER_ID_P12_BASE64:?missing secret DEVELOPER_ID_P12_BASE64}"
: "${DEVELOPER_ID_P12_PASSWORD:?missing secret DEVELOPER_ID_P12_PASSWORD}"

# The keychain only lives for this job, so a random password is enough (no secret needed).
keychain_password=$(uuidgen)
p12="$RUNNER_TEMP/developer-id.p12"
trap 'rm -f "$p12"' EXIT
printf '%s' "$DEVELOPER_ID_P12_BASE64" | base64 --decode > "$p12"

security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$p12" -k "$keychain" -P "$DEVELOPER_ID_P12_PASSWORD" -f pkcs12 \
  -T /usr/bin/codesign -T /usr/bin/security
security set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain" > /dev/null
# Put it first in the search list so codesign finds the identity by name.
# shellcheck disable=SC2046
security list-keychains -d user -s "$keychain" $(security list-keychains -d user | tr -d '"')

security find-identity -v -p codesigning "$keychain"
