import Foundation
import Testing

private func releaseScript(_ name: String) -> String {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts").appendingPathComponent(name).path
}

private func runProbe(_ code: String, script: String) throws -> Data {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-I", "-B", "-c", code, releaseScript(script)]
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
    return data
}

@Test func distributionPolicySeparatesMissingNotarizationFromSystemFailures() throws {
    let probe = #"""
    import contextlib, io, json, plistlib, runpy, sys, tempfile
    from subprocess import CompletedProcess
    module = runpy.run_path(sys.argv[1])
    assess = module["assess"]
    ticket = "Notary Ticket Missing"
    def report(*messages):
        return json.dumps({"output": [{"SyspolicyCheckErrorLevel": "Fatal",
            "SyspolicyCheckShortError": message} for message in messages]}).encode()
    def verdict(allowed, **details):
        return plistlib.dumps({"assessment:verdict": allowed, "assessment:remote": True,
            "assessment:authority": {"assessment:authority:flags": 0, **details}})
    def check(code=70, issues=report(ticket), gate=3, raw=verdict(False), community=True):
        try:
            assess(CompletedProcess([], code, issues), CompletedProcess([], gate, raw), community=community)
            return "allowed"
        except SystemExit as error:
            return str(error)
    def evidence(digest="abc", **changes):
        record = {"sha256": "abc", "sip": "System Integrity Protection status: enabled.",
            "gatekeeper": "assessments enabled", "system": "27.3", "policy": report(ticket),
            "policyStatus": 70, "gate": verdict(False), "gateStatus": 3, **changes}
        with tempfile.NamedTemporaryFile() as file, contextlib.redirect_stdout(io.StringIO()):
            file.write(plistlib.dumps({key: value for key, value in record.items() if value is not None}))
            file.flush()
            try:
                assess(*module["load_evidence"](file.name, digest), community=True)
                return "allowed"
            except SystemExit as error:
                return str(error)
    crash = ["CodeDirectory v=20500 flags=0x10000(runtime)", "TeamIdentifier=not set"], "Glossa:\n\t@rpath/Sparkle"
    print(json.dumps({
        "launchCrash": str(module["rejects_bundled_libraries"](*crash, {})), "entitled": str(module[
            "rejects_bundled_libraries"](*crash, {"com.apple.security.cs.disable-library-validation": True})),
        "cleanMac": evidence(), "otherInstaller": evidence(digest="def"),
        "sipDisabled": evidence(sip="System Integrity Protection status: disabled."),
        "gatekeeperDisabled": evidence(gatekeeper="assessments disabled"),
        "cleanMacXprotect": evidence(policy=report(ticket, "Internal Xprotect Error")),
        "missingResult": evidence(gate=None),
        "community": check(),
        "notarized": check(0, report(), 0, verdict(True), False),
        "developerMissingTicket": check(gate=0, raw=verdict(True), community=False),
        "xprotect": check(issues=report(ticket, "Internal Xprotect Error")),
        "unknown": check(issues=report(ticket, "Unknown issue")), "badJSON": check(issues=b"{}"),
        "badPlist": check(raw=b"<plist>"),
        "denied": check(raw=verdict(False, **{"assessment:authority:source": "explicit rejection"})),
        "flagged": check(raw=verdict(False, **{"assessment:authority:flags": 2})), "noReason": check(issues=report()),
        "override": check(gate=0, raw=verdict(True, **{"assessment:authority:override": True})),
        "aborted": check(code=1), "gateFailure": check(gate=1),
        "inconsistent": check(gate=0),
    }))
    """#
    let data = try runProbe(probe, script: "check_distribution.py")
    let results = try JSONDecoder().decode([String: String].self, from: data)
    #expect(results["community"] == "allowed")
    #expect(results["cleanMac"] == "allowed")
    #expect(results["launchCrash"] == "True" && results["entitled"] == "False")
    #expect(results["otherInstaller"]?.contains("different DMG") == true)
    #expect(results["notarized"] == "allowed")
    #expect(results["xprotect"]?.contains("Internal Xprotect Error") == true)
    for name in ["developerMissingTicket", "xprotect", "unknown", "badJSON", "badPlist",
                 "denied", "flagged", "noReason", "override", "aborted", "gateFailure", "inconsistent",
                 "otherInstaller", "sipDisabled", "gatekeeperDisabled", "cleanMacXprotect", "missingResult"] {
        #expect(results[name]?.hasPrefix("Release blocked.") == true, "Failed to block \(name)")
    }
}

@Test func distributionPolicyRollsBackIfTheLastFileCannotBeReplaced() throws {
    let probe = #"""
    import json, os, runpy, sys, tempfile
    from pathlib import Path
    sys.path.insert(0, str(Path(sys.argv[1]).parent))
    promote = runpy.run_path(sys.argv[1])["promote"]
    with tempfile.TemporaryDirectory() as folder:
        os.chdir(folder)
        build = Path("build")
        stage = build / "stage"
        stage.mkdir(parents=True)
        (build / "Glossa.dmg").write_text("previous")
        (stage / "Glossa.dmg").write_text("candidate")
        (stage / "glossa.rb").write_text("new cask")
        try:
            promote([stage / "Glossa.dmg", stage / "glossa.rb", stage / "absent.xml"])
        except FileNotFoundError:
            print(json.dumps({p.name: p.read_text() for p in build.iterdir() if p.is_file()}))
    """#
    let data = try runProbe(probe, script: "prepare-release.py")
    let files = try JSONDecoder().decode([String: String].self, from: data)
    #expect(files == ["Glossa.dmg": "previous"])
}

@Test func distributionPolicyDoesNotReuseAnExistingFeedForCommunityBuilds() throws {
    let process = Process()
    let errors = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-B", releaseScript("prepare-release.py"), "v1.0.0"]
    process.environment = ["PATH": "/usr/bin:/bin"]
    process.currentDirectoryURL = URL(fileURLWithPath: "/")
    process.standardError = errors
    try process.run()
    let reason = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    #expect(process.terminationStatus == 1)
    #expect(reason.contains("scripts/prepare-community.sh"))
}
