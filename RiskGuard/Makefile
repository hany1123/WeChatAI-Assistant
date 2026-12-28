ARCHS = arm64
TARGET := iphone:clang:latest:13.0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = WARiskGuard
WARiskGuard_FILES = $(wildcard src/*.m)
WARiskGuard_FRAMEWORKS = UIKit Foundation
WARiskGuard_CFLAGS = -fobjc-arc \
                     -Wno-deprecated-declarations -Wno-unused-variable \
                     -Wno-unused-function -Wno-unused-const-variable
WARiskGuard_LDFLAGS = -Wl,-undefined,dynamic_lookup -Wl,-install_name,@rpath/WARiskGuard.dylib

include $(THEOS_MAKE_PATH)/tweak.mk
