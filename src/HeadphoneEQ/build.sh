#!/bin/sh
set -e
cd "$(dirname "$0")"

export THEOS="${THEOS:-$HOME/theos}"
[ -d "$THEOS" ] || { echo "Theos not found at $THEOS (set THEOS=...)" >&2; exit 1; }

tmp=$(mktemp -d)
curl -fsSL --retry 2 -o "$tmp/INDEX.md" https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/INDEX.md && python3 -I models.py "$tmp/INDEX.md" models.json ||
	[ -f models.json ] || { echo "No AutoEq model list" >&2; exit 1; }
rm -rf "$tmp" .theos/obj

make FINALPACKAGE=1
cp .theos/obj/TidalHeadphoneEQ.dylib .
echo "==> $(pwd)/TidalHeadphoneEQ.dylib"

if [ -n "$1" ]; then
	cyan -w -i "$1" -o TIDAL_HeadphoneEQ.ipa -f TidalHeadphoneEQ.dylib --overwrite
	echo "==> $(pwd)/TIDAL_HeadphoneEQ.ipa"
fi
