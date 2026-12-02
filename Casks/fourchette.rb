cask "fourchette" do
  version "0.2.0"
  sha256 "eb3d7c1f2fa3784487dfe94ee92d5817830bb0a547b04397d0b594dd5f94ce76"

  url "https://github.com/dovatgabriel/fourchette/releases/download/v#{version}/Fourchette.dmg"
  name "Fourchette"
  desc "Git client with a terminal version"
  homepage "https://github.com/dovatgabriel/fourchette"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :sonoma

  app "Fourchette.app"
  binary "#{appdir}/Fourchette.app/Contents/MacOS/Fourchette", target: "fourchette"

  zap trash: [
    "~/Library/Application Support/Fourchette",
    "~/Library/Preferences/ch.gabrieldovat.fourchette.plist",
  ]
end
