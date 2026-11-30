TARGET := iphone:clang:27.2:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TidalQuickSeek
TidalQuickSeek_FILES = Tweak.m
TidalQuickSeek_CFLAGS = -fobjc-arc -Wall -Wno-unknown-attributes
TidalQuickSeek_CFLAGS += -F$(SYSROOT)/System/Library/SubFrameworks
TidalQuickSeek_CFLAGS += -D__IPHONE_OS_VERSION_MIN_REQUIRED=150000
TidalQuickSeek_FRAMEWORKS = Foundation AVFoundation CoreMedia AudioToolbox MediaPlayer
TidalQuickSeek_USE_MODULES = 0

include $(THEOS_MAKE_PATH)/tweak.mk
