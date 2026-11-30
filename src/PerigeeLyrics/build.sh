#!/bin/sh
# ./build.sh path/to/TIDAL_decrypted.ipa  -> also writes ./TIDAL_PerigeeLyrics.ipa (needs cyan)
set -e
cd "$(dirname "$0")"

export THEOS="${THEOS:-$HOME/theos}"
[ -d "$THEOS" ] || { echo "Theos not found at $THEOS (set THEOS=...)" >&2; exit 1; }

key="${SPICY_KEY:-}"
for f in ../../.env ../../../.env; do
	[ -n "$key" ] || [ ! -f "$f" ] || key=$(sed -n 's/^ *spicykey *= *//Ip' "$f" | tr -d "\"' \r")
done
python3 - "$key" >src/SpicyKey.h <<'PY'
import sys
k = sys.argv[1].encode()
if k: print("#define RL_SPICY_BLOB { %s }" % ", ".join(str(b ^ ((0xA7 + i) & 0xFF)) for i, b in enumerate(k)))
PY
make FINALPACKAGE=1
cp .theos/obj/PerigeeLyrics.dylib .
echo "==> $(pwd)/PerigeeLyrics.dylib"

if [ -n "$1" ]; then
	cyan -w -i "$1" -o TIDAL_PerigeeLyrics.ipa -f PerigeeLyrics.dylib --overwrite
	echo "==> $(pwd)/TIDAL_PerigeeLyrics.ipa"
fi
