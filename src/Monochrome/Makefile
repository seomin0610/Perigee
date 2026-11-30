TARGET := iphone:clang:27.2:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TidalMonochrome
TidalMonochrome_FILES = Tweak.m
TidalMonochrome_CFLAGS = -fobjc-arc -Wall -Wno-unknown-attributes
TidalMonochrome_CFLAGS += -F$(SYSROOT)/System/Library/SubFrameworks
TidalMonochrome_CFLAGS += -D__IPHONE_OS_VERSION_MIN_REQUIRED=150000
TidalMonochrome_FRAMEWORKS = Foundation UIKit
TidalMonochrome_USE_MODULES = 0

include $(THEOS_MAKE_PATH)/tweak.mk
