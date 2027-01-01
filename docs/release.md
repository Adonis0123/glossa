# Building and releasing Keyling on macOS

Windows has a separate [build and test guide](../windows/AGENTS.md), [packaging instructions](windows/spec.md#installation-and-first-translation) and [signed update release guide](windows/release.md). Windows tags use `win-vX.Y.Z` and leave the macOS Latest release in place.

You can release Keyling on GitHub in two ways. Start with a free community build from a maintainer's Mac, or set up the optional automated Developer ID [release workflow](../.github/workflows/release.yml) for version tags only. Standard local builds do not include an update feed. Always test a release channel in a separate user account or a disposable test app with its own identity and signing keys.

## Local development

Install the Command Line Tools for macOS 26 with Swift 6.2 or later. Run `swift build` and `swift test` from the project root before installation.

1. If you already have a code-signing certificate and private key, set `GLOSSA_SIGN_IDENTITY` to its full name and stick with that identity. The local default is `Glossa Self-Signed Code Signing`.
2. To create a local identity, run `scripts/create-signing-cert.sh` **once** and keep its output folder outside the repository. Double-click `glossa-signing.p12` to import it into your login keychain using the password in `p12-password.txt`, then back up that folder offline. You do not need to upload these files or change system trust for local development.
3. Run `scripts/preview.sh pickSelected` to launch a separate preview, or run `scripts/install-dev.sh` to install the full app. Use `scripts/bundle.sh` to build a signed universal app without installing it.

Before replacing Keyling, the installer validates the staged bundle, checks whether the app is running, and compares signing identities. It backs up the previous app to `build/rollback.noindex`. If the signer changed, the installer stops without replacing the app because a new signer can invalidate existing permissions. Run `scripts/install-dev.sh --new-cert` only when you plan to switch certificates and re-grant permissions. Exit status 2 means a permission still needs attention in **Setup Guide**. Never run the raw SwiftPM executable or share a local preview build.

## User installation

The app is called Keyling, but its bundle stays `Glossa.app`. Sparkle installs an update under the name already on disk, and a new download must replace the copy in Applications instead of landing beside it. `CFBundleDisplayName` therefore stays `Glossa`, and `Resources/en.lproj/InfoPlist.strings` gives Finder the name Keyling.

The [latest DMG](https://github.com/Adonis0123/keyling/releases/latest/download/Glossa.dmg) is for Apple silicon. Intel Macs are not supported or tested, but the app still contains an Intel build so that an automatic update cannot leave an older Intel install without one. Drag Keyling to Applications and open it there. The ZIP is for Sparkle. From the menu bar, open **Settings → Setup Guide → Try It** and copy `MAPLE42` before granting any permissions.

Starting with the next source build after v0.1.0, the packaging script bundles **Help 安装帮助.pdf** so first-launch instructions work offline. Select the guide in Finder and press Space to preview it, then close the preview or PDF reader before ejecting the disk image. If you open Keyling directly from the disk image, **Show in Finder** highlights the app to drag. A translocated copy never reveals its temporary folder. In both cases, Keyling waits to ask for permissions or check for updates until you launch the installed copy.

Use a Developer ID Application signature with [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) whenever you can. Community builds are self-signed locally and are not notarized, so state the signing method clearly in the release notes. macOS may block a community build on first launch. Only someone who has verified the source and trusts that exact build should follow [Apple’s guidance](https://support.apple.com/en-us/102445). Never ignore malware or damage alerts, and keep Gatekeeper and the quarantine attribute intact.

Community builds carry the [Disable Library Validation entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.disable-library-validation) on the main executable only. The hardened runtime loads an embedded framework only when it shares an Apple Team ID with the app, and a self-signed certificate has none. Without the entitlement, Keyling crashes at launch on every Mac with System Integrity Protection on, as v0.1.0 and v0.2.0 did. The rest of the hardened runtime stays enabled, and `scripts/bundle.sh` leaves the entitlement out of Developer ID builds. Do not add a library constraint that pins Sparkle’s code hash. It also blocks the translated code Rosetta creates, so the Intel build cannot start there. Before any release, launch the installed app on a Mac with System Integrity Protection on, because signature checks alone cannot catch this.

## Prepare the release channel

Host releases in a **public** GitHub repository that `gh` can access, since the release URL comes from the repository name. If you maintain a fork, use your own app identifier, signing identities, and update channel, and point the manual download link in `UpdateSettings.swift` to your fork as well. Keep the repository’s exact capitalization across every build. Never put credentials in the source tree, protect the tag namespace, and review the exact tagged workflow before giving it access to any secret.

- **App identity.** For local community builds, reuse the local signing identity in the login keychain without exporting private keys to CI. For the optional automated Developer ID workflow, export a reusable code-signing certificate and private key as an encrypted PKCS#12 file and prepare an App Store Connect team API key for notarization.
- **Updates.** Follow [Sparkle’s signing guide](https://sparkle-project.org/documentation/) with the version pinned in `Package.resolved`. SwiftPM places `generate_keys`, `generate_appcast`, and `sign_update` in `.build/artifacts/sparkle/Sparkle/bin`. After running `swift test`, run `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account glossa-updates` once for a new channel and keep a secure offline backup of the private key and certificate. Never regenerate the key for an existing channel, because losing it can require manual reinstalls.
- **Hosting.** GitHub Releases hosts the installer and the update feed. The app fetches `https://github.com/<owner>/<repository>/releases/latest/download/appcast.xml`, and GitHub redirects [the latest asset link](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases) to the active release. After the first release is published, the stable DMG link is `https://github.com/Adonis0123/keyling/releases/latest/download/Glossa.dmg` (or the equivalent URL for a fork). Every release promoted to latest must include a complete signed feed and a full ZIP archive.

When publishing community builds locally, leave the `SPARKLE_PUBLIC_ED_KEY` repository variable unset so the GitHub Actions tag job skips automatically. Only set up the Actions secrets and variables below if you are enabling the optional automated Developer ID workflow. Never print secrets, pass them as build arguments, or commit them to source.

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

To build a release, you need the macOS 26 SDK, Python 3.11+, Ruby, and GitHub CLI (`gh`). For Developer ID releases, make sure `notarytool` and `stapler` are available too. The DMG layout uses [dmgbuild](https://dmgbuild.readthedocs.io/en/latest/) with pinned wheel hashes in a temporary environment, so it does not script Finder.

Before either release path, audit the release tree for credentials, private paths, personal commit metadata, and unlicensed assets. Run `swift test`, compare light and dark screenshots, and verify both a clean install and an upgrade on a separate Mac or user account. Review the [maintainer checklist](../CONTRIBUTING.md).

For a first-launch test, follow [Apple’s clean Mac or VM procedure](https://developer.apple.com/forums/thread/130560). Download the candidate DMG in Safari with standard security settings, verify the versioned checksum, check the Finder layout, and preview the guide. Walk through dragging the app, ejecting the disk image, and launching Keyling, then note the exact alert and macOS version. A previously approved install can mask a first-launch failure.

### Check the final installer

Community disk images are left unsigned while the enclosed `Glossa.app` stays signed with the stable community certificate, so macOS users only approve the app at first launch instead of approving both the disk image and the app. Developer ID disk images are signed and notarized alongside the app.

Release preparation mounts a copy of the DMG read-only. For community builds, it fails closed if the DMG itself carries any signature and pins `Glossa.app`’s leaf certificate SHA-1 against the configured `GLOSSA_SIGN_IDENTITY` (rejecting missing or ambiguous keychain matches). For Developer ID builds, it verifies that the DMG and `Glossa.app` share the same Developer ID certificate. It then compares the enclosed app with the build used for updates and runs `syspolicy_check` and Gatekeeper. It also stops when a hardened executable without a Team ID links bundled libraries but lacks the library validation entitlement, because that build crashes at launch. The check reads signatures only, so it does not replace launching the installed app.

Use `scripts/prepare-community.sh` for community releases. It checks the installer and upgrade path **before signing a fresh update feed**. A failed check leaves the existing feed, stable DMG, checksums, release notes, and cask untouched. The versioned DMG and ZIP are still candidates. The Developer ID workflow signs its feed earlier, in a separate step.

To repeat the check on a Mac that has the configured signing certificate in its keychain, use the same DMG and compare its SHA-256 with the original candidate. From the project root, replace the example version and run the following commands. The check never launches Keyling and publishes nothing.

```sh
shasum -a 256 build/Glossa-0.1.0.dmg
python3 scripts/check_distribution.py build/Glossa-0.1.0.dmg
```

- **Community build.** Only a missing notarization ticket can be an expected policy finding. Gatekeeper may still reject the self-signed app without giving a specific reason. The script reports that rejection even when it allows release preparation to continue. A successful check does not guarantee first launch.
- **Developer ID build.** Set `GLOSSA_NOTARIZE=1` for the standalone check. A missing ticket or a Gatekeeper rejection stops the release. The release workflow also validates both stapled tickets.
- **Stop the release** if XProtect reports an internal error, the tools fail, or either assessment reports another problem. An internal error leaves the result unknown. Repeat the check on a clean Mac with normal security settings. If it persists, follow Apple’s diagnostic guidance. Never dismiss a malware or damage warning.

### When the release Mac cannot judge the build

A Mac with changed security settings can report `Internal Xprotect Error` for every unnotarized program, including `/bin/ls`. If System Integrity Protection is off on the release Mac, expect this. The result says nothing about Keyling, so collect it on a Mac or virtual machine with default settings instead. A fresh macOS install from Apple’s restore image works.

1. Run `GLOSSA_RELEASE_REPOSITORY=<owner>/<repository> scripts/prepare-community.sh vX.Y.Z` on the release Mac. It builds the candidate, records its commit, and stops at the check.
2. Copy `build/Glossa-X.Y.Z.dmg` and `scripts/collect-distribution-evidence.sh` to the clean Mac. The script needs only the tools that ship with macOS. It never launches Keyling.

```sh
bash collect-distribution-evidence.sh Glossa-X.Y.Z.dmg evidence.plist
```

3. Copy `evidence.plist` back and rerun with its absolute path. The script keeps the candidate from step 1, because a rebuild would change the DMG. It stops if the commit has changed since then.

```sh
GLOSSA_RELEASE_REPOSITORY=<owner>/<repository> GLOSSA_DISTRIBUTION_EVIDENCE=/path/to/evidence.plist \
  scripts/prepare-community.sh vX.Y.Z
```

The file holds the DMG’s SHA-256, the clean Mac’s security settings, and the raw output of both assessments. Release preparation rejects it unless the SHA-256 matches the candidate and both System Integrity Protection and Gatekeeper were on. The same rules then judge the recorded output, so an XProtect error on the clean Mac still stops the release. For a standalone check, pass the file as a second argument to `scripts/check_distribution.py`.

The file is the maintainer’s own record. Nothing signs it, so collect it yourself and never accept one from someone else.

Both paths run `scripts/prepare-release.py` to check repository visibility and existing releases, confirm that the tag version and build number both increase, and compare the new build against the previous release’s `Info.plist` inside the versioned ZIP (build number, bundle identifier, feed URL, and Sparkle public key). It also compares the app’s signing requirement with the previous release. If that changes, stop and plan a migration, since switching from a community certificate to Developer ID can require a manual reinstall and re-granting permissions. The first public commit builds as 67, and later builds use 66 plus the full commit count to keep build numbers monotonic for existing installs. Keep the release branch history intact.

### Community builds on a maintainer’s Mac

1. Leave `SPARKLE_PUBLIC_ED_KEY` unset in GitHub Actions so no automatic tag workflow runs.
2. Commit and push the exact tested source, then run one command (substitute your fork's actual `<owner>/<repository>` and the new version).

```bash
GLOSSA_RELEASE_REPOSITORY=Adonis0123/keyling scripts/release-community.sh v0.1.0
```

The script stops if the working tree has local changes, if the commit is not the head of the default branch on GitHub, or if a release for the tag already exists. It runs `swift test`, then `scripts/prepare-community.sh`, which signs locally and prepares `build/Glossa.dmg`, `build/Glossa-0.1.0.zip`, `build/appcast.xml`, `build/SHA256SUMS.txt`, and `build/glossa.rb`. It then uploads them to a **draft** release that targets the commit. Paths after the tag are uploaded as extra assets. By default it never publishes and creates no git tag.

To publish in the same run, write what changed in a Markdown file outside the repository (keeping an untracked file in the working tree trips the clean-tree check) and pass it with `--publish`. The script adds it to the notes, compares the SHA-256 of every uploaded file with the local build, publishes the release as latest, and checks that the download links moved to it.

```bash
GLOSSA_RELEASE_REPOSITORY=Adonis0123/keyling scripts/release-community.sh \
  --publish /tmp/whats-new.md --title "What changed in a few words" v0.1.0
```

The script already runs the full test suite on the released commit, so a release does not wait for GitHub Actions. A macOS runner can take a long time to become available. If that CI run later finds a real failure, publish a fix with a higher version.

For subsequent community releases, preparation also verifies the previous release’s ZIP and appcast. Sparkle can generate a [delta update](https://sparkle-project.org/documentation/delta-updates/) for that build. Preparation applies the signed patch locally and checks the reconstructed app before including it in the draft. The full ZIP stays in the feed even when Sparkle omits an inefficient patch. A failed verification blocks staging.

When preparing with the shared release tool, keep `updates.deltaUpdates` enabled in [Keyling’s configuration](../.agents/macos-app.json). For a manual draft, include `SHA256SUMS.txt` and every file named in it, including any `Glossa<new-build>-<previous-build>.delta`. Ignore unrelated files left by other builds.

3. Add `--dry-run` before the tag to build and check everything without uploading. It skips the two GitHub checks and prints the draft command instead. Run `scripts/prepare-community.sh` on its own when you only need the assets.
4. Edit the draft’s notes, verify that the tag and source commit match, and publish it as latest only when approved.

The first DMG build on a Mac installs the pinned layout tools and compiles the artwork into `build/cache.noindex`. Later builds reuse them until the pins, the artwork sources, or the toolchain change.

### Developer ID releases on GitHub

This optional workflow runs only on version tags, not on regular pull requests.

1. Configure all certificate, Apple notary, and Sparkle secrets listed above, plus the `SPARKLE_PUBLIC_ED_KEY` repository variable.
2. Push an approved `vX.Y.Z` tag only when ready to publish. The workflow imports the signing identity into a temporary keychain, builds and checks both arm64 and x86_64, and calls `scripts/bundle.sh` with `GLOSSA_RELEASE_REPOSITORY` and `GLOSSA_SPARKLE_PUBLIC_KEY`.
3. The workflow runs `scripts/notarize.sh` to notarize and staple the app and the signed DMG, then checks both with Gatekeeper. Any notarization or Gatekeeper failure stops the release.
4. `scripts/make-dmg.sh` inspects the mounted read-only DMG and builds the full ZIP archive. `scripts/make-appcast.sh` reads the private signing key from standard input, compares the archived app against the build, verifies the signed feed, and validates the ZIP with the public key embedded in the app. The archive URL, size, version, build, and minimum system version must all match.
5. The workflow uploads the DMG, ZIP, `appcast.xml`, `SHA256SUMS.txt`, and rendered `glossa.rb` to one release. This Developer ID workflow uses full ZIP updates. The cask ships alongside the signed release using the same DMG checksum, and publishing a Homebrew tap is a separate step.

### Post-release checks

After publishing, open the download links in both READMEs while signed out and check the DMG against the checksum for the **same tag**. Make sure you can fetch the latest feed and its versioned ZIP anonymously. From an older release, open **Settings → Updates → Check for Updates** and confirm the app updates, relaunches, and keeps your settings and permissions intact. Also test offline behavior, and use disposable fixtures to confirm Keyling rejects a key mismatch, tampered feed, or damaged ZIP.

## How updates work

Sparkle selects a patch only for a compatible installed build. It can retry with the full ZIP if the patch fails. Verify anonymous access to every patch referenced by the latest feed. Test the previous build and an older build using disposable installations. For each, check that closing Settings preserves the transfer, the menu can reopen it, and the selected restart or install-on-quit action takes effect.

Trusted releases use [Sparkle](https://sparkle-project.org/documentation/customization/) with `SURequireSignedFeed` and `SUVerifyUpdateBeforeExtraction`. You can check for updates manually or turn on automatic checks and background downloads, and a menu bar indicator holds a [scheduled update](https://sparkle-project.org/documentation/gentle-reminders/) until you're ready. Local builds leave the feed and key unset and point to manual installation.

To recover from a bad release, stop promoting the faulty build and publish the previous good source with higher version and build numbers signed by the same trusted keys. Keep the archive URLs of existing releases unchanged, and verify recovery on a separate installation before announcing it.
