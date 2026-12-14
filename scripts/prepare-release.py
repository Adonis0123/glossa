"""Check a signed release against the installed update channel and stage the downloads."""
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

BUILD = Path("build")
APP = BUILD / "app.noindex/Glossa.app"
INFO = "Glossa.app/Contents/Info.plist"


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def version(tag):
    require(re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag), "Expected a vX.Y.Z release tag")
    return tuple(int(part) for part in tag[1:].split("."))


def signing_requirement(binary):
    # Read only the designated requirement. No downloaded executable is launched.
    spec = run("codesign", "-d", "-r-", binary)
    require(spec.startswith("designated => ") and "certificate" in spec,
            "Expected a stable certificate-based signing identity")
    return spec


def check_previous(repo, tag, current):
    # The previous binary, not the current git history, tells us what existing users trust.
    count = run("gh", "release", "list", "--repo", repo, "--exclude-drafts", "--exclude-pre-releases",
                "--limit", "1", "--json", "tagName", "--jq", "length")
    if count == "0":
        return
    previous = run("gh", "release", "view", "--repo", repo, "--json", "tagName", "--jq", ".tagName")
    require(version(previous) < version(tag), "Tag must be newer than the latest release")
    with tempfile.TemporaryDirectory() as folder:
        name = f"Glossa-{previous[1:]}.zip"
        subprocess.run(["gh", "release", "download", previous, "--repo", repo, "--pattern", name,
                        "--dir", folder], check=True)
        with zipfile.ZipFile(Path(folder) / name) as archive:
            require(archive.getinfo(INFO).file_size < 1024 * 1024, "Unexpected size of prior Info.plist")
            old = plistlib.loads(archive.read(INFO))
            executable = "Glossa.app/Contents/MacOS/Glossa"
            require(archive.getinfo(executable).file_size <= 128 * 1024 * 1024, "Unexpected prior executable size")
            previous_binary = Path(folder) / "previous"
            previous_binary.write_bytes(archive.read(executable))
            require(signing_requirement(previous_binary) == signing_requirement(APP / "Contents/MacOS/Glossa"),
                    "The app signing identity changed. Plan a migration before releasing.")
    require(old["CFBundleShortVersionString"] == previous[1:], "Previous archive version mismatch")
    require(int(old["CFBundleVersion"]) < int(current["CFBundleVersion"]), "Build numbers must increase")
    for key in ("CFBundleIdentifier", "SUPublicEDKey", "SUFeedURL"):
        require(old[key] == current[key], f"{key} differs from the latest release. Check update compatibility.")


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def main(tag):
    version(tag)
    repo = os.environ["GLOSSA_RELEASE_REPOSITORY"]
    require(re.fullmatch(r"[A-Za-z0-9-]+/[A-Za-z0-9_][A-Za-z0-9._-]*", repo), "Invalid repository")
    require(not BUILD.is_symlink(), "Refusing a linked build directory")
    info = plistlib.loads((APP / "Contents/Info.plist").read_bytes())
    require(info["CFBundleShortVersionString"] == tag[1:], "Tag does not match the app")
    require(info["SUFeedURL"] == f"https://github.com/{repo}/releases/latest/download/appcast.xml",
            "Update feed does not match the repository")
    dmg = BUILD / f"Glossa-{tag[1:]}.dmg"
    archive = BUILD / f"Glossa-{tag[1:]}.zip"
    feed = BUILD / "appcast.xml"
    for path in (dmg, archive, feed):
        require(path.is_file() and not path.is_symlink(), f"Missing or invalid release asset: {path.name}")
    require({"arm64", "x86_64"}.issubset(run("lipo", "-archs", APP / "Contents/MacOS/Glossa").split()),
            "The installer must support both Apple silicon and Intel")
    run("codesign", "--verify", "--deep", "--strict", APP)
    run("codesign", "--verify", "--strict", dmg)
    if os.environ.get("GLOSSA_NOTARIZE") == "1":
        for path in (APP, dmg):
            run("xcrun", "stapler", "validate", path)
        en = "Signed with Developer ID and notarized by Apple."
        zh = "已通过 Developer ID 签名与 Apple 公证。"
    else:
        en = ("**Community build.** Signed with the project’s own certificate, with no Apple notarization. "
              "If macOS blocks the first launch, verify the source before following "
              "[Apple’s guide](https://support.apple.com/en-us/102445).")
        zh = ("**社区版**使用项目自己的证书签名，未经 Apple 公证。若首次打开受阻，请先核实来源。"
              "仅在信任这个版本时，按 [Apple 的说明](https://support.apple.com/zh-cn/102445)确认打开。")
    signing_requirement(APP / "Contents/MacOS/Glossa")
    remote = json.loads(run("gh", "repo", "view", repo, "--json", "nameWithOwner,visibility"))
    require(remote["visibility"] == "PUBLIC", "The signed update feed requires a public repository")
    require(remote["nameWithOwner"] == repo, "Use the canonical GitHub owner/repository capitalization")
    check_previous(repo, tag, info)

    installer = BUILD / "Glossa.dmg"
    cask = BUILD / "glossa.rb"
    manifest = BUILD / "SHA256SUMS.txt"
    notes = BUILD / "release-notes.md"
    for path in (installer, cask, manifest, notes):
        require(not path.is_symlink(), f"Refusing linked output: {path.name}")
    shutil.copyfile(dmg, installer)
    cask.write_text(run(sys.executable, "scripts/render-cask.py", dmg) + "\n")
    run("ruby", "-c", cask)
    manifest.write_text("".join(f"{digest(p)}  {p.name}\n" for p in (installer, archive, feed, cask)))
    url = f"https://github.com/{repo}/releases/download/{tag}/Glossa.dmg"
    notes.write_text(f"""## [Download Glossa.dmg for Mac · 下载 Mac 版]({url})

**macOS 26+ · Apple silicon & Intel** · One installer for both. The ZIP is for updates.

Open **Glossa.dmg**, drag **Glossa** to **Applications**, then open it there.
Choose **Setup Guide → Try It** from the menu bar to copy `MAPLE42` without granting permissions.

{en}

---

**macOS 26 及以上，Apple 芯片和 Intel 通用。** 只需下载 **Glossa.dmg**。ZIP 包供自动更新使用。

打开 **Glossa.dmg**，把 **Glossa** 拖入「应用程序」并从那里打开。
在菜单栏点「使用指南 → 试试选词」，无需授权就能从示例车票里复制 `MAPLE42`。

{zh}

![Drag Glossa to Applications · 将 Glossa 拖入应用程序](https://raw.githubusercontent.com/{repo}/{tag}/docs/images/install.png)
""")
    print(f"Prepared {tag} for {repo}. Nothing has been published.")


if __name__ == "__main__":
    require(len(sys.argv) == 2, "Usage: python3 scripts/prepare-release.py vX.Y.Z")
    main(sys.argv[1])
