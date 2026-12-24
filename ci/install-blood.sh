# Installs the tested Blood into $1 after checking it against the checksum recorded here.
set -e
version=0.0.22
case "$(uname -s) $(uname -m)" in
"Linux x86_64") host=linux-x86_64 sha=f2189452575967f00d754e8a9c67dc6a915f9d8e8110b65514dcf52547e20b7b ;;
"Linux aarch64") host=linux-arm64 sha=2a40114ff137097ea3910351f8859762712af567d5d4387ccf92ed15071da468 ;;
"Darwin arm64") host=macos-arm64 sha=c25990eff1787df0a1be04a66173f5f46c32d0c9c90766ec3b28a70d6f17d5c4 ;;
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
