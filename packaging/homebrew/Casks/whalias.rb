cask "whalias" do
  version "0.1.3"
  # Fill this from `shasum -a 256` of the release disk image before copying
  # this cask to github.com/whalias/homebrew-tap. The URL does not exist until
  # the v0.1.0 GitHub release is published.
  sha256 "8179102916ee571d47979808307f16909d2ee25e6c8650537d158ca4240dac5a"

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
