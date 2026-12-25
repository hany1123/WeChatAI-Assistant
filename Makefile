ARCHS = arm64
TARGET := iphone:clang:latest:13.0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = WeChatAI
WeChatAI_FILES = $(wildcard src/*.m)
WeChatAI_FRAMEWORKS = UIKit Foundation
WeChatAI_CFLAGS = -fobjc-arc \
                  -Wno-deprecated-declarations -Wno-unused-variable \
                  -Wno-unused-function -Wno-unused-const-variable
WeChatAI_LDFLAGS = -Wl,-undefined,dynamic_lookup -Wl,-install_name,@rpath/WeChatAI.dylib

include $(THEOS_MAKE_PATH)/tweak.mk
