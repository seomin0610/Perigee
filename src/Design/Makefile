TARGET := iphone:clang:27.2:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TidalDesign
TidalDesign_FILES = Tweak.m
TidalDesign_CFLAGS = -fobjc-arc -Wall -Wno-unknown-attributes
TidalDesign_CFLAGS += -Wno-unguarded-availability-new
TidalDesign_CFLAGS += -F$(SYSROOT)/System/Library/SubFrameworks
TidalDesign_CFLAGS += -D__IPHONE_OS_VERSION_MIN_REQUIRED=150000
ifdef TT_BUILD
TidalDesign_CFLAGS += -DTT_BUILD='@"$(TT_BUILD)"'
endif
TidalDesign_FRAMEWORKS = UIKit QuartzCore CoreGraphics AVFoundation CoreMedia CoreVideo MediaPlayer
TidalDesign_USE_MODULES = 0

include $(THEOS_MAKE_PATH)/tweak.mk
