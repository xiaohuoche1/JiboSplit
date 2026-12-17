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

# ---- 设置页：真正的 PreferenceBundle 可执行文件 ----
# 真机报错已经明确到"未能找到其可执行文件的位置"，所以设置包必须有自己的 Mach-O。
# 做法：仍按 tweak 编译（签名走 ldid + entitlements，和季伯归类同一套），
# 但在 staging 之后把 JBSplitPrefs.dylib 搬进 bundle、改名成 JBSplitPrefs，
# 并删掉注入用副本 —— 设置包里就只有可执行文件，不再注入 Preferences。
TWEAK_NAME += JBSplitPrefs
JBSplitPrefs_FILES = Prefs/Prefs.m
JBSplitPrefs_FRAMEWORKS = Foundation UIKit
JBSplitPrefs_CFLAGS = -fobjc-arc -fobjc-exceptions -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations
JBSplitPrefs_LDFLAGS = -undefined dynamic_lookup
JBSplitPrefs_CODESIGN_FLAGS = -SPrefs/JBSplitPrefs.entitlements

ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
JiboSplit_LIBRARIES += roothide
else ifneq ($(THEOS_PACKAGE_SCHEME),rootless)
$(error Select rootless or roothide)
endif
include $(THEOS_MAKE_PATH)/tweak.mk

after-stage::
	@prefix="$(THEOS_STAGING_DIR)$(THEOS_PACKAGE_INSTALL_PREFIX)"; \
	dylib="$$prefix/Library/MobileSubstrate/DynamicLibraries/JBSplitPrefs.dylib"; \
	bundle="$$prefix/Library/PreferenceBundles/JBSplitPrefs.bundle"; \
	if [ -f "$$dylib" ]; then mkdir -p "$$bundle"; mv "$$dylib" "$$bundle/JBSplitPrefs"; fi; \
	rm -f "$$prefix/Library/MobileSubstrate/DynamicLibraries/JBSplitPrefs.plist"; \
	ls -l "$$bundle" || true
