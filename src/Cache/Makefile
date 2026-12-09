TARGET := iphone:clang:27.2:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TidalCache
TidalCache_FILES = Tweak.m
TidalCache_CFLAGS = -fobjc-arc -Wall -Wno-unknown-attributes
TidalCache_CFLAGS += -F$(SYSROOT)/System/Library/SubFrameworks
TidalCache_CFLAGS += -D__IPHONE_OS_VERSION_MIN_REQUIRED=150000
TidalCache_FRAMEWORKS = Foundation
TidalCache_USE_MODULES = 0

include $(THEOS_MAKE_PATH)/tweak.mk
