#!/bin/sh
# Checks the addon without the game: Lua syntax (Lua 5.1, as the game uses), the TOC file and the images.
# Usage: scripts/check.sh [tag]   With a tag (e.g. v0.9.0 or v0.9.0-beta1), also checks it's a valid
# release tag. Run by CI on every push and by the release workflow before packaging.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
tag=${1:-}
toc=BigLedger_Camelot.toc
failed=0
fail() { echo "error: $*" >&2; failed=1; }

# --- Lua syntax -----------------------------------------------------------------------------------------
luac=$(command -v luac5.1 || command -v luac || true)
if [ -z "$luac" ]; then
    echo "error: luac (Lua 5.1) is required" >&2
    exit 1
fi
for file in *.lua; do
    "$luac" -p "$file" || fail "Lua syntax error in $file"
    grep -qx "$file" "$toc" || fail "$toc doesn't list $file"
done

# --- TOC file -------------------------------------------------------------------------------------------
interface=$(sed -n 's/^## Interface: *//p' "$toc" | tr -d '\r')
[ "$interface" = 16001 ] || fail "$toc: ## Interface is '$interface', expected 16001 (WoW Forever)"

# The packager uploads to CurseForge using this project ID.
curse_id=$(sed -n 's/^## X-Curse-Project-ID: *//p' "$toc" | tr -d '\r')
case "$curse_id" in
    '') ;; # no CurseForge upload
    *[!0-9]*) fail "$toc: ## X-Curse-Project-ID must be a number: '$curse_id'" ;;
esac

# The version comes from the release tag (the packager replaces @project-version@).
grep -qx '## Version: @project-version@' "$toc" || fail "$toc: ## Version must be @project-version@"
for file in $(tr -d '\r' < "$toc" | grep -v '^#' | grep -v '^$'); do
    [ -f "$file" ] || fail "$toc lists $file, which doesn't exist"
done

# --- Images ---------------------------------------------------------------------------------------------
# The game shows nothing, or a green square, for a missing image. Paths are written without .tga.
for image in $(cat "$toc" ./*.lua | tr -d '\r' | sed 's/\\\\/\\/g' \
    | sed -n 's/.*AddOns\\BigLedger\\Images\\\([A-Za-z0-9_]*\).*/\1/p' | sort -u); do
    [ -f "Images/$image.tga" ] || fail "Images/$image.tga is used but doesn't exist"
done

# --- Release tag ----------------------------------------------------------------------------------------
# The packager only treats a version as a prerelease if it contains "alpha" or "beta".
if [ -n "$tag" ]; then
    echo "$tag" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta)[0-9]*)?$' \
        || fail "release tag '$tag' must look like v1.2.3, v1.2.3-beta1 or v1.2.3-alpha1"
    grep -q "^## $tag\$" CHANGELOG.md || fail "CHANGELOG.md has no '## $tag' section"
fi

if [ "$failed" -ne 0 ]; then exit 1; fi
echo "check passed${tag:+ for $tag}"
