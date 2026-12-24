# Refuses a tree that is not ready to publish. Checks only: it publishes nothing.
# Pass the tag to compare it with the version.
failed=0
tag=$1
check() { name=$1; shift; if eval "$1"; then echo "ok    $name"; else echo "FAIL  $name"; failed=1; fi; }
project() { mix run --no-start --no-compile -e "IO.write($1)" 2>/dev/null | tail -1; }

mix compile >/dev/null || exit 1
version=$(project 'Mix.Project.config()[:version]')
source_url=$(project 'Mix.Project.config()[:source_url] || ""')

check "the working tree is clean" '[ -z "$(git status --porcelain)" ]'
check "version $version is not a development version" 'case "$version" in ""|*-dev) false ;; esac'
check "the tag is v$version" '[ -z "$tag" ] || [ "$tag" = "v$version" ]'
check "the changelog has an entry for $version" 'grep -qF "## $version" CHANGELOG.md'
check "the README no longer says it is not on Hex" '! grep -q "not on Hex yet" README.md'
check "source_url is set" 'case "$source_url" in https://*) ;; *) false ;; esac'
check "formatting" 'mix format --check-formatted'
check "docs build without warnings" '! mix docs 2>&1 | grep -qi warning'
check "the package works in a new project" 'sh test/consumer.sh >/dev/null 2>&1'
exit $failed
