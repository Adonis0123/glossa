# Template. The release attaches a rendered glossa.rb with a verified DMG checksum.
cask "glossa" do
  version "__VERSION__"
  sha256 "__SHA256__"

  url "https://github.com/__REPOSITORY__/releases/download/v#{version}/Glossa-#{version}.dmg"
  name "Glossa"
  desc "Menu-bar translator for text under the pointer, selections and images"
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
    Glossa is signed with its own certificate but not notarized by Apple, so macOS
    blocks the first launch. To open it:

      1. Open Glossa from Applications. macOS says it cannot verify the app; click Done.
      2. Open System Settings → Privacy & Security.
      3. Scroll to Security, find "Glossa was blocked…", and click Open Anyway.
      4. Confirm with your password or Touch ID, then click Open Anyway again.

    Only approve a release you trust. Glossa verifies signed updates in the app.
  EOS
end
