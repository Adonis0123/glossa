import hashlib
import json
import os
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path
from xml.parsers.expat import ExpatError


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
            raise SystemExit("Release blocked. A signing certificate is required for both the DMG and app.")
        if community and "TeamIdentifier=not set" not in signing:
            raise SystemExit("Release blocked. Expected a certificate-signed community build.")
        if not community and not any(line.startswith("Authority=Developer ID Application:") for line in signing):
            raise SystemExit("Release blocked. Expected a Developer ID Application signature.")
        return leaf.read_bytes()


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


def check_app(app, *, community, installer_certificate, expected=None, evidence=None):
    if app.is_symlink() or not app.is_dir():
        raise SystemExit("Release blocked. Expected a regular Glossa.app in the disk image.")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True, timeout=120)
    leaf = signing_certificate(app, community=community)
    if installer_certificate != leaf:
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


def check_installer(dmg, *, community, expected=None, evidence=None):
    try:
        _check_installer(dmg, community=community, expected=expected, evidence=evidence)
    except subprocess.TimeoutExpired as error:
        raise SystemExit(f"Release blocked. {error.cmd[0]} timed out. Retry the check.") from None
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"Release blocked. {error.cmd[0]} failed (exit {error.returncode}).") from None
    except OSError as error:
        raise SystemExit(f"Release blocked. Cannot complete the installer check: {error}") from None


def _check_installer(dmg, *, community, expected, evidence):
    if dmg.is_symlink() or not dmg.is_file() or dmg.suffix != ".dmg":
        raise SystemExit("Expected a signed Glossa disk image.")
    dmg = dmg.resolve()
    if evidence is not None:
        with dmg.open("rb") as file:
            evidence = load_evidence(evidence, hashlib.file_digest(file, "sha256").hexdigest())
    subprocess.run(["codesign", "--verify", "--strict", dmg], check=True, timeout=120)
    certificate = signing_certificate(dmg, community=community)
    mount = Path(tempfile.mkdtemp(prefix="glossa-check-"))
    attached = False
    try:
        subprocess.run(["diskutil", "image", "attach", "--readOnly", "--mountOptions", "nobrowse",
                        "--mountPoint", mount, dmg], check=True, timeout=120, stdout=subprocess.DEVNULL)
        attached = True
        check_app(mount / "Glossa.app", community=community, installer_certificate=certificate, expected=expected,
                  evidence=evidence)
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
    check_installer(Path(sys.argv[1]), community=os.environ.get("GLOSSA_NOTARIZE") != "1",
                    evidence=sys.argv[2] if len(sys.argv) == 3 else None)
