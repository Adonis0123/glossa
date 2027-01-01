cask "glossa" do
  version "__VERSION__"
  sha256 "__SHA256__"

  url "https://github.com/__REPOSITORY__/releases/download/v#{version}/Glossa.dmg"
  name "Keyling"
  desc "Look up words, capture text from images, and translate from the menu bar"
  homepage "https://github.com/__REPOSITORY__"

  livecheck do
    url "https://github.com/__REPOSITORY__/releases/latest/download/appcast.xml"
    strategy :sparkle, &:short_version
  end

  auto_updates true
  depends_on macos: :tahoe

  app "Glossa.app"

  uninstall quit: "io.github.adonis0123.glossa"

  zap trash: [
    "~/Library/Caches/io.github.adonis0123.glossa",
    "~/Library/HTTPStorages/io.github.adonis0123.glossa",
    "~/Library/Preferences/io.github.adonis0123.glossa.plist",
  ]

  caveats <<~EOS
    This community build uses Keyling's own signature and has no Apple notarization.
    On macOS 15 and later, approve Keyling at first launch via System Settings -> Privacy & Security -> Security -> Open Anyway (depending on the macOS version, Glossa.dmg may also be blocked).
    If downloading Glossa.dmg manually, use Safari or Chrome instead of Mac App Store Feishu or WeChat (quarantine flag 0x0004 can cause -10810 or Operation not permitted even after Open Anyway).
    Stop if macOS reports malware, a damaged app or harm to your Mac.
    https://support.apple.com/en-us/102445
  EOS
end
