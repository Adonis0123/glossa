# Releasing Keyling for Windows

The [Windows workflow](../../.github/workflows/release-windows.yml) builds on `win-vX.Y.Z` tags. Keep the repository's Latest release on macOS, which uses it for Sparkle. The [Windows client](../../windows/src/Glossa.App/Services/Updates) looks up stable Windows tags independently.

## Signing configuration

Keep the Ed25519 public key in [velopack.json](../../windows/packaging/velopack.json) as 32 raw bytes encoded with Base64. The [packaging script](../../windows/scripts/pack.ps1) embeds it in the app. The running app ignores signing keys from the environment. Use a separate test key and `-UpdatePublicKey` for isolated upgrade tests.

Restrict deployments to the `windows-release` GitHub environment to Windows release tags (`win-v*.*.*`). Restrict who can push those tags. Store the matching private key as the environment secret `WINDOWS_UPDATE_PRIVATE_KEY` (PKCS#8 DER encoded with Base64). Keep a separate encrypted backup. Only the signing step receives this secret. Builds, tests and local packaging do not need it.

The [signer](../../windows/scripts/sign-update.mjs) checks the public key, tag version, package identity, byte count and SHA-256 hash. It signs the original bytes of `releases.win.json` and verifies the result before publishing. The installer has no Authenticode publisher signature. Windows 0.1.3 and earlier require a one-time manual upgrade from the [Windows download](../../README.md#windows-install).

## Publish

1. Update the project version and both README download links. Run the [Windows build and tests](../../windows/AGENTS.md). Check an upgrade from an older installed version in an isolated Windows account. Verify restart, quit, portable mode, interrupted downloads and rejection of a modified package.
2. Confirm that the tested commit is on the default branch and that `windows/conformance-pending.json` is empty. Set the repository variable `WINDOWS_RELEASE_ENABLED` to `1` for publication. With the variable unset the workflow stops after packaging.
3. Push the matching `win-vX.Y.Z` tag for that commit. Wait for **Release Windows** to finish. Restore the previous variable state even if the workflow fails. Never move a published tag.
4. Check the [public release assets](https://github.com/Adonis0123/keyling/releases). The installer, portable ZIP, full `.nupkg`, `RELEASES`, `assets.win.json`, `releases.win.json` and `releases.win.json.sig` must match the seven entries in `SHA256SUMS-windows.txt`. Verify the detached signature with the embedded public key. Confirm that the macOS Latest link is unchanged.
5. Use **Settings → Updates** in an earlier supported installation. Verify the download, restart, version, shortcuts and retained settings and models. Check that **Check now** reports the current version after the upgrade.

## Recovery

For a rejected release, investigate the signed bytes and the actual package. Publish a corrected build with a higher version using the trusted key. Clients reject a downgrade. A routine key change requires an update signed with the old key that embeds the next public key. Plan a manual installer path for older clients that missed this transition. If the key is lost or compromised, disable publication, revoke access to the secret and distribute a verified replacement installer separately.
