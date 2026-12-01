# Releasing Pairpane

Pushing a tag `v<semver>` (for example `v0.2.0`, or `v0.2.0-beta.1` for a prerelease) runs
`.github/workflows/release.yml`. The workflow archives the app in Release, signs it with Developer
ID, notarizes and staples it, and attaches a zip, a dmg, `SHA256SUMS.txt` and (for non-prereleases)
the Sparkle `appcast.xml` to a GitHub Release for the tag. The steps themselves live in
`scripts/release.sh` and `scripts/appcast.sh`, which also run locally.

CI (`.github/workflows/ci.yml`) is separate. It runs XcodeGen, build and tests on every PR and
every push to `master`, and skips changes that only touch docs.

## Versions

- `CFBundleShortVersionString` comes from the tag with the `v` removed. The script stamps it
  into a copy of the generated `Info.plist` (`build-release/stamped/`), so `project.yml` and the
  tracked plist keep their placeholder version.
- `CFBundleVersion` is the commit count of the tagged commit (`git rev-list --count HEAD`).
  It only ever goes up, which Sparkle needs. Override it with `BUILD_NUMBER`.
- A tag that contains `-` (such as `v1.0.0-rc.1`) is published as a prerelease.
- Sparkle decides whether an update is newer by `CFBundleVersion` (`sparkle:version` in the
  appcast), not by the short version string, so suffixes such as `0.1.0-rc.1` don't affect it.
  The commit count keeps that ordering correct.

## Required secrets

The release job runs in the `release` environment, and its secrets belong there, not at
repository level: *Settings → Environments → release → Environment secrets*. The environment only
deploys `v*` tags, and the "Release tags" ruleset lets only admins create, move or delete those
tags, so nobody else can trigger a signed build. The workflows refer to the secrets by name only.

| Secret | What it is |
|---|---|
| `DEVELOPER_ID_P12_BASE64` | The "Developer ID Application" certificate with its private key, exported as `.p12` and base64-encoded |
| `DEVELOPER_ID_P12_PASSWORD` | The password you set when exporting the `.p12` |
| `APPLE_TEAM_ID` | Your 10-character Apple Developer Team ID |
| `ASC_API_KEY_P8` | Contents of the App Store Connect API key file (`AuthKey_XXXXXXXXXX.p8`), used by `notarytool` |
| `ASC_API_KEY_ID` | The key's ID (the `XXXXXXXXXX` in the file name) |
| `ASC_API_ISSUER_ID` | Issuer ID shown at the top of the App Store Connect *Integrations → Team Keys* page |
| `SPARKLE_ED_PRIVATE_KEY` | Private EdDSA key that signs Sparkle updates (see [Sparkle updates](#sparkle-updates)). Optional: without it, releases ship with no appcast |

No keychain password secret is needed. CI creates a throwaway keychain with a random password
(`scripts/ci-import-certificate.sh`) and deletes it when the job ends.

### Creating them

1. **Developer ID Application certificate.** This needs a paid Apple Developer Program
   membership, and only the Account Holder can create the certificate. In Xcode, open
   *Settings → Accounts → (team) → Manage Certificates… → + → Developer ID Application*. You can
   also create it at developer.apple.com under *Certificates, IDs & Profiles*.
2. **Export it as .p12.** In Keychain Access, open *login → My Certificates*, right-click
   "Developer ID Application: … (TEAMID)", choose *Export…*, save it as `.p12` and set a password.
   Then copy it base64-encoded to the clipboard:
   ```sh
   base64 -i DeveloperID.p12 | pbcopy   # paste into DEVELOPER_ID_P12_BASE64
   ```
   Delete the `.p12` file afterwards.
3. **Team ID.** Find it at developer.apple.com under *Account → Membership details*, or in the
   certificate name.
4. **App Store Connect API key.** In App Store Connect, open *Users and Access → Integrations →
   App Store Connect API → Team Keys → +* and give the key the *Developer* role. Download the
   `.p8` file; Apple lets you download it only once. Paste the file contents into
   `ASC_API_KEY_P8`, and put the Key ID and Issuer ID into the other two secrets.

With the `gh` CLI, you can set each secret from a file or from stdin:
```sh
gh secret set ASC_API_KEY_P8 --env release < AuthKey_XXXXXXXXXX.p8
gh secret set APPLE_TEAM_ID --env release --body ABCDE12345
```

## Sparkle updates

The app checks `SUFeedURL`
(`https://github.com/michalkos/pairpane/releases/latest/download/appcast.xml`). That URL
always points at the newest **non-prerelease** GitHub Release, so prereleases are never offered as
updates and get no appcast. `scripts/appcast.sh` runs Sparkle's `generate_appcast` on the release
zip. It starts from the previous release's `appcast.xml`, so older entries are kept, signs the new
entry with the EdDSA key, and fails if the entry ends up unsigned. In signed mode,
`scripts/release.sh` also re-signs Sparkle's nested helpers (XPC services, `Autoupdate`,
`Updater.app`) with Developer ID, because Sparkle ships them ad hoc signed and notarization would
reject them.

Until `SUPublicEDKey` holds a real key, the app doesn't start Sparkle at all and *Check for
Updates…* stays disabled. Sparkle would otherwise show a "failed to start" alert.

### One-time setup

1. **Generate the key pair.** Use Sparkle's `generate_keys`. After any build, it is in the resolved
   package:
   ```sh
   build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys
   ```
   This stores the private key in your login keychain and prints the public key. Run it once per
   project, not per release. Losing the private key means installed copies can never verify an
   update again.
2. **Public key → app.** Replace `SPARKLE_PUBLIC_ED_KEY_PLACEHOLDER` in `project.yml`
   (`SUPublicEDKey`) with the printed public key, run `xcodegen generate` and commit both files. The
   key is public, so it is safe to commit. Run `generate_keys -p` to print it again.
3. **Private key → CI.** Export it and store it as a secret, then delete the export:
   ```sh
   build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle_private_key
   gh secret set SPARKLE_ED_PRIVATE_KEY --env release < sparkle_private_key
   rm sparkle_private_key
   ```
   Keep a backup of the key in your password manager too.
4. **Public hosting.** The app downloads the appcast and the zip without credentials, so the
   release assets must be public. They are, because the repository is public. If they ever move
   elsewhere, change `SUFeedURL` and `--download-url-prefix` in `scripts/appcast.sh`.

Builds released before step 2 contain the placeholder key, so they never check for updates.
Users of those builds have to update by hand once.

### Generating an appcast locally

After `scripts/release.sh --version X`:
```sh
bin=build/SourcePackages/artifacts/sparkle/Sparkle/bin
$bin/generate_keys -x sparkle_private_key
SPARKLE_ED_PRIVATE_KEY="$(cat sparkle_private_key)" scripts/appcast.sh --version X
rm sparkle_private_key
```
The result is written to `build-release/dist/appcast.xml`.

## Cutting a release

1. Make sure `master` is green in CI and `docs/FEATURES.md` is current.
2. Tag the commit and push the tag:
   ```sh
   git tag -a v0.2.0 -m "Pairpane 0.2.0"
   git push origin v0.2.0
   ```
3. Watch the *Release* workflow in the Actions tab. Notarization usually takes a few minutes.
4. Edit the generated release notes on the GitHub Release page if needed.

If a release fails after the tag is pushed, fix the problem, then delete the tag and push it
again, or bump the version:
```sh
git push --delete origin v0.2.0 && git tag -d v0.2.0
```

## Dry run (no secrets)

```sh
scripts/release.sh --dry-run                    # version 0.0.0, or the tag on HEAD
scripts/release.sh --dry-run --version 0.2.0
```
This runs the same archive, dmg and zip steps, but signs ad hoc and skips notarization and
stapling. The output goes to `build-release/dist/` (gitignored): `Pairpane-<version>.zip`,
`Pairpane-<version>.dmg` and `SHA256SUMS.txt`. The dry-run app keeps Hardened Runtime. Gatekeeper
will block it on other Macs, because ad-hoc signing is only good for local testing.

## Signed release from your own Mac

You can do this if the Developer ID certificate is in your login keychain. First store the
notarization credentials once:
```sh
xcrun notarytool store-credentials pairpane-notary \
  --key AuthKey_XXXXXXXXXX.p8 --key-id XXXXXXXXXX --issuer <issuer-id>
```
Then run:
```sh
APPLE_TEAM_ID=ABCDE12345 NOTARY_KEYCHAIN_PROFILE=pairpane-notary scripts/release.sh --version 0.2.0
```
Set `SIGNING_IDENTITY` if more than one "Developer ID Application" identity is installed.

## What the script does

1. `xcodegen generate`, then stamp the version into `build-release/stamped/Info.plist`.
2. `xcodebuild archive` in the Release configuration with `-derivedDataPath build-release`. The
   signing overrides go on the command line, so `project.yml` stays ad hoc for development:
   `CODE_SIGN_IDENTITY="Developer ID Application"`, `DEVELOPMENT_TEAM`,
   `OTHER_CODE_SIGN_FLAGS=--timestamp` and `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`.
   Hardened Runtime is already enabled in `project.yml`.
3. Copy the signed app out of the archive. The archive is signed with the final identity, so
   no `-exportArchive` step or ExportOptions plist is needed. Then run
   `codesign --verify --deep --strict`.
4. Build the dmg with `hdiutil` (UDZO, containing the app and an `/Applications` link) and
   sign it.
5. Run `notarytool submit --wait` on the dmg (if Apple rejects it, the script prints the notary log and stops). Notarizing the dmg also notarizes the app inside
   it, so one submission covers both. Then `stapler staple` the dmg and the app, and check both
   with `spctl --assess`.
6. Zip the stapled app with `ditto -c -k --keepParent` and write `SHA256SUMS.txt`.

## Runner and toolchain

Both workflows run on `xcode-27` (macOS 27, Apple silicon) and pin
`DEVELOPER_DIR=/Applications/Xcode_27.2.app`. The `macos-26` runners were often unavailable for
capacity reasons (jobs were cancelled before a runner picked them up). When the runner image ships
a newer Xcode, update the path in both workflow files. The installed versions are listed in the
[runner image README](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md).
XcodeGen comes from Homebrew, with auto-update turned off to save time. CI caches
`build/SourcePackages` (Sparkle's binary package). The key is the hash of `project.yml`, which pins
Sparkle's exact version; `Package.resolved` is generated and not tracked. The release workflow
resolves packages fresh. Neither workflow caches DerivedData, because a cold build of this app is
quicker than restoring it.
