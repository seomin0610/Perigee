TARGET := iphone:clang:27.2:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TidalOffline
TidalOffline_FILES = Tweak.m
TidalOffline_CFLAGS = -fobjc-arc -Wall -Wno-unknown-attributes
TidalOffline_CFLAGS += -F$(SYSROOT)/System/Library/SubFrameworks
TidalOffline_CFLAGS += -D__IPHONE_OS_VERSION_MIN_REQUIRED=150000
TidalOffline_FRAMEWORKS = UIKit AVFoundation CoreMedia BackgroundTasks
TidalOffline_LIBRARIES = sqlite3
TidalOffline_USE_MODULES = 0

include $(THEOS_MAKE_PATH)/tweak.mk
