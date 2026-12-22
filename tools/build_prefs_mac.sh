#!/bin/bash
# 在 macOS runner 上用 Xcode 原生工具链编译 PreferenceBundle 主可执行文件。
# 为什么必须在这边编：Preferences 进程只接受 arm64e，而 Linux 的 ld64-609 产出的
# chained fixups 指针格式是 DYLD_CHAINED_PTR_ARM64E(1)，真机 dyld 按 ARM64E_USERLAND24(12)
# 解码，类数据里的指针被截成 32 位，readClass 直接 SIGBUS（Preferences 崩溃日志 0x105）。
# Xcode 的 ld 默认就出 USERLAND24，与季伯状态栏 1.0.48 的 bundle 一致。
set -euo pipefail
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
mkdir -p out
for arch in arm64 arm64e; do
  clang -target "$arch-apple-ios15.0" -isysroot "$SDK" -Os -fobjc-arc -fblocks -Wall -Isrc \
        -c src/prefs/JBRootListController.m -o "out/prefs-$arch.o"
  clang -target "$arch-apple-ios15.0" -isysroot "$SDK" -dynamiclib \
        -install_name @rpath/JiboSplit -undefined dynamic_lookup \
        "out/prefs-$arch.o" -framework UIKit -framework Foundation -o "out/JiboSplit-$arch"
  ldid -S "out/JiboSplit-$arch"
done
lipo -create out/JiboSplit-arm64 out/JiboSplit-arm64e -output out/JiboSplit
ldid -S out/JiboSplit
lipo -info out/JiboSplit
otool -l out/JiboSplit | grep -A2 LC_BUILD_VERSION | head -6
