#!/bin/sh
# Theos has no watchOS target on Linux: its clang builds against the iOS SDK headers and its lld (ld64 doesn't
# know arm64_32 .tbd files) links against the iOS SDK's Foundation/libSystem .tbd files retargeted to watchOS. With Xcode it links against the
# watchOS SDK, but headers still come from iOS: watchOS' UIKit headers have no UIView/UILabel.
set -e
cd "$(dirname "$0")"

export THEOS="${THEOS:-$HOME/theos}"
out=TidalWatchLyrics.dylib
rm -rf .theos/obj
mkdir -p .theos/obj

if lib=$(xcrun --sdk watchos --show-sdk-path 2>/dev/null); then
	cc="xcrun clang" inc=$(xcrun --sdk iphoneos --show-sdk-path) lipo=lipo sign="codesign -f -s -"
else
	bin="$THEOS/toolchain/linux/iphone/bin"
	cc="$bin/clang" inc="$THEOS/sdks/iPhoneOS27.2.sdk" lib=.theos/watchos-stub lipo="$bin/lipo" sign="$bin/ldid -S" ld=-fuse-ld=lld
	[ -d "$inc" ] || { echo "iPhoneOS27.2.sdk not found in $THEOS/sdks" >&2; exit 1; }
	[ -f "$lib/System/Library/Frameworks/CoreText.framework/CoreText.tbd" ] || python3 - "$inc" "$lib" <<'PY'
import glob, os, re, sys
sdk, out = sys.argv[1:]
files = ['usr/lib/libSystem.tbd', 'usr/lib/libSystem.B.tbd', 'usr/lib/libobjc.tbd', 'usr/lib/libobjc.A.tbd',
         'System/Library/Frameworks/Foundation.framework/Foundation.tbd',
         'System/Library/Frameworks/CoreFoundation.framework/CoreFoundation.tbd',
         'System/Library/Frameworks/NaturalLanguage.framework/NaturalLanguage.tbd',
         'System/Library/Frameworks/CoreText.framework/CoreText.tbd',
         'System/Library/Frameworks/CoreGraphics.framework/CoreGraphics.tbd']
files += [os.path.relpath(f, sdk) for f in glob.glob(sdk + '/usr/lib/system/*.tbd')]
for f in files:
    text = open(os.path.join(sdk, f)).read()
    text = re.sub(r'\[[^\[\]]*-ios[^\[\]]*\]', '[ arm64_32-watchos, arm64-watchos ]', text)
    os.makedirs(os.path.dirname(os.path.join(out, f)), exist_ok=True)
    open(os.path.join(out, f), 'w').write(text)
PY
fi

# Perigee Lyrics' fetch/parse code and TidalMonochrome are built in as is, with shim/ standing in for UIKit
pl=../PerigeeLyrics/src
for a in arm64_32 arm64; do
	for f in Tweak.m RLWatchStub.m $pl/RLLyrics.m $pl/RLSources.m $pl/RLTranslate.m $pl/RLRoman.m $pl/RLHangul.c ../Monochrome/Tweak.m; do
		$cc -target $a-apple-watchos7.0 -isysroot "$inc" -Ishim -F"$inc/System/Library/SubFrameworks" -Wno-incompatible-sysroot -D__WATCH_OS_VERSION_MIN_REQUIRED=70000 -fobjc-arc -Os -Wall ${WL_DEBUG:+-DWL_DEBUG=1} -c $f -o .theos/obj/$a-$(basename $(dirname $f))-$(basename $f .m).o
	done
	$cc -target $a-apple-watchos7.0 -isysroot "$lib" $ld -dynamiclib -framework Foundation -weak_framework NaturalLanguage -weak_framework CoreText -weak_framework CoreGraphics \
		-install_name @executable_path/Frameworks/$out .theos/obj/$a-*.o -o .theos/obj/$a.dylib
done
$lipo -create .theos/obj/arm64_32.dylib .theos/obj/arm64.dylib -output $out
$sign $out
echo "==> $(pwd)/$out"
