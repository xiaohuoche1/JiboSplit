TARGET = iphone:clang:latest:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless
INSTALL_TARGET_PROCESSES = SpringBoard
ifeq ($(THEOS_PACKAGE_DEBUG),0)
FINALPACKAGE = 1
DEBUG = 0
endif
include $(THEOS)/makefiles/common.mk

# ---- SpringBoard 侧：分屏/悬浮窗实验运行时 ----
TWEAK_NAME = JiboSplit
JiboSplit_FILES = Sources/JBSEntry.m Sources/JBSController.m Sources/JBSHostedApp.m
JiboSplit_FRAMEWORKS = Foundation UIKit CoreFoundation QuartzCore
JiboSplit_CFLAGS = -fobjc-arc -fobjc-arc-exceptions -fobjc-exceptions -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations
JiboSplit_CODESIGN_FLAGS = -SSources/JiboSplit.entitlements

# ---- 设置页：注入 com.apple.Preferences 的 dylib ----
# 设置面板不再编译成 bundle 可执行文件：JBSplitPrefs.bundle 只放 Info.plist /
# Root.plist / 图标（由 generate_metadata.py 生成，见 layout/）。页面类由这个
# dylib 提供，和本机已验证可打开的季伯状态栏 1.0.34+ 完全同构，Preferences 无需
# 在设置进程里 dlopen 任何第三方二进制。
TWEAK_NAME += JBSplitPrefs
JBSplitPrefs_FILES = Prefs/Prefs.m
JBSplitPrefs_FRAMEWORKS = Foundation UIKit
JBSplitPrefs_CFLAGS = -fobjc-arc -fobjc-exceptions -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations
JBSplitPrefs_LDFLAGS = -undefined dynamic_lookup -Wl,-install_name,JBSplitPrefs.dylib
JBSplitPrefs_CODESIGN_FLAGS = -SPrefs/JBSplitPrefs.entitlements

ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
JiboSplit_LIBRARIES += roothide
else ifneq ($(THEOS_PACKAGE_SCHEME),rootless)
$(error Select rootless or roothide)
endif
include $(THEOS_MAKE_PATH)/tweak.mk
