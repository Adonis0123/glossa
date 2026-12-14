# Template. The release attaches a rendered glossa.rb with a verified DMG checksum.
cask "glossa" do
  version "__VERSION__"
  sha256 "__SHA256__"

  url "https://github.com/__REPOSITORY__/releases/download/v#{version}/Glossa.dmg"
  name "Glossa"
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
    This community build uses Glossa's own signature and has no Apple notarization.
    If macOS blocks the first launch, verify the source before following Apple's guide.
    https://support.apple.com/en-us/102445
  EOS
end
