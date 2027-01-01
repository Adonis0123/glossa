import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from xml.parsers.expat import ExpatError

SHA1_HEX_RE = re.compile(r"^[0-9A-Fa-f]{40}$")
DEFAULT_COMMUNITY_IDENTITY = "Glossa Self-Signed Code Signing"


def assess(policy, gate, *, community):
    """Allow only the documented lack of notarization on a verified community build."""
    try:
        report = json.loads(policy.stdout)
        issues = report["output"]
        if set(report) != {"output"} or not isinstance(issues, list):
            raise ValueError
        errors = [(issue["SyspolicyCheckErrorLevel"], issue["SyspolicyCheckShortError"]) for issue in issues]
        if any(not isinstance(field, str) or not field for error in errors for field in error):
            raise ValueError
    except (KeyError, TypeError, ValueError):
        raise SystemExit(f"Release blocked. Unreadable syspolicy_check result (exit {policy.returncode}).") from None

    missing_ticket = community and policy.returncode == 70 and errors == [("Fatal", "Notary Ticket Missing")]
    if not missing_ticket and (policy.returncode != 0 or errors):
        detail = ", ".join(message for _, message in errors) or "no findings returned"
        advice = ""
        if any("xprotect" in message.lower() for _, message in errors):
            advice = (" XProtect did not clear this build. Hold the release and check this same DMG"
                      " on another Mac with scripts/collect-distribution-evidence.sh.")
        raise SystemExit(f"Release blocked. syspolicy_check exited {policy.returncode}: {detail}.{advice}")

    try:
        result = plistlib.loads(gate.stdout)
        verdict = result["assessment:verdict"]
        authority = result["assessment:authority"]
        if (not isinstance(authority, dict) or not isinstance(verdict, bool)
                or type(authority.get("assessment:authority:flags")) is not int
                or not isinstance(result.get("assessment:remote", False), bool)):
            raise ValueError
    except (KeyError, TypeError, ValueError, ExpatError, plistlib.InvalidFileException):
        raise SystemExit(f"Release blocked. Unreadable Gatekeeper assessment (exit {gate.returncode}).") from None

    if "assessment:authority:override" in authority or "assessment:override" in result:
        raise SystemExit("Release blocked. Gatekeeper reported a local override.")
    if gate.returncode == 0 and verdict:
        return
    # WHY: A self-signed build may report only flags=0. An explicit denial must still block the release.
    generic_denial = (authority == {"assessment:authority:flags": 0}
                      and result.keys() <= {"assessment:verdict", "assessment:authority", "assessment:remote"})
    if missing_ticket and gate.returncode == 3 and not verdict and generic_denial:
        return
    raise SystemExit(f"Release blocked. Gatekeeper did not approve the app (spctl exit {gate.returncode}).")


def load_evidence(path, digest):
    try:
        record = plistlib.loads(Path(path).read_bytes())
        fields = [record[key] for key in ("sha256", "sip", "gatekeeper", "system")]
        results = [(record[f"{name}Status"], record[name]) for name in ("policy", "gate")]
        if (not all(isinstance(field, str) for field in fields)
                or not all(type(code) is int and isinstance(raw, bytes) for code, raw in results)):
            raise ValueError
    except (OSError, KeyError, TypeError, ValueError, ExpatError, plistlib.InvalidFileException):
        raise SystemExit("Release blocked. Unreadable distribution evidence.") from None
    if fields[0] != digest:
        raise SystemExit("Release blocked. The evidence describes a different DMG. Collect it again for this build.")
    if fields[1] != "System Integrity Protection status: enabled." or fields[2] != "assessments enabled":
        raise SystemExit("Release blocked. Collect the evidence on a Mac with default security settings.")
    print(f"Using the policy result collected on macOS {fields[3]}.")
    return [subprocess.CompletedProcess([], code, raw) for code, raw in results]


def signing_certificate(path, *, community):
    with tempfile.TemporaryDirectory(prefix="glossa-signer-") as folder:
        prefix = Path(folder) / "signer"
        signing = subprocess.run(["codesign", "-dvv", f"--extract-certificates={prefix}", path],
                                 capture_output=True, text=True, timeout=30, check=True).stderr.splitlines()
        leaf = Path(folder) / "signer0"
        if not leaf.is_file() or not leaf.stat().st_size:
            raise SystemExit(f"Release blocked. A signing certificate is required for {path.name}.")
        if community and "TeamIdentifier=not set" not in signing:
            raise SystemExit("Release blocked. Expected a certificate-signed community build.")
        if not community and not any(line.startswith("Authority=Developer ID Application:") for line in signing):
            raise SystemExit("Release blocked. Expected a Developer ID Application signature.")
        return leaf.read_bytes()


def matching_identities(identity, listing):
    if not identity or identity == "-":
        return {}
    needle = identity.lower()
    rows = {sha1.lower(): cn for sha1, cn in re.findall(r'([0-9A-Fa-f]{40})\s+"(.*)"', listing)}
    if SHA1_HEX_RE.fullmatch(identity):
        return {sha1: cn for sha1, cn in rows.items() if sha1 == needle}
    exact = {sha1: cn for sha1, cn in rows.items() if cn.lower() == needle}
    return exact or {sha1: cn for sha1, cn in rows.items() if needle in cn.lower()}


def reports_unsigned(path, returncode, stderr):
    return returncode == 1 and stderr.removesuffix("\n") == f"{path}: code object is not signed at all"


def require_unsigned_dmg(dmg):
    # WHY: A self-signed Community DMG adds an extra Gatekeeper block on open before the app's first launch.
    probe = subprocess.run(["codesign", "-dvv", dmg], capture_output=True, text=True, timeout=30, check=False)
    if probe.returncode == 0:
        if "Authority=Developer ID Application:" in probe.stderr:
            raise SystemExit(
                f"Release blocked. {dmg.name} is signed with Developer ID but was checked under Community Track rules."
                " Set GLOSSA_NOTARIZE=1."
            )
        raise SystemExit(
            f"Release blocked. {dmg.name} carries a non-Developer ID signature, so macOS blocks the disk image on open"
            " before the app's own first-launch approval. A community DMG must be unsigned. Rebuild it with"
            " scripts/make-dmg.sh and repeat scripts/prepare-community.sh."
        )
    if not reports_unsigned(dmg, probe.returncode, probe.stderr):
        raise SystemExit(
            f"Release blocked. Could not confirm the DMG is unsigned (codesign exit {probe.returncode}):"
            f" {probe.stderr.strip()}"
        )


def require_configured_certificate(app, leaf, identity, listing=None):
    # WHY: The unsigned community DMG carries no certificate, so pin the inner app to the configured keychain identity.
    if listing is None:
        probe = subprocess.run(["security", "find-identity", "-p", "codesigning"],
                               capture_output=True, text=True, timeout=30, check=False)
        listing = probe.stdout if probe.returncode == 0 else ""
    expected = matching_identities(identity, listing) if identity else {}
    if not expected:
        raise SystemExit(
            f"Release blocked. Signing identity {identity!r} is unavailable in the keychain, so the app certificate"
            " cannot be checked."
        )
    if len(expected) > 1:
        raise SystemExit(
            f"Release blocked. Signing identity {identity!r} matches {len(expected)} different certificates"
            f" ({', '.join(sorted(expected))}). Set GLOSSA_SIGN_IDENTITY to the SHA-1 of the right one."
        )
    if hashlib.sha1(leaf, usedforsecurity=False).hexdigest() not in expected:
        raise SystemExit(
            f"Release blocked. {app.name} is not signed by the configured identity {identity!r}."
            " Rebuild with scripts/bundle.sh and scripts/make-dmg.sh."
        )


def rejects_bundled_libraries(signing, libraries, entitlements):
    # WHY: The hardened runtime loads a bundled library only when it shares a Team ID with the process.
    bundled = any(line.strip().startswith("@") for line in libraries.splitlines()[1:])
    hardened = any(line.startswith("CodeDirectory ") and "runtime" in line for line in signing)
    return (bundled and hardened and "TeamIdentifier=not set" in signing
            and entitlements.get("com.apple.security.cs.disable-library-validation") is not True)


def check_library_validation(app):
    for path in sorted(app.rglob("*")):
        if path.is_symlink() or not path.is_file():
            continue
        header = subprocess.run(["otool", "-hv", path], capture_output=True, text=True, timeout=30).stdout
        if "EXECUTE" not in header:
            continue
        libraries = subprocess.run(["otool", "-L", path], capture_output=True, text=True, timeout=30, check=True).stdout
        signing = subprocess.run(["codesign", "-dvv", path], capture_output=True, text=True, timeout=30,
                                 check=True).stderr.splitlines()
        raw = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", path], capture_output=True,
                             timeout=30, check=True).stdout
        if rejects_bundled_libraries(signing, libraries, plistlib.loads(raw) if raw.strip() else {}):
            raise SystemExit(f"Release blocked. {path.relative_to(app)} cannot load its bundled libraries and"
                             " would crash at launch. Sign it with packaging/community.entitlements.")


def check_app(app, *, community, installer_certificate=None, sign_identity=None, expected=None, evidence=None):
    if app.is_symlink() or not app.is_dir():
        raise SystemExit("Release blocked. Expected a regular Glossa.app in the disk image.")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True, timeout=120)
    leaf = signing_certificate(app, community=community)
    if community:
        require_configured_certificate(app, leaf, sign_identity)
    elif installer_certificate != leaf:
        raise SystemExit("Release blocked. Different certificates signed the DMG and the app.")
    check_library_validation(app)
    if expected is not None:
        for path in ("Contents/Info.plist", "Contents/MacOS/Glossa", "Contents/_CodeSignature/CodeResources"):
            if subprocess.run(["cmp", "-s", app / path, expected / path], timeout=30).returncode != 0:
                raise SystemExit(f"Release blocked. The DMG contains a different build ({path}).")
    if evidence is None:
        status = subprocess.run(["spctl", "--status"], capture_output=True, timeout=15)
        if status.returncode or status.stdout.strip() != b"assessments enabled":
            raise SystemExit("Release blocked. Check the installer on a Mac with Gatekeeper enabled.")
        policy = subprocess.run(["syspolicy_check", "distribution", "-j", app], capture_output=True, timeout=120)
        gate = subprocess.run(["spctl", "--assess", "--type", "execute", "--raw", app],
                              capture_output=True, timeout=120)
    else:
        policy, gate = evidence
    assess(policy, gate, community=community)
    if community:
        print("Community build only. Not notarized by Apple. macOS may block the first launch.")
        if gate.returncode == 3:
            print("Gatekeeper rejected the self-signed app. This is not a first-launch pass.")


def check_installer(dmg, *, community, sign_identity=None, expected=None, evidence=None):
    if community and sign_identity is None:
        sign_identity = os.environ.get("GLOSSA_SIGN_IDENTITY") or DEFAULT_COMMUNITY_IDENTITY
    try:
        _check_installer(dmg, community=community, sign_identity=sign_identity, expected=expected, evidence=evidence)
    except subprocess.TimeoutExpired as error:
        raise SystemExit(f"Release blocked. {error.cmd[0]} timed out. Retry the check.") from None
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"Release blocked. {error.cmd[0]} failed (exit {error.returncode}).") from None
    except OSError as error:
        raise SystemExit(f"Release blocked. Cannot complete the installer check: {error}") from None


def _check_installer(dmg, *, community, sign_identity, expected, evidence):
    if dmg.is_symlink() or not dmg.is_file() or dmg.suffix != ".dmg":
        raise SystemExit("Expected a Keyling disk image.")
    dmg = dmg.resolve()
    if evidence is not None:
        with dmg.open("rb") as file:
            evidence = load_evidence(evidence, hashlib.file_digest(file, "sha256").hexdigest())
    certificate = None
    if community:
        require_unsigned_dmg(dmg)
    else:
        subprocess.run(["codesign", "--verify", "--strict", dmg], check=True, timeout=120)
        certificate = signing_certificate(dmg, community=community)
    mount = Path(tempfile.mkdtemp(prefix="glossa-check-"))
    attached = False
    try:
        subprocess.run(["diskutil", "image", "attach", "--readOnly", "--mountOptions", "nobrowse",
                        "--mountPoint", mount, dmg], check=True, timeout=120, stdout=subprocess.DEVNULL)
        attached = True
        check_app(mount / "Glossa.app", community=community, installer_certificate=certificate,
                  sign_identity=sign_identity, expected=expected, evidence=evidence)
    finally:
        # WHY: A busy mount point can still expose the entire mounted volume.
        failed = sys.exc_info()[0] is not None
        try:
            if attached or os.path.ismount(mount):
                subprocess.run(["diskutil", "eject", mount], check=True, timeout=60, stdout=subprocess.DEVNULL)
            if mount.exists() and not os.path.ismount(mount):
                mount.rmdir()
        except (OSError, subprocess.SubprocessError):
            print(f"Could not clean up the installer mount at {mount}. Check it before retrying.", file=sys.stderr)
            if not failed:
                raise


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3):
        raise SystemExit("Usage: python3 scripts/check_distribution.py Glossa.dmg [evidence.plist]")
    community = os.environ.get("GLOSSA_NOTARIZE") != "1"
    check_installer(Path(sys.argv[1]), community=community,
                    sign_identity=(os.environ.get("GLOSSA_SIGN_IDENTITY") or DEFAULT_COMMUNITY_IDENTITY)
                    if community else None,
                    evidence=sys.argv[2] if len(sys.argv) == 3 else None)
