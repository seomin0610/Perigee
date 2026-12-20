TARGET := iphone:clang:27.2:16.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TidalCore
TidalCore_FILES = Tweak.m Audio.m FlacMP4.c FragMP4.c
TidalCore_CFLAGS = -fobjc-arc -Wall -Wno-unknown-attributes
TidalCore_CFLAGS += -F$(SYSROOT)/System/Library/SubFrameworks
TidalCore_CFLAGS += -D__IPHONE_OS_VERSION_MIN_REQUIRED=160000
ifdef TT_BUILD
TidalCore_CFLAGS += -DTT_BUILD='@"$(TT_BUILD)"'
endif
TidalCore_LDFLAGS = -Wl,-sectcreate,__TEXT,__lang,lang.plist
TidalCore_FRAMEWORKS = UIKit UniformTypeIdentifiers OSLog CoreGraphics WebKit AuthenticationServices Security AVFoundation CoreMedia MediaToolbox
TidalCore_LIBRARIES = sqlite3
TidalCore_USE_MODULES = 0

include $(THEOS_MAKE_PATH)/tweak.mk
