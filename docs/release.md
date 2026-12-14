# Building and releasing Glossa

The [release workflow](../.github/workflows/release.yml) runs on version tags. Ordinary local builds have no update feed. Test a release channel in an isolated user account or a disposable test app, with its own identity and signing keys.

## Local development

Install the Command Line Tools for macOS 26 with Swift 6.2 or newer. Run `swift build` and `swift test` from the project root before installing.

1. If you already have a code-signing certificate with a private key, set `GLOSSA_SIGN_IDENTITY` to its full name. Keep using the same identity. The local default is `Glossa Self-Signed Code Signing`.
2. If you need your own local identity, run `scripts/create-signing-cert.sh` **once**. Keep its output directory outside the repository. Double-click the generated `glossa-signing.p12` and import it into the login keychain with the password in `p12-password.txt`. Secure the output offline. Local development does not require uploading these files or changing system trust.
3. Run `scripts/preview.sh pickSelected` for a separate preview, or `scripts/install-dev.sh` to install the real app. Use `scripts/bundle.sh` to build a signed universal app without installing it.

The installer validates the staged bundle, checks the running process and compares signing identities before replacing Glossa. It keeps the previous app under `build/rollback.noindex`. A different signer can invalidate existing permissions. The installer stops for that decision. Exit status 2 means a permission still needs attention in **Setup Guide**. Never run Glossa’s raw SwiftPM executable or distribute a local preview.

## User installation

The DMG presents Glossa and an Applications shortcut. Drag the app to Applications, eject the disk image and launch the installed copy. A read-only or translocated launch points back to this step. In the menu bar, choose **Setup Guide** and try the sample without permissions. Verify each grant independently.

Prefer a Developer ID Application signature and [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). For a self-signed build, clearly disclose the signing method in release notes. macOS can block its first launch. Only a person who has verified the source and trusts that exact build should consider [Apple’s guidance](https://support.apple.com/en-us/102445). Leave Gatekeeper and the quarantine attribute intact.

## Prepare the release channel

Use a **public** GitHub repository. The release URL comes from the repository running the workflow. Forks need their own signing identities, app identifiers and channel. Keep credentials outside the source tree. Protect the tag namespace and review the exact tagged workflow before making any secret available to it.

- **App identity.** Export a reusable code-signing certificate and private key as an encrypted PKCS#12 file. Developer ID builds also need an App Store Connect team API key for notary submissions. For local development use the separate identity described above.
- **Updates.** Follow [Sparkle’s signing guide](https://sparkle-project.org/documentation/) using the version pinned in `Package.resolved`. SwiftPM puts `generate_keys`, `generate_appcast` and `sign_update` in `.build/artifacts/sparkle/Sparkle/bin`. Create one EdDSA key pair for the channel. Store the private export and certificate backup offline. Losing them can force manual reinstalls.
- **Hosting.** No Pages deployment or separate feed server is required. The app reads `https://github.com/<owner>/<repository>/releases/latest/download/appcast.xml`. GitHub redirects [the latest asset link](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases) to the release. Every release promoted to latest must include a complete signed feed and full ZIP.

Configure the repository’s Actions settings. Never print secret values, place them in a build argument or check them into source.

| Setting | Storage | Purpose |
|---|---|---|
| `MACOS_CERTIFICATE_P12_BASE64` | Secret | Base64 of the encrypted signing identity |
| `MACOS_CERTIFICATE_PASSWORD` | Secret | Password for that export |
| `MACOS_SIGN_IDENTITY` | Secret | Full certificate name, starting with `Developer ID Application:` for a notarized release |
| `SPARKLE_ED_PRIVATE_KEY` | Secret | One-line private export from Sparkle |
| `SPARKLE_PUBLIC_ED_KEY` | Variable | Matching public key embedded as `SUPublicEDKey` |
| `NOTARY_KEY_BASE64` | Secret | Developer ID only. Base64 of the team API key file |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER` | Secrets | Developer ID only. Key and issuer identifiers |

## Build and verify

A release runner needs the macOS 26 SDK, Python 3.11+, Ruby and GitHub CLI. For Developer ID, verify availability of `notarytool` and `stapler`. The DMG layout uses [dmgbuild](https://dmgbuild.readthedocs.io/en/latest/) with pinned wheel hashes. Its dependencies live in a temporary environment. The process does not script Finder.

1. Check the release tree for credentials, private paths, personal commit metadata and unlicensed assets. Run the full tests, compare light and dark screenshots, then verify installation and an upgrade on a separate Mac or account. Review the [maintainer checklist](../CONTRIBUTING.md).
2. Only when ready to publish, push an approved `vX.Y.Z` tag. The tag version and build number must both increase. The first public commit builds as 67. Subsequent builds use 66 plus the full commit count, preserving the sequence for existing installations. Preserve the history of the release branch. The workflow checks visibility and existing releases, imports the identity into a temporary keychain, and verifies both arm64 and x86_64.
3. `scripts/bundle.sh` reads `GLOSSA_RELEASE_REPOSITORY` and `GLOSSA_SPARKLE_PUBLIC_KEY`. For a Developer ID release, `scripts/notarize.sh` submits the app and staples the accepted ticket before packaging. The workflow repeats that step for the signed DMG. A notarization failure stops the release.
4. `scripts/make-dmg.sh` checks the mounted, read-only DMG and creates the full ZIP. `scripts/make-appcast.sh` reads the private signing key from standard input. It checks the archived app against the build, verifies the signed feed and validates the ZIP with the public key embedded in the app. The archive URL, size, version, build and minimum system version must match.
5. The workflow stages the DMG, ZIP, `appcast.xml`, `SHA256SUMS.txt` and rendered `glossa.rb` on a single release. The cask is a signed-release companion with a DMG checksum. Publishing a Homebrew tap is a separate step.
6. After publication, verify anonymous access to the latest feed and its versioned ZIP. Use an older installed release to check **Settings → Updates → Check for Updates**. Check installation, relaunch, preserved settings and permissions. Also test offline use and refusal of an altered feed and archive with disposable fixtures.

## How updates work

A trusted release uses [Sparkle](https://sparkle-project.org/documentation/customization/) with `SURequireSignedFeed` and `SUVerifyUpdateBeforeExtraction`. Users can check manually or enable automatic checks and background downloads. A menu-bar indicator lets a [scheduled update](https://sparkle-project.org/documentation/gentle-reminders/) wait for attention. Local builds leave the feed and key unset and explain how to install a release manually.

For recovery, stop promoting the bad build. Publish the previous good source with new, higher version and build numbers using the same trusted keys. Keep the archive URLs of existing releases stable. Verify recovery on a separate installation before announcing it.
