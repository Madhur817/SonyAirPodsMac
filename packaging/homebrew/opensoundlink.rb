# Homebrew cask template. render_cask.sh fills in the double-underscore
# placeholders (app name and cask token from APP_NAME, bundle identifier from
# the built app, SHA-256 of the disk image) and drops this comment. For each
# release, .github/workflows/release.yml keeps the result in its build
# artifact and, when the repository has a HOMEBREW_TAP_TOKEN secret, commits
# it to Casks/<token>.rb in the owner's homebrew-tap repository. Every build
# (build.yml) renders it from its own disk image and runs `brew style` and
# `brew audit` on it, so a cask that Homebrew would reject fails the build.
cask "__CASK_TOKEN__" do
  version "__VERSION__"
  sha256 "__SHA256__"

  url "https://github.com/__REPOSITORY__/releases/download/v#{version}/__APP_NAME__-#{version}.dmg"
  name "__APP_NAME__"
  desc "Menu bar companion for wireless headphones"
  homepage "https://github.com/__REPOSITORY__"

  livecheck do
    url :url
    strategy :github_latest
  end

  # The app updates itself, so `brew upgrade` leaves it alone (unless --greedy).
  auto_updates true
  depends_on macos: :ventura

  app "__APP_NAME__.app"

  uninstall quit: "__BUNDLE_ID__"

  # Also the settings of builds from before the bundle identifier changed
  # (AppInfo.legacyBundleIdentifiers). Homebrew wants this list sorted.
  zap trash: [
    "~/Library/Caches/__BUNDLE_ID__",
    "~/Library/HTTPStorages/__BUNDLE_ID__",
    "~/Library/Preferences/com.example.SonyAirPodsMac.plist",
    "~/Library/Preferences/io.github.madhur817.OpenSoundLink.plist",
    "~/Library/Preferences/__BUNDLE_ID__.plist",
    "~/Library/Saved Application State/__BUNDLE_ID__.savedState",
  ]

  # Releases are ad-hoc signed, not notarized. Homebrew no longer strips the
  # quarantine flag, so macOS blocks the first launch, as it does for the
  # disk image downloaded by hand.
  caveats <<~EOS
    __APP_NAME__ is not notarized, so macOS blocks its first launch.
    Open it once, then allow it under
      System Settings > Privacy & Security > Open Anyway
  EOS
end
