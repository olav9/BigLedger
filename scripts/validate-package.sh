#!/bin/sh
# Checks a packaged zip holds exactly the addon's files, all in a BigLedger folder: nothing missing
# (e.g. a file left out of the package) and nothing extra (e.g. CLAUDE.md or the scripts).
# Usage: scripts/validate-package.sh path/to/BigLedger.zip
set -eu

archive=${1:?usage: validate-package.sh <zip>}
actual=$(mktemp)
expected=$(mktemp)
trap 'rm -f "$actual" "$expected"' EXIT INT TERM

# Paths with backslashes (some Windows zip tools) count as slashes; folder entries are dropped.
unzip -Z1 "$archive" | tr '\\' '/' | sed '/\/$/d' | LC_ALL=C sort > "$actual"
printf '%s\n' \
    BigLedger/BigLedger.lua \
    BigLedger/BigLedger_Camelot.toc \
    BigLedger/CHANGELOG.md \
    BigLedger/Crafting.lua \
    BigLedger/CraftingTab.lua \
    BigLedger/Disenchanting.lua \
    BigLedger/DisenchantingTab.lua \
    BigLedger/Images/ledger_icon.tga \
    BigLedger/Images/ledger_icon_round.tga \
    BigLedger/Images/ledger_icon_small.tga \
    BigLedger/LICENSE \
    BigLedger/LedgerWindow.lua \
    BigLedger/Trade.lua \
    BigLedger/TradesTab.lua \
    BigLedger/MinimapButton.lua \
    BigLedger/Vendor.lua | LC_ALL=C sort > "$expected"

if ! cmp -s "$actual" "$expected"; then
    echo "error: $archive has unexpected contents (- expected, + actual):" >&2
    diff "$expected" "$actual" >&2 || true
    exit 1
fi
# The packager must have filled in the version in the TOC.
for toc in $(grep '\.toc$' "$actual"); do
    if unzip -p "$archive" "$toc" | grep -q '@project-version@'; then
        echo "error: $toc in $archive still has @project-version@" >&2
        exit 1
    fi
done
echo "package contents valid: $archive"
