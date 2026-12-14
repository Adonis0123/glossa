# Building and releasing Glossa

Glossa supports two release paths on GitHub. Start with the free community build from a maintainer's Mac, or configure the separate, optional automated Developer ID [release workflow](../.github/workflows/release.yml) for version tags only. Standard local builds do not include an update feed. Test any release channel in an isolated user account or a disposable test app with its own identity and signing keys.

## Local development

Install the Command Line Tools for macOS 26 with Swift 6.2 or later. Run `swift build` and `swift test` from the project root before installation.

1. If you already have a code-signing certificate and private key, set `GLOSSA_SIGN_IDENTITY` to its full name and reuse that identity consistently. The local default is `Glossa Self-Signed Code Signing`.
2. To create a local identity, run `scripts/create-signing-cert.sh` **once** and store its output directory outside the repository. Double-click the generated `glossa-signing.p12` to import it into the login keychain using the password in `p12-password.txt`, then back up the output offline. Local development does not require uploading these files or modifying system trust.
3. Run `scripts/preview.sh pickSelected` to launch a separate preview, or run `scripts/install-dev.sh` to install the full app. Use `scripts/bundle.sh` to build a signed universal app without installing it.

Before replacing Glossa, the installer validates the staged bundle, checks for a running process, and compares signing identities. It saves the previous app under `build/rollback.noindex`. Because a different signer can invalidate existing permissions, the installer exits without replacing the app when the signer changes. Rerun with `scripts/install-dev.sh --new-cert` only if you intend to switch certificates and accept re-granting permissions. Exit status 2 indicates that a permission still needs attention in **Setup Guide**. Never run Glossa's raw SwiftPM executable or distribute a local preview.

## User installation

The DMG contains Glossa and an Applications shortcut. Drag the app into Applications, eject the disk image, and open the installed copy. Launching from a read-only or translocated location redirects back to this step. From the menu bar, open **Setup Guide**, try the sample without granting permissions, and verify each permission independently.

Use a Developer ID Application signature with [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) whenever available. Community builds are signed locally and are not notarized. State the signing method clearly in the release notes. macOS may block the first launch of a community build, and only someone who has verified the source and trusts that exact build should follow [Apple’s guidance](https://support.apple.com/en-us/102445). Users should never ignore malware or damage alerts. Keep Gatekeeper and the quarantine attribute intact.

## Prepare the release channel

Host releases in a **public** GitHub repository with `gh` access, because the release URL is derived from the repository. Forks must supply their own app identifier, signing identities, and update channel. Point the manual download link in `UpdateSettings.swift` at the fork too. Use the repository’s canonical capitalization in every build. Keep credentials out of the source tree, protect the tag namespace, and review the exact tagged workflow before exposing any secret to it.

- **App identity.** For local community builds, reuse the local signing identity in the login keychain without exporting private keys to CI. For the optional automated Developer ID workflow, export a reusable code-signing certificate and private key as an encrypted PKCS#12 file and prepare an App Store Connect team API key for notarization.
- **Updates.** Follow [Sparkle’s signing guide](https://sparkle-project.org/documentation/) with the version pinned in `Package.resolved`. SwiftPM places `generate_keys`, `generate_appcast`, and `sign_update` in `.build/artifacts/sparkle/Sparkle/bin`. After running `swift test`, run `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account glossa-updates` once for a new channel and keep a secure offline backup of the private key and certificate. Never regenerate the key for an existing channel, because losing it can require manual reinstalls.
- **Hosting.** GitHub Releases hosts the installer and the update feed. The app fetches `https://github.com/<owner>/<repository>/releases/latest/download/appcast.xml`, and GitHub redirects [the latest asset link](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases) to the active release. After the first release is published, the stable DMG link is `https://github.com/Adonis0123/glossa/releases/latest/download/Glossa.dmg` (or the equivalent URL for a fork). Every release promoted to latest must include a complete signed feed and a full ZIP archive.

Leave the `SPARKLE_PUBLIC_ED_KEY` repository variable unset when publishing community builds locally so the GitHub Actions tag job is skipped. Only configure the repository's Actions settings below when enabling the optional automated Developer ID workflow. Never print secret values, pass them as build arguments, or commit them to source.

| Setting | Storage | Purpose |
|---|---|---|
| `MACOS_CERTIFICATE_P12_BASE64` | Secret | Base64-encoded encrypted signing identity |
| `MACOS_CERTIFICATE_PASSWORD` | Secret | Password for the exported identity |
| `MACOS_SIGN_IDENTITY` | Secret | Full certificate name, prefixed with `Developer ID Application:` for notarized releases |
| `SPARKLE_ED_PRIVATE_KEY` | Secret | Single-line private key exported from Sparkle |
| `SPARKLE_PUBLIC_ED_KEY` | Variable | Matching public key embedded in `SUPublicEDKey` |
| `NOTARY_KEY_BASE64` | Secret | Developer ID only. Base64-encoded team API key file |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER` | Secrets | Developer ID only. API key and issuer identifiers |

## Build and verify

A release environment requires the macOS 26 SDK, Python 3.11+, Ruby, and GitHub CLI (`gh`). For Developer ID releases, confirm that `notarytool` and `stapler` are available. The DMG layout uses [dmgbuild](https://dmgbuild.readthedocs.io/en/latest/) with pinned wheel hashes in a temporary environment, without scripting Finder.

Before either release path, audit the release tree for credentials, private paths, personal commit metadata, and unlicensed assets. Run `swift test`, compare light and dark screenshots, and verify both a clean install and an upgrade on a separate Mac or user account. Review the [maintainer checklist](../CONTRIBUTING.md).

Both paths invoke `scripts/prepare-release.py` to check repository visibility and existing releases, verify that both the tag version and build number increase, and compare the new build against the previous release’s `Info.plist` in the versioned ZIP, including build number, bundle identifier, feed URL, and Sparkle public key. The script compares the app’s signing requirement with the previous release. If it changes, stop and plan a migration. Moving from a community certificate to Developer ID can require users to install manually and grant access again. The first public commit builds as 67, and subsequent builds use 66 plus the full commit count to preserve the sequence for existing installations. Keep the release branch history intact.

### Community builds on a maintainer’s Mac

1. Leave `SPARKLE_PUBLIC_ED_KEY` unset in GitHub Actions so no automatic tag workflow runs.
2. Run `GLOSSA_RELEASE_REPOSITORY=Adonis0123/glossa scripts/prepare-community.sh v0.1.0` (substitute your fork's actual `<owner>/<repository>`). The script signs locally and prepares `build/Glossa.dmg`, `build/Glossa-0.1.0.zip`, `build/appcast.xml`, `build/SHA256SUMS.txt`, and `build/glossa.rb`. It does not upload assets or create a git tag.
3. To stage an approved release, confirm the exact tested commit is on GitHub. Adapt the version throughout the command for each release.

```bash
gh release create v0.1.0 \
  --target "$(git rev-parse HEAD)" \
  --draft \
  --title "Glossa 0.1.0 (Community Build, Not Notarized)" \
  --notes-file build/release-notes.md \
  build/Glossa.dmg \
  build/Glossa-0.1.0.zip \
  build/appcast.xml \
  build/SHA256SUMS.txt \
  build/glossa.rb
```

4. Review the draft, verify that the tag and source commit match, and publish it as latest only when approved.

### Developer ID releases on GitHub

This optional workflow runs on version tags only and does not run on ordinary pull requests.

1. Configure all certificate, Apple notary, and Sparkle secrets listed above, plus the `SPARKLE_PUBLIC_ED_KEY` repository variable.
2. Push an approved `vX.Y.Z` tag only when ready to publish. The workflow imports the signing identity into a temporary keychain, builds and checks both arm64 and x86_64, and calls `scripts/bundle.sh` with `GLOSSA_RELEASE_REPOSITORY` and `GLOSSA_SPARKLE_PUBLIC_KEY`.
3. The workflow runs `scripts/notarize.sh` to notarize and staple the app and the signed DMG, then checks both with Gatekeeper. Any notarization or Gatekeeper failure stops the release.
4. `scripts/make-dmg.sh` inspects the mounted read-only DMG and builds the full ZIP archive. `scripts/make-appcast.sh` reads the private signing key from standard input, compares the archived app against the build, verifies the signed feed, and validates the ZIP with the public key embedded in the app. The archive URL, size, version, build, and minimum system version must all match.
5. The workflow uploads the DMG, ZIP, `appcast.xml`, `SHA256SUMS.txt`, and rendered `glossa.rb` to a single release. The cask accompanies a signed release with the same DMG checksum, while publishing a Homebrew tap remains a separate step.

### Post-release checks

After publishing a release, confirm anonymous access to the latest feed and its versioned ZIP. From an older installed release, run **Settings → Software Update → Check for Updates** and manually verify the updated app, relaunch, preserved settings, and permissions. Test offline behavior and confirm that a key mismatch, tampered feed, or damaged ZIP is rejected using disposable fixtures.

## How updates work

Trusted releases use [Sparkle](https://sparkle-project.org/documentation/customization/) with `SURequireSignedFeed` and `SUVerifyUpdateBeforeExtraction`. Users can check for updates manually or enable automatic checks and background downloads, and a menu-bar indicator holds a [scheduled update](https://sparkle-project.org/documentation/gentle-reminders/) until ready. Local builds leave the feed and key unset and direct users to manual installation.

To recover from a bad release, stop promoting the faulty build and publish the previous good source with higher version and build numbers signed by the same trusted keys. Keep the archive URLs of existing releases unchanged, and verify recovery on a separate installation before announcing it.
