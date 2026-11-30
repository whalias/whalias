cask "whalias" do
  version "0.1.2"
  # Fill this from `shasum -a 256` of the release disk image before copying
  # this cask to github.com/whalias/homebrew-tap. The URL does not exist until
  # the v0.1.0 GitHub release is published.
  sha256 "871bb7df2408d6d39e425b8124fc3fad3a9ecf21c4d72fb3ddefe308fcbf5ea5"

  url "https://github.com/whalias/whalias/releases/download/v#{version}/Whalias-#{version}-arm64.dmg"
  name "Whalias"
  desc "Names for Docker containers on this Mac"
  homepage "https://whalias.dev"

  depends_on macos: ">= :tahoe"

  app "Whalias.app"

  uninstall_preflight do
    system_command "/Applications/Whalias.app/Contents/Resources/whalias",
                   args: ["uninstall"],
                   sudo: true
  end
end
