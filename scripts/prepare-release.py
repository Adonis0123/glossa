"""Check a signed release against the installed update channel and stage the downloads."""
import argparse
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
from contextlib import ExitStack
from pathlib import Path

from check_distribution import check_installer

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
    spec = run("codesign", "-d", "-r-", binary)
    require(spec.startswith("designated => ") and "certificate" in spec,
            "Expected a stable certificate-based signing identity")
    return spec


def check_previous(repo, tag, current, delta_dir=None):
    # WHY: The last published binary records what installed copies trust.
    # WHY: Windows tags use --latest=false, so query /releases/latest and verify 404 against published vX.Y.Z releases.
    latest = subprocess.run(
        ["gh", "api", f"repos/{repo}/releases/latest"],
        text=True, capture_output=True,
    )
    if latest.returncode != 0:
        try:
            payload = json.loads(latest.stdout) if latest.stdout.strip() else {}
        except json.JSONDecodeError:
            payload = {}
        if ("(HTTP 404)" in latest.stderr and payload.get("message") == "Not Found"
                and str(payload.get("status", "")) == "404"):
            pages = json.loads(run("gh", "api", "--paginate", "--slurp", f"repos/{repo}/releases?per_page=100"))
            releases = [item for page in pages for item in page]
            has_macos = any(
                not item.get("draft") and not item.get("prerelease")
                and re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", item.get("tag_name", ""))
                for item in releases
            )
            require(not has_macos, "Found published macOS release(s), but GitHub Latest release is missing")
            return
        raise subprocess.CalledProcessError(latest.returncode, latest.args, latest.stdout, latest.stderr)
    previous = json.loads(latest.stdout)["tag_name"]
    require(version(previous) < version(tag), "Tag must be newer than the latest release")
    with ExitStack() as stack:
        if delta_dir is None:
            folder = stack.enter_context(tempfile.TemporaryDirectory())
        else:
            delta_dir.mkdir()
            folder = delta_dir
        name = f"Glossa-{previous[1:]}.zip"
        subprocess.run(["gh", "release", "download", previous, "--repo", repo, "--pattern", name,
                        *(["--pattern", "appcast.xml"] if delta_dir else []), "--dir", folder], check=True)
        with zipfile.ZipFile(Path(folder) / name) as archive:
            require(archive.getinfo(INFO).file_size < 1024 * 1024, "Previous Info.plist has an unexpected size")
            old = plistlib.loads(archive.read(INFO))
            executable = "Glossa.app/Contents/MacOS/Glossa"
            require(archive.getinfo(executable).file_size <= 128 * 1024 * 1024, "Previous executable has an unexpected size")
            previous_binary = Path(folder) / "previous"
            previous_binary.write_bytes(archive.read(executable))
            require(signing_requirement(previous_binary) == signing_requirement(APP / "Contents/MacOS/Glossa"),
                    "The app signing identity changed. Plan a migration before releasing.")
    require(old["CFBundleShortVersionString"] == previous[1:], "Previous archive version mismatch")
    require(int(old["CFBundleVersion"]) < int(current["CFBundleVersion"]), "Build numbers must increase")
    for key in ("CFBundleIdentifier", "SUPublicEDKey", "SUFeedURL"):
        require(old[key] == current[key], f"{key} differs from the latest release. Check update compatibility.")
    if delta_dir is not None:
        require(all(re.fullmatch(r"[0-9]+", info["CFBundleVersion"]) for info in (old, current)),
                "Expected numeric Sparkle builds")
        (delta_dir / "Info.plist").write_bytes(plistlib.dumps(old))
        subprocess.run(["swift", "scripts/verify-update.swift", delta_dir / "Info.plist",
                        delta_dir / "appcast.xml", delta_dir / name, repo, "--archive-only"], check=True)
        return old["CFBundleVersion"]


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def promote(outputs):
    # WHY: Keep the old inodes until the final rename succeeds so all outputs can roll back.
    with ExitStack() as rollback:
        for source in outputs:
            target = BUILD / source.name
            previous = source.with_name(source.name + ".previous")
            if target.exists():
                os.link(target, previous)
            source.replace(target)
            if previous.exists():
                rollback.callback(previous.replace, target)
            else:
                rollback.callback(target.replace, source)
        rollback.pop_all()


def release_notes(repo, tag, size_bytes, notarized):
    assets = f"https://github.com/{repo}/releases/download/{tag}"
    size = f"{size_bytes / 1_000_000:.1f} MB"
    if notarized:
        en = "Signed with Developer ID and notarized by Apple. "
        zh = "已通过 Developer ID 签名与 Apple 公证。"
    else:
        en = ("**Community build.** Glossa is self-signed and not notarized by Apple. "
              "macOS will probably say it could not verify that Glossa.dmg is free of malware. "
              "That means Apple has not checked the file, not that malware was found.\n\n"
              "1. Click **Done**. **Move to Trash** deletes the download.\n"
              "2. Run `shasum -a 256 ~/Downloads/Glossa.dmg` in Terminal and compare the result with "
              f"[SHA256SUMS.txt]({assets}/SHA256SUMS.txt). If they differ, delete the file.\n"
              "3. If they match and you trust this project, open **System Settings → Privacy & Security**, "
              "scroll down to **Security** and click **Open Anyway** next to Glossa.dmg. "
              "See [Apple’s guidance](https://support.apple.com/en-us/102445).\n"
              "4. If the app shows the same alert, click **Done** and repeat step 3 for Glossa.\n\n")
        zh = ("**社区版**使用项目自签证书，未经 Apple 公证。macOS 多半会提示无法验证 Glossa.dmg 是否包含恶意软件。"
              "意思是 Apple 没有检查过这个文件，并没有说查出了恶意软件。\n\n"
              "1. 点「完成」。「移到废纸篓」会删掉安装包。\n"
              "2. 在终端运行 `shasum -a 256 ~/Downloads/Glossa.dmg`，和 "
              f"[SHA256SUMS.txt]({assets}/SHA256SUMS.txt) 里的对应一行对比。不一致就删掉文件。\n"
              "3. 一致，并且你信任这个项目，就打开「系统设置 → 隐私与安全性」，往下滚动到「安全性」，"
              "点 Glossa.dmg 旁边的「仍要打开」。详见 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。\n"
              "4. 如果应用也弹出同样的提示，先点「完成」，再对 Glossa 重复第 3 步。\n\n")

    return f"""## [Download Glossa.dmg · 下载 Mac 版]({assets}/Glossa.dmg)

**macOS 26+ · Apple silicon & Intel · {size}** · [SHA-256]({assets}/SHA256SUMS.txt)

{en}**Stop if the alert says the file is damaged, contains malware or will damage your Mac.**

1. Open **Glossa.dmg**, drag **Glossa** into **Applications**, then open it from there. Glossa handles ZIP and delta files automatically.
2. From the menu bar, choose **Setup Guide → Try It**. Click `MAPLE42` and press Return to copy it. No permissions needed for the sample.
3. In **Settings → Updates**, turn on automatic checks to get notified about new versions. You can then turn on background downloads.

**Moving from a local build?** Quit Glossa first, then choose **Replace** when macOS asks. You only need to do this once to get in-app updates.

---

**macOS 26 及以上 · Apple 芯片和 Intel 通用 · {size}** · [安装包校验值]({assets}/SHA256SUMS.txt)

{zh}**如果提示文件已损坏、包含恶意软件或会损坏电脑，请停止安装。**

1. 打开 **Glossa.dmg**，把 **Glossa** 拖进「应用程序」，再从那里打开。应用内更新会自动选择补丁或完整 ZIP。
2. 在菜单栏点「使用指南 → 试试选词」。点一下 `MAPLE42`，按回车就能复制。试这个示例不用开权限。
3. 想收到新版提醒，去「设置 → 软件更新」打开「自动检查更新」。还可以选择「后台下载，退出时安装」。

**从本地构建升级？** 请先退出 Glossa，拖入时选「替换」。只需手动替换这一次，以后就能在应用内更新。

![Drag Glossa to Applications · 将 Glossa 拖入应用程序](https://raw.githubusercontent.com/{repo}/{tag}/docs/images/install.png)
"""


def main(tag, community_account=None):
    version(tag)
    notarized = os.environ.get("GLOSSA_NOTARIZE") == "1"
    if notarized:
        require(community_account is None, "Developer ID releases cannot use a community signing account")
    else:
        require(community_account and community_account.strip(),
                "Use scripts/prepare-community.sh to sign a fresh feed for this community release")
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
    for path in (dmg, archive):
        require(path.is_file() and not path.is_symlink(), f"Missing or invalid release asset: {path.name}")
    require({"arm64", "x86_64"}.issubset(run("lipo", "-archs", APP / "Contents/MacOS/Glossa").split()),
            "The installer must support both Apple silicon and Intel")
    run("codesign", "--verify", "--deep", "--strict", APP)
    for name in ("appcast.xml", "Glossa.dmg", "glossa.rb", "SHA256SUMS.txt", "release-notes.md"):
        path = BUILD / name
        require(not path.is_symlink() and (not path.exists() or path.is_file()),
                f"Invalid release output: {path.name}")

    # WHY: A concurrent rebuild could otherwise replace the installer after verification.
    with tempfile.TemporaryDirectory(dir=BUILD, prefix=".release-") as folder:
        stage = Path(folder)
        candidate = stage / dmg.name
        shutil.copyfile(dmg, candidate)
        if community_account is not None:
            shutil.copyfile(archive, stage / archive.name)
            archive = stage / archive.name
        check_installer(candidate, community=not notarized, expected=APP,
                        evidence=os.environ.get("GLOSSA_DISTRIBUTION_EVIDENCE") or None)
        if notarized:
            for path in (APP, candidate):
                run("xcrun", "stapler", "validate", path)
        signing_requirement(APP / "Contents/MacOS/Glossa")
        remote = json.loads(run("gh", "repo", "view", repo, "--json", "nameWithOwner,visibility"))
        require(remote["visibility"] == "PUBLIC", "The signed update feed requires a public repository")
        require(remote["nameWithOwner"] == repo, "Use the canonical GitHub owner/repository capitalization")
        previous = check_previous(repo, tag, info, stage / "base" if community_account else None)

        cask = stage / "glossa.rb"
        cask.write_text(run(sys.executable, "scripts/render-cask.py", candidate) + "\n")
        run("ruby", "-c", cask)
        installer = candidate.rename(stage / "Glossa.dmg")
        notes = stage / "release-notes.md"
        notes.write_text(release_notes(repo, tag, installer.stat().st_size, notarized), encoding="utf-8")
        patches = []
        if community_account is not None:
            subprocess.run(["scripts/make-appcast.sh", "--account", community_account, "--stage", stage.name],
                           check=True)
            feed = stage / "appcast.xml"
            if previous:
                patch = stage / f"Glossa{info['CFBundleVersion']}-{previous}.delta"
                if patch.is_file():
                    target = BUILD / patch.name
                    require(not target.is_symlink() and (not target.exists() or target.is_file()),
                            "Invalid patch destination")
                    patches.append(patch)
        require(feed.is_file() and not feed.is_symlink() and feed.stat().st_size,
                "Missing or invalid release asset: appcast.xml")
        manifest = stage / "SHA256SUMS.txt"
        manifest.write_text("".join(f"{digest(p)}  {p.name}\n" for p in (installer, archive, feed, cask, *patches)))
        promote(path for path in (installer, archive, cask, manifest, notes, *patches, feed) if path.parent == stage)
    print(f"Prepared {tag} for {repo}. Nothing has been published.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tag")
    parser.add_argument("--community-account", help="Sign a community feed after verifying the installer")
    args = parser.parse_args()
    main(args.tag, args.community_account)
