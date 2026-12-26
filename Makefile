TARGET := iphone:clang:latest:15.0
ARCHS := arm64 arm64e
TWEAK_NAME := WCCapture

WCCapture_FILES := WCCapture.m
WCCapture_CFLAGS := -fobjc-arc
WCCapture_FRAMEWORKS := Foundation UIKit Security
WCCapture_LDFLAGS := -lz

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/tweak.mk
