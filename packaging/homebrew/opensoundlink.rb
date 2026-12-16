# Homebrew cask template. For each release, .github/workflows/release.yml
# fills in the double-underscore placeholders (app name and cask token from
# its APP_NAME, bundle identifier from the built app, SHA-256 of the release's
# disk image), drops this comment and,
# when the repository has a HOMEBREW_TAP_TOKEN secret, commits the result to
# Casks/<token>.rb in the owner's homebrew-tap repository. Each release run
# also keeps the filled-in cask in its build artifact.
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

  # The app updates itself, so `brew upgrade` leaves it alone.
  auto_updates true
  depends_on macos: ">= :ventura"

  app "__APP_NAME__.app"

  # Releases are ad-hoc signed, not notarized: without this, Gatekeeper
  # refuses to open the app the first time.
  postflight do
    system_command "/usr/bin/xattr",
                   args:         ["-dr", "com.apple.quarantine", "#{appdir}/__APP_NAME__.app"],
                   must_succeed: false
  end

  uninstall quit: "__BUNDLE_ID__"

  zap trash: [
    "~/Library/Caches/__BUNDLE_ID__",
    "~/Library/HTTPStorages/__BUNDLE_ID__",
    "~/Library/Preferences/__BUNDLE_ID__.plist",
    "~/Library/Saved Application State/__BUNDLE_ID__.savedState",
  ]
end
