#!/usr/bin/env python3
import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

ALLOWED_IMPORTS = {
    "GlossaCore": {"Foundation", "NaturalLanguage", "CoreGraphics"},
    "GlossaEngines": {"GlossaCore", "CSherpaOnnxABI", "Foundation", "Translation", "Security", "CryptoKit", "Darwin", "os"},
    "GlossaCapture": {
        "GlossaCore", "Foundation", "AppKit", "ApplicationServices", "Vision", "ScreenCaptureKit",
        "CoreGraphics", "ImageIO", "Synchronization", "UniformTypeIdentifiers", "Carbon", "AVFoundation", "QuickLookThumbnailing",
    },
    "GlossaCanvas": {"GlossaCore", "Foundation", "CoreGraphics", "CoreImage", "CoreText"},
    "GlossaClipboard": {
        "GlossaCore", "GRDB", "ZIPFoundation", "Foundation", "Security", "CryptoKit", "CommonCrypto", "Compression", "ImageIO",
        "Synchronization", "UniformTypeIdentifiers",
    },
    "GlossaBrowserHost": {"GlossaCore", "Foundation", "Darwin"},
    "Glossa": {
        "GlossaCore", "GlossaEngines", "GlossaCapture", "GlossaCanvas", "GlossaClipboard", "Foundation", "AppKit", "ApplicationServices",
        "AVFAudio", "CoreGraphics", "Darwin", "ImageIO", "LocalAuthentication", "Observation", "os", "ServiceManagement",
        "Sparkle", "SwiftUI", "Synchronization", "Translation", "UniformTypeIdentifiers", "VisionKit",
    },
}

NETWORK_HOSTS = {
    "engines": {
        "api.openai.com", "auth.openai.com", "generativelanguage.googleapis.com", "translation.googleapis.com",
        "texttospeech.googleapis.com", "api.anthropic.com", "api.x.ai", "api.deepseek.com", "localhost", "127.0.0.1",
    },
    "updates and offline models": {"github.com", "api.github.com", "raw.githubusercontent.com", "huggingface.co"},
    "pages the user opens in a browser": {
        "aistudio.google.com", "console.cloud.google.com", "docs.cloud.google.com", "developers.openai.com",
        "learn.microsoft.com",
    },
    "XML namespaces": {"schemas.microsoft.com", "schemas.openxmlformats.org", "www.w3.org"},
}
ALL_HOSTS = set().union(*NETWORK_HOSTS.values())

IMPORT = re.compile(r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*import\s+(?:(?:struct|class|enum|protocol|func|var|let|typealias)\s+)?(\w+)")
STATE = re.compile(r"@State\b")
OPEN_URL_ENV = re.compile(r"@Environment\(\s*\\\.openURL\s*\)|\bOpenURLAction\b")
UNSAFE_FILEHANDLE = re.compile(r"\.(?:availableData\b|readDataToEndOfFile\b)")
SECITEM = re.compile(r"\bSecItem\w+")
NETWORK_API = re.compile(r"\bURLSession\b|\bURLRequest\(|\bNWConnection\b")
RAW_COLOR = re.compile(
    r"(?<![\w.])Color\((?:red|hue|white|\.sRGB|\.displayP3)\b|\bNSColor\((?:red|calibratedRed|srgbRed|deviceRed|"
    r"white|calibratedWhite|displayP3Red)\b|#colorLiteral"
)
URL_HOST = re.compile(r"https?://([A-Za-z0-9.\-]+)")
HOME_PATH = re.compile(r"/Users/(?!Shared/)[a-z][\w.-]*[/]|[A-Z]:[\\/]{1,2}Users[\\/]{1,2}(?!Public)[A-Za-z][\w.-]*[\\/]")
QUARANTINE_STRIP = re.compile(r"xattr\s+(?:-\w+\s+)*-[a-zA-Z]*[dc][a-zA-Z]*\b.*com\.apple\.quarantine|xattr\s+-c\b")
HTTP_CLIENT_OWNERS = {"SafeHttpAndSse.cs", "LocalOcrReader.cs", "OfflineModelCoordinator.cs", "SpeechPackManager.cs"}
MD_LINK = re.compile(r"(?<!!)\[[^\]]*\]\(([^)\s]+)\)")
MAIN_ACTOR_TYPE_HEADER = re.compile(
    r"@MainActor\b(?:\(\))?(?:\s+|@\w+\b(?:\(\))?|"
    r"\b(?:public|package|internal|fileprivate|private|open|final|indirect|nonisolated)\b(?:\(\))?)*"
    r"\s*\b(?P<kind>struct|class|enum|extension|protocol)\b\s*(?P<name>`?\w+`?(?:\.`?\w+`?)*)"
)
EXTENSION_HEADER = re.compile(r"\bextension\b\s*(?P<name>`?\w+`?(?:\.`?\w+`?)*)")
TASK_LOCAL_ATTR = re.compile(r"@TaskLocal\b")


def collapse_parens(text):
    out = []
    depth = 0
    for ch in text:
        if ch == "(":
            if depth == 0:
                while out and out[-1] in " \t":
                    out.pop()
                out.append("(")
            depth += 1
        elif ch == ")" and depth > 0:
            depth -= 1
            if depth == 0:
                out.append(")")
        elif depth == 0:
            out.append(ch)
    return "".join(out)


def strip_swift_comments_and_strings(raw):
    out = []
    i = 0
    n = len(raw)
    stack = ["code"]
    while i < n:
        ch = raw[i]
        state = stack[-1]
        if state == "code" or (isinstance(state, list) and state[0] == "interp"):
            in_string = len(stack) > 1
            if raw.startswith("//", i):
                i += 2
                out.append("  ")
                while i < n and raw[i] != "\n":
                    out.append(" ")
                    i += 1
                continue
            if raw.startswith("/*", i):
                stack.append(["block", 1])
                out.append("  ")
                i += 2
                continue
            if ch in ('#', '"'):
                k = 0
                while i + k < n and raw[i + k] == "#":
                    k += 1
                if i + k < n and raw[i + k] == '"':
                    multi = raw.startswith('"' * 3, i + k)
                    width = k + (3 if multi else 1)
                    stack.append(("string", k, multi))
                    out.append(" " * width)
                    i += width
                    continue
            if isinstance(state, list) and state[0] == "interp":
                if ch == "(":
                    state[1] += 1
                elif ch == ")":
                    state[1] -= 1
                    if state[1] == 0:
                        stack.pop()
                out.append("\n" if ch == "\n" else " ")
                i += 1
                continue
            out.append(ch if not in_string else ("\n" if ch == "\n" else " "))
            i += 1
        elif isinstance(state, list) and state[0] == "block":
            if raw.startswith("/*", i):
                state[1] += 1
                out.append("  ")
                i += 2
            elif raw.startswith("*/", i):
                state[1] -= 1
                if state[1] == 0:
                    stack.pop()
                out.append("  ")
                i += 2
            else:
                out.append("\n" if ch == "\n" else " ")
                i += 1
        else:
            _, k, multi = state
            hashes = "#" * k
            interp_open = "\\" + hashes + "("
            esc_open = "\\" + hashes
            close = ('"' * 3 if multi else '"') + hashes
            if raw.startswith(interp_open, i):
                stack.append(["interp", 1])
                out.append(" " * len(interp_open))
                i += len(interp_open)
            elif raw.startswith(esc_open, i) and i + len(esc_open) < n and raw[i + len(esc_open)] != "\n":
                step = len(esc_open) + 1
                out.append(" " * step)
                i += step
            elif multi and raw.startswith(close, i) and (k > 0 or not raw.startswith('"' * 4, i)):
                stack.pop()
                out.append(" " * len(close))
                i += len(close)
            elif not multi and (raw.startswith(close, i) or ch == "\n"):
                stack.pop()
                if ch == "\n":
                    out.append("\n")
                    i += 1
                else:
                    out.append(" " * len(close))
                    i += len(close)
            else:
                out.append("\n" if ch == "\n" else " ")
                i += 1
    return "".join(out)


def main_actor_task_locals(text):
    if not any("@TaskLocal" in line for line in text):
        return []
    cleaned = strip_swift_comments_and_strings("\n".join(text))
    hits = []
    scopes = []
    main_actor_types = set()
    seg_start = 0
    for idx, ch in enumerate(cleaned):
        if ch not in "{};":
            continue
        segment = cleaned[seg_start:idx]
        if any(is_ma for is_ma, _ in scopes):
            for match in TASK_LOCAL_ATTR.finditer(segment):
                hits.append(1 + cleaned.count("\n", 0, seg_start + match.start()))
        if ch == "{":
            collapsed = collapse_parens(segment)
            ma_match = MAIN_ACTOR_TYPE_HEADER.search(collapsed)
            ext_match = EXTENSION_HEADER.search(collapsed)
            type_name = None
            is_ma = False
            if ma_match:
                raw_name = ma_match.group("name").replace("`", "")
                prefix = [n for _, n in scopes if n]
                type_name = ".".join([*prefix, raw_name]) if ma_match.group("kind") != "extension" else raw_name
                is_ma = True
                main_actor_types.add(type_name)
            elif ext_match:
                raw_name = ext_match.group("name").replace("`", "")
                prefix = [n for _, n in scopes if n]
                candidates = {raw_name, ".".join([*prefix, raw_name])}
                if candidates & main_actor_types:
                    type_name = raw_name
                    is_ma = True
            else:
                plain = re.search(r"(?<!import )\b(?:struct|class|enum|protocol)\b\s*(`?\w+`?)", collapsed)
                if plain:
                    type_name = plain.group(1).replace("`", "")
            scopes.append((is_ma, type_name))
        elif ch == "}" and scopes:
            scopes.pop()
        seg_start = idx + 1
    if any(is_ma for is_ma, _ in scopes):
        for match in TASK_LOCAL_ATTR.finditer(cleaned[seg_start:]):
            hits.append(1 + cleaned.count("\n", 0, seg_start + match.start()))
    return hits


def tracked():
    out = subprocess.run(["git", "ls-files", "-z"], cwd=ROOT, capture_output=True, check=True).stdout
    return [ROOT / p for p in out.decode().split("\0") if p and (ROOT / p).is_file()]


def lines(path):
    try:
        return path.read_text(encoding="utf-8").splitlines()
    except (UnicodeDecodeError, OSError):
        return []


def rel(path):
    return path.relative_to(ROOT).as_posix()


def check(files):
    problems = []

    def report(path, number, rule, message):
        problems.append(f"{rel(path)}:{number}: [{rule}] {message}")

    for path in files:
        name = rel(path)
        text = lines(path)
        if name.startswith("Sources/") and path.suffix == ".swift":
            target = name.split("/")[1]
            allowed = ALLOWED_IMPORTS.get(target)
            for n, line in enumerate(text, 1):
                match = IMPORT.match(line)
                if allowed is not None and match and match.group(1) not in allowed:
                    report(path, n, "module-boundary", f"{target} may not import {match.group(1)}. Move the code to a "
                           "target that owns that framework, or add it to ALLOWED_IMPORTS in scripts/check-agent-rules.py "
                           "if the target's job really changed.")
                if STATE.search(line):
                    report(path, n, "view-state", "@State needs a SwiftUI macro plugin the Command Line Tools lack. "
                           "Use @ViewState (SwiftUICore.State).")
                code = line.split("//", 1)[0]
                if OPEN_URL_ENV.search(code):
                    report(path, n, "swift6-crash", "SwiftUI's openURL(_:completion:) runs on LaunchServices' "
                           "background queue and traps Swift 6 @MainActor views. Use ExternalLinkOpener instead.")
                if UNSAFE_FILEHANDLE.search(code):
                    report(path, n, "objc-exception", "FileHandle.availableData and readDataToEndOfFile() raise "
                           "uncatchable Objective-C NSExceptions on I/O errors. Use POSIX read or throwing readToEnd().")
                if SECITEM.search(line) and not name.endswith("/KeychainStore.swift"):
                    report(path, n, "secrets", "Keychain calls belong only to KeychainStore, which exists to migrate old "
                           "builds. Store secrets through FileSecretStore.")
                if NETWORK_API.search(line) and target != "GlossaEngines":
                    report(path, n, "network", "Network requests belong in GlossaEngines, where every destination is "
                           "an engine the user picked. Add an engine or call one from the app.")
                if RAW_COLOR.search(line) and name != "Sources/Glossa/Theme.swift":
                    report(path, n, "theme", "Define colours in Sources/Glossa/Theme.swift and reference Theme here.")
        if path.suffix == ".swift":
            for n in main_actor_task_locals(text):
                report(path, n, "swift63-tasklocal", "Swift 6.3 on CI leaves @TaskLocal's synthesized $ projection "
                       "@MainActor-isolated inside @MainActor types, failing nonisolated reads and withValue calls. "
                       "Move @TaskLocal to a top-level non-@MainActor private enum.")
        if name.startswith("Tests/") and path.suffix == ".swift":
            for n, line in enumerate(text, 1):
                if IMPORT.match(line) and IMPORT.match(line).group(1) == "XCTest":
                    report(path, n, "swift-testing", "The Command Line Tools have no XCTest. Use `import Testing` "
                           "with @Test and #expect.")
        if (name.startswith("Sources/") and path.suffix == ".swift") or (
            name.startswith("windows/src/") and path.suffix in {".cs", ".xaml"}
        ):
            for n, line in enumerate(text, 1):
                for host in URL_HOST.findall(line):
                    if host.lower() not in ALL_HOSTS:
                        report(path, n, "network", f"{host} is not an allowed destination. Only the user's chosen "
                               "engine and the update feed may receive data. Add the host to NETWORK_HOSTS "
                               "in scripts/check-agent-rules.py under the purpose it serves.")
        if name != "scripts/check-agent-rules.py" and not name.startswith("docs/images/"):
            for n, line in enumerate(text, 1):
                if HOME_PATH.search(line):
                    report(path, n, "public-repo", "Personal absolute path in a public file. Use a repo-relative "
                           "path, $HOME or an environment variable.")
        if path.suffix == ".md":
            for n, line in enumerate(text, 1):
                for target in MD_LINK.findall(line):
                    if re.match(r"[a-z][a-z0-9+.-]*:", target, re.I) or target.startswith("#"):
                        continue
                    local = target.split("#", 1)[0]
                    if local and not (path.parent / local).exists():
                        report(path, n, "dead-link", f"{target} does not exist. Fix or remove the link.")
        if path.suffix in {".sh", ".py", ".md", ".yml", ".rb"}:
            for n, line in enumerate(text, 1):
                if QUARANTINE_STRIP.search(line):
                    report(path, n, "gatekeeper", "Never tell users or scripts to strip com.apple.quarantine. "
                           "Explain the Gatekeeper prompt instead.")
        if name.startswith("windows/src/") and path.suffix == ".csproj":
            project = path.stem
            body = "\n".join(text)
            refs = set(re.findall(r'ProjectReference Include="[^"]*?([\w.]+)\.csproj"', body))
            if project == "Glossa.Core" and re.search(r"ProjectReference|PackageReference|FrameworkReference|UseWPF|"
                                                      r"UseWindowsForms", body):
                report(path, 1, "module-boundary", "Glossa.Core must stay plain BCL: no package, framework or WPF "
                       "references.")
            if project in {"Glossa.Engines", "Glossa.Capture"} and refs - {"Glossa.Core"}:
                report(path, 1, "module-boundary", f"{project} may reference only Glossa.Core; Glossa.App wires "
                       "Engines and Capture together.")
        if name.startswith("windows/src/") and path.suffix == ".cs":
            for n, line in enumerate(text, 1):
                if re.search(r"AllowAutoRedirect\s*=\s*true|new\s+HttpClientHandler\b", line) or (
                    re.search(r"new\s+HttpClient\s*\(", line) and path.name not in HTTP_CLIENT_OWNERS
                ):
                    report(path, n, "network", "Create HTTP clients through SafeHttp.CreateClient so redirects stay "
                           "disabled and keys never follow a redirect.")
    pending = {p.name for p in (ROOT / "shared/conformance").glob("*.json")}
    loaded = set()
    for path in files:
        if rel(path).startswith("windows/tests/") and path.suffix == ".cs":
            loaded.update(re.findall(r'LoadSuite\("([^"]+)"', "\n".join(lines(path))))
    for missing in sorted(pending - loaded):
        problems.append(f"shared/conformance/{missing}:1: [conformance] No Windows test loads this vector file. Add a "
                        "LoadSuite call in windows/tests so the rules run on both platforms.")
    problems.extend(budget_increases())
    problems.extend(bundle_name_mismatch())
    return problems


# WHY: Finder shows the localized name only while the plain one equals the bundle's file name, which updates never change.
def bundle_name_mismatch():
    plain = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes()).get("CFBundleDisplayName")
    file_name = re.search(r'^APP_NAME="(.+)"$', (ROOT / "scripts/bundle.sh").read_text(encoding="utf-8"), re.M)
    strings = ROOT / "Resources/en.lproj/InfoPlist.strings"
    if file_name and plain == file_name.group(1) and strings.is_file() and "CFBundleDisplayName" in strings.read_text(encoding="utf-8"):
        return []
    return ["Resources/Info.plist:1: [bundle-name] Finder would show the file name instead of the product name. Keep "
            "CFBundleDisplayName equal to APP_NAME in scripts/bundle.sh and put the product name in Resources/en.lproj/InfoPlist.strings."]


def budget_increases():
    committed = subprocess.run(["git", "show", "HEAD:.test-budget.json"], cwd=ROOT, capture_output=True, text=True)
    try:
        before = json.loads(committed.stdout) if committed.returncode == 0 else {}
        after = json.loads((ROOT / ".test-budget.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    return [f".test-budget.json:1: [test-budget] The {metric} limit rose from {before[metric]} to {after[metric]}. "
            "Replace a redundant example with the new case instead. Raising a limit needs maintainer approval."
            for metric in ("functions", "cases")
            if isinstance(before.get(metric), int) and isinstance(after.get(metric), int) and after[metric] > before[metric]]


def main():
    problems = check(tracked())
    for problem in problems:
        print(problem)
    if problems:
        print(f"{len(problems)} agent rule violation(s).", file=sys.stderr)
        return 1
    print("Agent rules hold.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
