# Installs the tested Blood into $1 after checking it against the checksum recorded here.
set -e
version=0.0.30
case "$(uname -s) $(uname -m)" in
"Linux x86_64") host=linux-x86_64 sha=634709a5df3dcea0b6922ad6d48c426cfe92987f1457c4a13e678ab4915cf1ab ;;
"Linux aarch64") host=linux-arm64 sha=db755c912a1de54152ba1cb7bebcc0cf7266356416df4f29e650df3bae96a387 ;;
"Darwin arm64") host=macos-arm64 sha=302e8fa1c7cdf15822870f8c4577eb7fd1f4796f06beedba6f545f2ac55007ed ;;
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
