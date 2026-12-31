# Installs the tested Blood into $1 after checking it against the checksum recorded here.
set -e
version=0.0.29
case "$(uname -s) $(uname -m)" in
"Linux x86_64") host=linux-x86_64 sha=9b79537d6096747979ea1d63d92a14aacd4a041ab8e1b4c6e8e74329ab421083 ;;
"Linux aarch64") host=linux-arm64 sha=7d89c373b932ae318c022644e7101fa9a2cd792ff293e76012c19abcc5b51025 ;;
"Darwin arm64") host=macos-arm64 sha=f9d08c66232ecf20ac9b57653e9556fd1f21e956e72cae2ba7cf829e303e7e86 ;;
*) echo "no Blood toolchain for $(uname -sm)"; exit 1 ;;
esac
mkdir -p "$1"
archive="$1/blood.tar.gz"
curl -sSfL --retry 3 --proto '=https' -o "$archive" \
  "https://github.com/anomalyco/blood/releases/download/v$version/blood-$version-$host.tar.gz"
if command -v sha256sum >/dev/null; then sum=$(sha256sum "$archive"); else sum=$(shasum -a 256 "$archive"); fi
[ "${sum%% *}" = "$sha" ] || { echo "blood $version does not match its checksum"; exit 1; }
tar xzf "$archive" -C "$1"
rm "$archive"
"$1/blood" --version
