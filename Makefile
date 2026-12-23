TARGET := iphone:clang:16.5:15.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME := JiboSplit
JiboSplit_FILES := $(wildcard src/grace/*.m) src/JiboPanel.m
JiboSplit_CFLAGS := -fobjc-arc -Isrc -Isrc/grace -Wno-unused-variable -Wno-unused-but-set-variable \
  -Wno-unused-but-set-global -Wno-unused-function -Wno-unused-parameter -Wno-arc-retain-cycles \
  -Wno-error=arc-performSelector-leaks -Wno-error=deprecated-declarations -Wno-error=incompatible-pointer-types \
  -Wno-error=implicit-function-declaration -Wno-error=nontrivial-memaccess -Wno-error=unused-result \
  -Wno-error=unknown-warning-option -Wno-unknown-warning-option
JiboSplit_LDFLAGS := -Wl,-x
JiboSplit_FRAMEWORKS := UIKit QuartzCore CoreGraphics CoreImage IOSurface

TWEAK_NAME += JiboSplitProbe
JiboSplitProbe_FILES := src/JBProbe.m
JiboSplitProbe_CFLAGS := -fobjc-arc
JiboSplitProbe_FRAMEWORKS := UIKit Foundation

include $(THEOS_MAKE_PATH)/tweak.mk

before-package::
	@if [ -d layout/Library/PreferenceBundles/JiboSplit.bundle ]; then \
	  bash tools/build_prefs.sh; \
	  mkdir -p $(THEOS_STAGING_DIR)/Library/PreferenceBundles/JiboSplit.bundle; \
	  cp -f .build-prefs/JiboSplit $(THEOS_STAGING_DIR)/Library/PreferenceBundles/JiboSplit.bundle/JiboSplit; \
	  chmod 755 $(THEOS_STAGING_DIR)/Library/PreferenceBundles/JiboSplit.bundle/JiboSplit; \
	  $(TARGET_CODESIGN) -S $(THEOS_STAGING_DIR)/Library/PreferenceBundles/JiboSplit.bundle/JiboSplit; \
	fi
	[ -f tools/objc_isa.py ] && python3 tools/objc_isa.py $(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/JiboSplit.dylib || true
	[ -f tools/pac.py ] && python3 tools/pac.py $(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/JiboSplit.dylib || true
	$(TARGET_CODESIGN) -S $(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/JiboSplit.dylib
	$(TARGET_CODESIGN) -S $(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/JiboSplitProbe.dylib
	@# 0.7.23：同一份 dylib 同时铺到隐根/无根两种注入目录，dpkg 装到哪个根都能被扫到，
	@# 不再依赖安装脚本「事后补一份」（脚本补的时候经常补到了加载器不看的根）。
	@for d in usr/lib/TweakInject Library/TweakInject; do \
	  mkdir -p "$(THEOS_STAGING_DIR)/$$d"; \
	  cp -f $(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/JiboSplit.dylib "$(THEOS_STAGING_DIR)/$$d/" 2>/dev/null; \
	  cp -f $(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/JiboSplit.plist "$(THEOS_STAGING_DIR)/$$d/" 2>/dev/null; \
	  chmod 755 "$(THEOS_STAGING_DIR)/$$d/JiboSplit.dylib" 2>/dev/null; \
	  chmod 644 "$(THEOS_STAGING_DIR)/$$d/JiboSplit.plist" 2>/dev/null; \
	done
