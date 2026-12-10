#!/bin/sh
set -e
cd "$(dirname "$0")"

export THEOS="${THEOS:-$HOME/theos}"
[ -d "$THEOS" ] || { echo "Theos not found at $THEOS (set THEOS=...)" >&2; exit 1; }

make clean >/dev/null
python3 -I -c '
import pathlib, plistlib, sys
files = {f.stem: f.read_bytes() for f in pathlib.Path(sys.argv[1]).glob("*.strings") if f.stem != "en"}
plistlib.dump(files, open(sys.argv[2], "wb"), fmt=plistlib.FMT_BINARY)
' ../../lang lang.plist
make FINALPACKAGE=1
cp .theos/obj/TidalCore.dylib .
echo "==> $(pwd)/TidalCore.dylib"
