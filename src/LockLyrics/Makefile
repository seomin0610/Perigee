TARGET := iphone:clang:27.2:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TidalLockLyrics
TidalLockLyrics_FILES = Tweak.m Art.m Settings.m
TidalLockLyrics_CFLAGS = -fobjc-arc -Wall -Wno-unknown-attributes
TidalLockLyrics_CFLAGS += -F$(SYSROOT)/System/Library/SubFrameworks
TidalLockLyrics_CFLAGS += -D__IPHONE_OS_VERSION_MIN_REQUIRED=150000
TidalLockLyrics_FRAMEWORKS = UIKit MediaPlayer QuartzCore AVFoundation CoreMedia CoreGraphics CoreImage CoreVideo
TidalLockLyrics_USE_MODULES = 0

include $(THEOS_MAKE_PATH)/tweak.mk
