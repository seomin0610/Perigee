TARGET := iphone:clang:27.2:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = PerigeeLyrics
PerigeeLyrics_FILES = $(wildcard src/*.m) $(wildcard src/*.mm) src/RLHangul.c src/RLDuet.c
PerigeeLyrics_CFLAGS = -fobjc-arc -Wall -Wno-unknown-attributes
PerigeeLyrics_CFLAGS += -F$(SYSROOT)/System/Library/SubFrameworks
PerigeeLyrics_CFLAGS += -D__IPHONE_OS_VERSION_MIN_REQUIRED=150000
PerigeeLyrics_CCFLAGS = -std=c++17
PerigeeLyrics_LDFLAGS = -Wl,-current_version,1.0.0 -lc++ -Wl,-sectcreate,__TEXT,__rlspk,RLSpeaker.mlmodel
PerigeeLyrics_FRAMEWORKS = UIKit MediaPlayer QuartzCore CoreGraphics CoreText Metal AVFoundation AudioToolbox CoreMedia CoreML NaturalLanguage UniformTypeIdentifiers WatchConnectivity
PerigeeLyrics_LIBRARIES = sqlite3
PerigeeLyrics_USE_MODULES = 0

include $(THEOS_MAKE_PATH)/tweak.mk
