TARGET := iphone:clang:27.2:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TidalHeadphoneEQ
TidalHeadphoneEQ_FILES = Tweak.m DSP.c
TidalHeadphoneEQ_CFLAGS = -fobjc-arc -Wall -Wno-unknown-attributes
TidalHeadphoneEQ_CFLAGS += -F$(SYSROOT)/System/Library/SubFrameworks
TidalHeadphoneEQ_CFLAGS += -D__IPHONE_OS_VERSION_MIN_REQUIRED=150000
TidalHeadphoneEQ_LDFLAGS = -Wl,-sectcreate,__TEXT,__autoeq,models.json
TidalHeadphoneEQ_FRAMEWORKS = Foundation AVFoundation UIKit UniformTypeIdentifiers
TidalHeadphoneEQ_USE_MODULES = 0

include $(THEOS_MAKE_PATH)/tweak.mk
