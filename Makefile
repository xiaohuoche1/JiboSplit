TARGET = iphone:clang:latest:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless
INSTALL_TARGET_PROCESSES = SpringBoard
ifeq ($(THEOS_PACKAGE_DEBUG),0)
FINALPACKAGE = 1
DEBUG = 0
endif
ifneq ($(shell command -v xcrun 2>/dev/null),)
TARGET_CODESIGN = /usr/bin/codesign
TARGET_CODESIGN_FLAGS = --force --sign - --timestamp=none --identifier com.jiboteng.split
endif
include $(THEOS)/makefiles/common.mk
TWEAK_NAME = JiboSplit
JiboSplit_FILES = Sources/JBSEntry.m Sources/JBSController.m Sources/JBSHostedApp.m
JiboSplit_FRAMEWORKS = Foundation UIKit CoreFoundation QuartzCore
JiboSplit_CFLAGS = -fobjc-arc -fobjc-arc-exceptions -fobjc-exceptions -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations
BUNDLE_NAME = JBSplitPrefs
JBSplitPrefs_FILES = Prefs/Prefs.m
JBSplitPrefs_RESOURCE_DIRS = Prefs/Resources
JBSplitPrefs_INSTALL_PATH = /Library/PreferenceBundles
JBSplitPrefs_FRAMEWORKS = Foundation UIKit Preferences
# Link only against a declaration stub; the real framework is system-provided.
JBSplitPrefs_LDFLAGS = -F$(THEOS_PROJECT_DIR)/FrameworkStubs
JBSplitPrefs_CFLAGS = -fobjc-arc -fobjc-exceptions -Wall -Wextra -Wno-unused-parameter
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
JiboSplit_LIBRARIES += roothide
JBSplitPrefs_LIBRARIES += roothide
else ifneq ($(THEOS_PACKAGE_SCHEME),rootless)
$(error Select rootless or roothide)
endif
include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/bundle.mk
