import Foundation
import Testing

private func releaseScript(_ name: String) -> String {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("scripts/\(name)").path
}

private func runProbe(_ code: String, script: String) throws -> [String: String] {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-I", "-B", "-c", code, releaseScript(script)]
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
    return try JSONDecoder().decode([String: String].self, from: data)
}

@Test func distributionPolicySeparatesMissingNotarizationFromSystemFailures() throws {
    let probe = #"""
    import contextlib, hashlib, io, json, plistlib, runpy, subprocess, sys, tempfile
    from pathlib import Path
    from subprocess import CompletedProcess
    m = runpy.run_path(sys.argv[1])
    assess, ticket = m["assess"], "Notary Ticket Missing"
    report = lambda *msgs: json.dumps({"output": [{"SyspolicyCheckErrorLevel": "Fatal", "SyspolicyCheckShortError": s} for s in msgs]}).encode()
    verdict = lambda ok, **d: plistlib.dumps({"assessment:verdict": ok, "assessment:remote": True, "assessment:authority": {"assessment:authority:flags": 0, **d}})
    def run_block(fn, *args, **kw):
        try: fn(*args, **kw); return "allowed"
        except SystemExit as error: return str(error)
    check = lambda code=70, issues=report(ticket), gate=3, raw=verdict(False), community=True: run_block(assess, CompletedProcess([], code, issues), CompletedProcess([], gate, raw), community=community)
    def evidence(digest="abc", **changes):
        rec = {"sha256": "abc", "sip": "System Integrity Protection status: enabled.", "gatekeeper": "assessments enabled", "system": "27.3", "policy": report(ticket), "policyStatus": 70, "gate": verdict(False), "gateStatus": 3, **changes}
        with tempfile.NamedTemporaryFile() as f, contextlib.redirect_stdout(io.StringIO()):
            f.write(plistlib.dumps({k: v for k, v in rec.items() if v is not None})); f.flush()
            return run_block(lambda: assess(*m["load_evidence"](f.name, digest), community=True))
    leaf, sha_b = b"cert-bytes", "1" * 40
    sha_a = hashlib.sha1(leaf).hexdigest().upper()
    cn = "Glossa Self-Signed Code Signing"
    listing = f'  1) {sha_a} "{cn}"\n  2) {sha_b} "{cn} Extra"\n'
    dup = f'  1) {sha_a} "{cn}"\n  2) {sha_b} "{cn}"\n'
    app_p, dmg_p = Path("Glossa.app"), Path("Glossa.dmg")
    def fake_dmg(rc, stderr):
        orig = subprocess.run; subprocess.run = lambda *a, **k: CompletedProcess(a[0], rc, "", stderr)
        try: return run_block(m["require_unsigned_dmg"], dmg_p)
        finally: subprocess.run = orig
    crash = ["CodeDirectory v=20500 flags=0x10000(runtime)", "TeamIdentifier=not set"], "Glossa:\n\t@rpath/Sparkle"
    print(json.dumps({
        "launchCrash": str(m["rejects_bundled_libraries"](*crash, {})),
        "entitled": str(m["rejects_bundled_libraries"](*crash, {"com.apple.security.cs.disable-library-validation": True})),
        "cleanMac": evidence(), "otherInstaller": evidence(digest="def"),
        "sipDisabled": evidence(sip="System Integrity Protection status: disabled."),
        "gatekeeperDisabled": evidence(gatekeeper="assessments disabled"),
        "cleanMacXprotect": evidence(policy=report(ticket, "Internal Xprotect Error")),
        "missingResult": evidence(gate=None), "community": check(), "notarized": check(0, report(), 0, verdict(True), False),
        "developerMissingTicket": check(gate=0, raw=verdict(True), community=False),
        "xprotect": check(issues=report(ticket, "Internal Xprotect Error")),
        "unknown": check(issues=report(ticket, "Unknown issue")), "badJSON": check(issues=b"{}"),
        "badPlist": check(raw=b"<plist>"),
        "denied": check(raw=verdict(False, **{"assessment:authority:source": "explicit rejection"})),
        "flagged": check(raw=verdict(False, **{"assessment:authority:flags": 2})), "noReason": check(issues=report()),
        "override": check(gate=0, raw=verdict(True, **{"assessment:authority:override": True})),
        "aborted": check(code=1), "gateFailure": check(gate=1), "inconsistent": check(gate=0),
        "idExact": str(list(m["matching_identities"](cn.lower(), listing))),
        "idSha": str(list(m["matching_identities"](sha_b, listing))), "idAdhoc": str(m["matching_identities"]("-", listing)),
        "certOk": run_block(m["require_configured_certificate"], app_p, leaf, cn, listing),
        "certWrong": run_block(m["require_configured_certificate"], app_p, b"other", cn, listing),
        "certMissing": run_block(m["require_configured_certificate"], app_p, leaf, "Missing", listing),
        "certAmbiguous": run_block(m["require_configured_certificate"], app_p, leaf, cn, dup),
        "dmgUnsigned": fake_dmg(1, f"{dmg_p}: code object is not signed at all\n"),
        "dmgSignedCommunity": fake_dmg(0, f"Authority={cn}\n"),
        "dmgSignedDevId": fake_dmg(0, "Authority=Developer ID Application: Example\n"),
        "dmgMissingErr": fake_dmg(1, f"{dmg_p}: No such file or directory\n"),
    }))
    """#
    let results = try runProbe(probe, script: "check_distribution.py")
    #expect(results["community"] == "allowed" && results["cleanMac"] == "allowed" && results["notarized"] == "allowed")
    #expect(results["certOk"] == "allowed" && results["dmgUnsigned"] == "allowed" && results["idAdhoc"] == "{}")
    #expect(results["idSha"] == "['" + String(repeating: "1", count: 40) + "']" && results["idExact"]?.contains("'") == true)
    #expect(results["launchCrash"] == "True" && results["entitled"] == "False")
    #expect(results["otherInstaller"]?.contains("different DMG") == true && results["xprotect"]?.contains("Internal Xprotect Error") == true)
    for name in ["developerMissingTicket", "xprotect", "unknown", "badJSON", "badPlist", "denied", "flagged",
                 "noReason", "override", "aborted", "gateFailure", "inconsistent", "otherInstaller", "sipDisabled",
                 "gatekeeperDisabled", "cleanMacXprotect", "missingResult", "certWrong", "certMissing",
                 "certAmbiguous", "dmgSignedCommunity", "dmgSignedDevId", "dmgMissingErr"] {
        #expect(results[name]?.hasPrefix("Release blocked.") == true, "Failed to block \(name)")
    }
}

@Test func communityReleaseRequiresAFreshFeedAndRollsBackItsAssetsTogether() throws {
    let probe = #"""
    import json, os, runpy, subprocess, sys, tempfile
    from pathlib import Path
    sys.path.insert(0, str(Path(sys.argv[1]).parent))
    promote = runpy.run_path(sys.argv[1])["promote"]
    with tempfile.TemporaryDirectory() as folder:
        os.chdir(folder)
        build, stage = Path("build"), Path("build/stage")
        stage.mkdir(parents=True)
        (build / "appcast.xml").write_text("old feed")
        check = subprocess.run([sys.executable, "-B", sys.argv[1], "v1.0.0"],
                               env={"PATH": "/usr/bin:/bin"}, capture_output=True)
        assert check.returncode == 1 and b"scripts/prepare-community.sh" in check.stderr
        (build / "Glossa.dmg").write_text("previous")
        assets = [stage / "Glossa.dmg", stage / "glossa.rb", stage / "Glossa94-91.delta"]
        for asset in assets:
            asset.write_text("candidate")
        try: promote([*assets, stage / "appcast.xml"])
        except FileNotFoundError:
            print(json.dumps({p.name: p.read_text() for p in build.iterdir() if p.is_file()}))
    """#
    let files = try runProbe(probe, script: "prepare-release.py")
    #expect(files == ["Glossa.dmg": "previous", "appcast.xml": "old feed"])
}
