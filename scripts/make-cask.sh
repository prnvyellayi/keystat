#!/bin/sh
# Writes build/keystat.rb, a Homebrew cask for the zip that `make release` produced.
#
#   scripts/make-cask.sh <https download url> [homepage url]
#
# The download url is where build/Keystat.zip will be published. If it contains the version
# number, the cask writes it as #{version}, so a later release only changes two lines.
# The version is read from the app inside the zip and the checksum is computed from the zip, so
# the cask always describes the file that is actually there.
#
# A cask only installs cleanly from a notarized build: Homebrew no longer lets a cask skip
# Gatekeeper's quarantine. The zip from `make release` is ad-hoc signed, so a cask made from it is
# for checking the cask itself, not for publishing.
set -eu
cd "$(dirname "$0")/.."

fail() {
    echo "make-cask: $1" >&2
    exit 1
}

[ $# -ge 1 ] && [ $# -le 2 ] || fail "usage: scripts/make-cask.sh <https download url> [homepage url]"
URL="$1"
ZIP="build/Keystat.zip"
OUT="build/keystat.rb"

case "$URL" in
    https://?*) ;;
    *) fail "the download url must start with https:// (got: $URL)" ;;
esac
# The url and homepage go into Ruby strings: refuse anything that could end one or run code in it.
for VALUE in "$URL" "${2:-}"; do
    case "$VALUE" in
        *\"* | *\\* | *\#* | *' '* | *'
'*) fail "a url may not contain quotes, backslashes, #, spaces or line breaks (got: $VALUE)" ;;
    esac
done
if [ $# -eq 2 ]; then
    HOMEPAGE="$2"
    case "$HOMEPAGE" in
        https://?*) ;;
        *) fail "the homepage must start with https:// (got: $HOMEPAGE)" ;;
    esac
else
    # The site the download comes from.
    HOMEPAGE="$(printf '%s' "$URL" | sed -E 's|^(https://[^/]+).*$|\1/|')"
fi

[ -f "$ZIP" ] || fail "$ZIP is missing. Run \`make release\` first."

VERSION="$(unzip -p "$ZIP" Keystat.app/Contents/Info.plist 2>/dev/null \
    | plutil -extract CFBundleShortVersionString raw -o - - 2>/dev/null)" \
    || fail "could not read the version from Keystat.app/Contents/Info.plist inside $ZIP. Is it the zip from \`make release\`?"
case "$VERSION" in
    '' | *[!0-9.]*) fail "the version in $ZIP is not a plain version number (got: $VERSION)" ;;
esac

SHA="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
[ ${#SHA} -eq 64 ] || fail "could not compute the checksum of $ZIP"
# `make release` writes the checksum next to the zip. If it is there and differs, the zip was
# changed afterwards, and a cask for it would not match what gets published.
if [ -f "$ZIP.sha256" ]; then
    RECORDED="$(awk '{print $1}' "$ZIP.sha256")"
    [ "$RECORDED" = "$SHA" ] || fail "$ZIP does not match $ZIP.sha256. Run \`make release\` again."
fi

# Homebrew's style wants the version interpolated where the url repeats it.
URL_RUBY="$(printf '%s' "$URL" | awk -v version="$VERSION" '{
    out = ""
    while ((at = index($0, version)) > 0) {
        out = out substr($0, 1, at - 1) "#{version}"
        $0 = substr($0, at + length(version))
    }
    print out $0
}')"

cat > "$OUT" <<CASK
cask "keystat" do
  version "$VERSION"
  sha256 "$SHA"

  url "$URL_RUBY"
  name "Keystat"
  desc "Menu-bar typing statistics measured from real work"
  homepage "$HOMEPAGE"

  depends_on macos: :sonoma

  app "Keystat.app"
  binary "#{appdir}/Keystat.app/Contents/MacOS/keystat"

  uninstall quit: "app.keystat.Keystat"

  zap login_item: "Keystat",
      trash:      "~/Library/Application Support/Keystat"

  caveats <<~EOS
    Run \`keystat setup\` to accept the privacy rules and grant Input Monitoring.
  EOS
end
CASK

echo "Wrote $OUT (version $VERSION, sha256 $SHA)"
