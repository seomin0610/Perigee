#!/bin/sh
# Order = load order: TidalLockLyrics must hook setNowPlayingInfo: first, TidalHaptics after it; TidalQuickSeek, TidalKaraoke, TidalHeadphoneEQ, then TidalLoudness (audio stages run in load order; QuickSeek's fade must come before Karaoke's delay, Loudness's limiter catches EQ peaks).
set -e
cd "$(dirname "$0")"

export TT_BUILD="${TT_BUILD:-$(git describe --tags 2>/dev/null || echo dev)}"
export TT_BUILD="${TT_BUILD#v}"
ipa="${1:-TIDAL Music_ HiFi Sound_2.230.0_decrypted.ipa}"
[ -f "$ipa" ] || { echo "IPA not found: $ipa" >&2; exit 1; }
tidal=$(python3 -c '
import plistlib, re, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
f = next(n for n in z.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n))
print(plistlib.loads(z.read(f))["CFBundleShortVersionString"])
' "$ipa")
out="${2:-Perigee_TIDAL_${tidal}_$TT_BUILD.ipa}"
case $out in /*) ;; *) out="$(pwd)/$out" ;; esac

dylibs="
src/LockLyrics/TidalLockLyrics.dylib
src/SideloadFix/TidalSideloadFix.dylib
src/Privacy/TidalPrivacy.dylib
src/PerigeeLyrics/PerigeeLyrics.dylib
src/Meanings/TidalMeanings.dylib
src/KoreanSearch/TidalKoreanSearch.dylib
src/Offline/TidalOffline.dylib
src/Monochrome/TidalMonochrome.dylib
src/QuickSeek/TidalQuickSeek.dylib
src/Karaoke/TidalKaraoke.dylib
src/HeadphoneEQ/TidalHeadphoneEQ.dylib
src/Loudness/TidalLoudness.dylib
src/Cache/TidalCache.dylib
src/LiquidTab/TidalLiquidTab.dylib
src/Design/TidalDesign.dylib
src/Haptics/TidalHaptics.dylib
src/Core/TidalCore.dylib
"

python3 -I lang/extract.py >/dev/null
for d in $dylibs; do ./"$(dirname "$d")"/build.sh; done
src/WatchLyrics/build.sh

cyan -i "$ipa" -o "$out" -f $dylibs --overwrite

tmp=$(mktemp -d)
# cyan only injects into the iPhone app; TIDAL's watch app gets TidalWatchLyrics with cyan's insert_dylib
if wapp=$(unzip -Z1 "$out" | grep -m1 -E '^Payload/[^/]+\.app/Watch/[^/]+\.app/Info\.plist$'); then
	wapp=${wapp%/Info.plist}
	idylib=$(find "$(dirname "$(readlink -f "$(command -v cyan)")")/.." -path "*/cyan/tools/$(uname -s)/$(uname -m)/insert_dylib" | head -1)
	unzip -o -q "$out" "$wapp/*" -d "$tmp"
	wbin="$wapp/$(python3 -c 'import plistlib, sys; print(plistlib.load(open(sys.argv[1], "rb"))["CFBundleExecutable"])' "$tmp/$wapp/Info.plist")"
	"$idylib" --weak --inplace --all-yes @executable_path/Frameworks/TidalWatchLyrics.dylib "$tmp/$wbin" >/dev/null
	mkdir -p "$tmp/$wapp/Frameworks"
	cp src/WatchLyrics/TidalWatchLyrics.dylib "$tmp/$wapp/Frameworks/"
	# arm64_32 runs on every Apple Watch; dropping arm64 cuts ~50 MB the iPhone has to push to the watch over Bluetooth
	lipo=$(command -v lipo || echo "${THEOS:-$HOME/theos}/toolchain/linux/iphone/bin/lipo")
	find "$tmp/$wapp" -type f | while read -r f; do
		if "$lipo" -info "$f" 2>/dev/null | grep -q '^Architectures in the fat file'; then
			"$lipo" -thin arm64_32 "$f" -output "$f.thin" && mv "$f.thin" "$f"
		fi
	done
	(cd "$tmp" && zip -q -r "$out" "$wapp")
fi
unzip -o -q "$out" 'Payload/*/Info.plist' -d "$tmp"
exe=$(python3 -c 'import glob, os, plistlib, sys; f = glob.glob(sys.argv[1] + "/Payload/*.app/Info.plist")[0]; print(os.path.relpath(os.path.dirname(f), sys.argv[1]) + "/" + plistlib.load(open(f, "rb"))["CFBundleExecutable"])' "$tmp")
unzip -o -q "$out" "$exe" -d "$tmp"
# TIDAL hides the lyrics button in offline mode: that one branch becomes a jump
python3 - "$tmp/$exe" <<'PY'
import sys
d = bytearray(open(sys.argv[1], 'rb').read())
old = bytes.fromhex('086b6838c8000036f70318aaf5031aaa33008052ba0355f8')
i = d.find(old)
if i < 0 or d.find(old, i + 1) >= 0: sys.exit(print('offline lyrics button patch: pattern not found', file=sys.stderr))
d[i + 4:i + 8] = bytes.fromhex('06000014')
open(sys.argv[1], 'wb').write(d)
PY
python3 - "$tmp" <<'PY'
import glob, plistlib, sys
f = glob.glob(sys.argv[1] + '/Payload/*.app/Info.plist')[0]
p = plistlib.load(open(f, 'rb'))
p['MusicHapticsSupported'] = True
p['UIFileSharingEnabled'] = True
p['LSSupportsOpeningDocumentsInPlace'] = True
p['UIBackgroundModes'] = sorted(set(p.get('UIBackgroundModes', [])) | {'processing'})
p['BGTaskSchedulerPermittedIdentifiers'] = [p['CFBundleIdentifier'] + '.perigee.download.*']
plistlib.dump(p, open(f, 'wb'), fmt=plistlib.FMT_BINARY)
PY
(cd "$tmp" && zip -q "$out" Payload/*/Info.plist "$exe")

# Rootless jailbreak deb. Substrate and ElleKit load DynamicLibraries alphabetically, so A_, B_, ... keep the
# order above (TidalCore strips the prefix). No SideloadFix: an App Store install isn't re-signed.
lib="$tmp/deb/var/jb/Library/MobileSubstrate/DynamicLibraries"
mkdir -p "$lib" "$tmp/deb/DEBIAN"
set -- A B C D E F G H I J K L M N O P
for d in $dylibs; do
	n=$(basename "$d" .dylib)
	[ "$n" = TidalSideloadFix ] && continue
	cp "$d" "$lib/${1}_$n.dylib"
	echo '{ Filter = { Bundles = ( "com.aspiro.TIDAL" ); }; }' >"$lib/${1}_$n.plist"
	shift
done
case $TT_BUILD in [0-9]*) v=$TT_BUILD ;; *) v=0~$(printf %s "$TT_BUILD" | tr _ +) ;; esac
cat >"$tmp/deb/DEBIAN/control" <<EOF
Package: com.seomin0610.perigee
Name: Perigee
Version: $v
Architecture: iphoneos-arm64
Description: Tweaks for TIDAL
Maintainer: seomin0610
Author: seomin0610
Section: Tweaks
Depends: mobilesubstrate
EOF
deb="${out%.ipa}.deb"
dpkg-deb -Zxz --root-owner-group -b "$tmp/deb" "$deb" >/dev/null
rm -rf "$tmp"
echo "==> $out"
echo "==> $deb (version $TT_BUILD)"
