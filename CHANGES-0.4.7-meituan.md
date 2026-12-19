# 0.4.7 + 美团众包修复 — 改动说明

基线：0.4.7（不是 0.4.8）。本次只在 0.4.7 上修美团众包，其他一律不动。

## 为什么 0.4.8 会「打开就注销 / 分屏也注销」

根因只有一个：`Sources/JBSController.m` 的 `launchNativeApp:` 里，对**别的应用的
system scene** 反复调用 `updateSettingsWithBlock:`。

`updateSettingsWithBlock:` 是跨进程修改系统场景，不是自己的窗口。改一模没事，
连着改很多次、或者在场景还没初始化完的时候改，系统就判定为非法场景操作，
直接把 SpringBoard 带走 —— 表现出来就是注销。

0.4.8 在这个函数里做了两件坏事：

| 项 | 0.4.7 | 0.4.8 |
|---|---|---|
| 重试轮次 | 4（0.45 / 0.9 / 1.5 / 2.4 秒） | 8 |
| 早期救援起点 | 4 秒 | 1.8 秒 |

8 轮 + 更早动手 = 单位时间内跨进程改 scene 的次数翻了几倍，必炸。
分屏也注销是同一机制叠加：1.8 秒时私有 scene 还在初始化，frame 下发打在初始化窗口里。

## 本次改动的三个文件

### 1. Sources/JBSFavorites.m — 美团种子名单

新增静态函数 `JBSIsSeededNativeOnly()`，只认一个完整 bundle id：

```objc
if ([bundleID isEqualToString:@"com.meituan.banma.crowdsource"]) return YES;
```

`JBSIsNativeOnly()` 变成三段判定：

```
1. 用户记录（NativeOnlyApps）命中 → YES
2. NativeSeedsMuted 已置位 → 跳过种子，返回 NO
3. 否则查种子名单
```

**为什么用完整 bundle id 而不是前缀**：0.4.6 原版用 `com.meituan.` 前缀，
把美团旗下所有应用（外卖、买菜、骑车、众包）一并挡在窗口外，这是「调不出来」的元凶之一。
这里只要众包一个。

**为什么不是黑名单**：`JBSClearAllCompatibilityRecords()` 会同时写
`NativeSeedsMuted = YES`，用户点设置页「清空兼容性记录」之后，美团重新被放回
私有 scene 尝试。种子只影响「还没被记录过」的第一次默认值。

### 2. Sources/JBSController.m — 两道防注销闸门

`launchNativeApp:` 里原来是四轮无条件重试：

```objc
NSArray<NSNumber *> *delays=@[@0.45,@0.9,@1.5,@2.4];
```

现在加两个 `__block` 变量：

```objc
__block BOOL frameApplied = NO;    // 成功改过一次 → 之后全部 return
__block NSInteger attempts = 0;    // 没成功也最多碰 2 次
```

循环体内：

```objc
if (frameApplied) return;                 // 已成功，绝不再动它
id scene=[s findSystemSceneForBundle:app];
if (!scene) return;                       // 还没起来，不算一次尝试
if (attempts >= 2) return;                // 试满，不再碰系统 scene
attempts += 1;
BOOL ok=[s applyFrame:target toScene:scene];
if (ok) frameApplied = YES;
```

跨进程改系统 scene 的次数从此硬性封顶：成功就是 1 次，失败最多 2 次。
这是这版和 0.4.8 最重要的差别 —— 就算缩放不成功，也不会把桌面带崩。

### 3. Prefs/Prefs.m — 设置页同步

- `clearCompat` 里除了清 `NativeOnlyApps` / `RiskyApps`，再写一个
  `NativeSeedsMuted = YES`，否则清空后美团仍被种子跳过，用户会觉得按钮没用。
- 使用说明第 6 条改掉「微信、美团众包只支持切换模式」的旧说法，
  换成「默认先尝试放进窗口；接不上会问一次，可改用系统原生窗格」。

## 测试侧的两处调整

- `Tests/verify_deb.py`：`CFBundleVersion` 断言从 `'18'` 改成 `'19'`（0.4.7 是 19）。
- `Tests/run.sh`：CFLAGS 加 `-Wno-newline-eof`。文件末尾换行经 GitHub API
  保存时可能被吞掉，不该因此把 `-Werror` 变成构建失败。

## 与 0.4.7 的差异确认

除上述文件外，以下与 0.4.7 逐字节相同（`cmp` 全过）：

```
Sources/JBS.h  Sources/JBSEntry.m  Sources/JBSAppPicker.m  Sources/JBSAppPicker.h
Sources/JBSNotice.m  Sources/JBSNotice.h  Sources/JBSSceneGate.m
Sources/JBSSheet.m  Sources/JBSSheet.h  Sources/JiboSplit.entitlements
Core/JBSLayout.h  Core/JBSSession.h  Prefs/PSListController.h
Prefs/JBSplitPrefs.entitlements  Makefile  generate_metadata.py
Tests/test_core.c  Tests/test_cleanup.c  Tests/test_deployment.py
```

**微信完全没有被单独处理**：它不查种子，走的是记录路径 —— 第一次放进窗口失败后
弹一次询问，用户选「改用系统原生窗格」才记下来。这和 0.4.7 行为一致。

## 版本

```
DEBIAN_VERSION = 0.4.7
FILE_VERSION   = 0.4.7
BUNDLE_VERSION = 19
```

## 怎么编译

```sh
python3 generate_metadata.py     # 出 control / plist / 图标
make clean
make package THEOS_PACKAGE_SCHEME=rootless THEOS_PACKAGE_DEBUG=0
python3 Tests/repack_deb.py rootless
make clean
make package THEOS_PACKAGE_SCHEME=roothide THEOS_PACKAGE_DEBUG=0
python3 Tests/repack_deb.py roothide
```

## 已验证 / 未验证

已验证（CI run 50476925744 全绿）：
- 2353034 项几何/会话断言，普通 + UBSan 双跑
- 717 项清理断言，普通 + UBSan 双跑
- 36 项部署目标解析、95 项源码/元数据契约
- 双包结构、arm64/arm64e 双切片、部署目标 15.0.0
- 种子字符串确实在产物 dylib 里

未验证：
- 没装机、没注入、没实机跑
- 美团众包系统窗格缩放的实际视觉效果没人看过
- 注销是否真的彻底消失需要实机确认
- 关一次再开、旋转、键盘这些依赖真机的行为同样未测