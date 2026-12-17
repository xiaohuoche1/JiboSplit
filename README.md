# 季伯分屏 · 0.1.0-alpha4

## 本轮：设置包不再带可执行文件，页面类改由注入 Preferences 的 dylib 提供
- 现场现象：alpha2、alpha3 装上都一样，设置里点进「季伯分屏」立即显示 `There was an error loading the preference bundle for 季伯分屏: (null)`，页面代码一次都没执行过。
- alpha3 只处理了「依赖缺失」（去掉硬链的私有 `Preferences.framework` 和隐根包的 `libroothide`），现场证明这个判断不成立：依赖干净了，`[bundle load]` 依然失败。
- 重新对照同一台机器上**确实能打开**的季伯状态栏（1.0.34+）：它的 `PreferenceBundles/JiboBatteryIcon.bundle` 里**只有 Info.plist、Root.plist 和图标，没有任何可执行文件**；`NSPrincipalClass` 指定的页面类编译在**注入 `com.apple.Preferences` 的 dylib**里。Preferences 加载 bundle 时只是读 plist、拿类名、在已加载的镜像里找类，全程不需要在设置进程里 dlopen 一个第三方 Mach-O。
- 另一处差异：季伯归类的设置包确实有可执行文件，但它是 **ldid + entitlements**（`platform-application`、`com.apple.private.skip-library-validation`、`no-container`、`no-sandbox` 等）签名；alpha2/alpha3 的面板是 macOS `codesign` 的 ad-hoc 签名、无 entitlements。iOS 对 `dlopen` 进 Preferences 的第三方二进制有库校验，ad-hoc 无特权签名会被拒。
- alpha4 两条一起改：① 新增 `JBSplitPrefs` tweak（filter `com.apple.Preferences`）承载 `JBSplitPrefsController`，bundle 只留 plist 和图标，`Info.plist` 不再写 `CFBundleExecutable`；② 两个 dylib 都由 Theos 用 **ldid + entitlements** 签名。页面用 `[super specifiers]` + `setSpecifiers:`，不写父类 `_specifiers` ivar；bundle 路径由 `dladdr` 从 dylib 位置推导，rootless/roothide 都适用。
- 这只改设置页的加载方式，不改变分屏功能：scene 宿主、触摸、键盘、恢复仍全部未实机验证。
- 用户指定的完整“季伯 / 分屏”图案仍用独有文件名 `JBSplitIcon-v2.png` 及 @2x/@3x，在设置 bundle 和 PreferenceLoader 入口目录各放一套。
- 保留可关闭的赞助卡及 QQ 群 934601686。收款码不在公开仓库；本地完整包在封印 bundle 外另附旧版用户资源。

**实验工程，不是已验证可用的分屏插件。** 目标 iOS 15.0–17.3.1；没有任一版本的真实双应用交互验收记录。即使 GitHub Actions 构建为绿色，也仅证明源码编译、包结构和签名检查通过，不证明场景、触摸、键盘和恢复可用。

## 双模式
- 上下分屏：拖动中线，比例 25%–75%。
- 悬浮小窗：主宿主＋可移动、缩放的小窗；支持原地模式切换。
- 工程版手填两个不同 App 的 Bundle ID，先分别正常打开应用；不支持同 App 双开。
- 总开关与实验风险确认开关均默认关闭。私有接口不匹配直接拒绝，不使用截图伪装真实分屏。

## GitHub Actions
在 Actions → **JiboSplit dual experimental build** → Run workflow 手动执行。使用 macOS / Apple Xcode、固定 RootHide Theos，按原命令分别构建：

```sh
make clean package THEOS_PACKAGE_SCHEME=rootless THEOS_PACKAGE_DEBUG=0
make clean package THEOS_PACKAGE_SCHEME=roothide THEOS_PACKAGE_DEBUG=0
```

构建前执行普通 C11 与 UBSan 回归（含失败清理所有权、停止重试和阻止会话覆盖），另运行部署版本/平台负样本检查；构建后用 `lipo`/`otool`/`nm` 检查双切片 arm64+arm64e、逐加载命令精确解析的 15.0 deployment target、包路径、root:root 所有权、默认关闭的开关、两个注入过滤，并断言设置 bundle 内**不含任何 Mach-O**、面板 dylib 里确实定义了页面类且只把 `PSListController` 留作未定义符号。重打包不改动态库字节。

Artifacts 包含两份 DEB、源码 ZIP、构建日志、签名检查、工具链与源码提交记录；失败时只上传已经产生的日志或文件，不能将失败构建残留包当作验收通过。未配置自动发布 Release / 软件源，不进行设备安装或注入。

## 重要阻断
1. 候选链 `SBApplication.mainScene` → `hostManager` → `FBSceneHostWrapperView` **未在任何目标系统核实**，可能直接拒绝启动。
2. scene 创建、RunningBoard 生命周期、跨应用输入焦点与键盘未完成。应用预先打开仍不能保证同时活跃。
3. 视图缩放不等于系统级多任务适配，不保证宿主触摸坐标正确。
4. 锁屏、旋转、关闭、禁用只做尽力恢复；缺少生命周期事务，不能保证无竞态。只可用于有备份、可进入安全模式的研究设备。
5. Rootless / RootHide 只解决包与路径，不会为系统提供越狱。目标 15.0–17.3.1 不是已支持版本清单。

## 本地构建
需要 Xcode 及支持两个 scheme 的 Theos：

```sh
python3 generate_metadata.py
sh Tests/run.sh
make clean package THEOS_PACKAGE_SCHEME=rootless THEOS_PACKAGE_DEBUG=0
# 单独保存上一轮产物后，再构建：
make clean package THEOS_PACKAGE_SCHEME=roothide THEOS_PACKAGE_DEBUG=0
```

便携核心普通与 UBSan 各有 2,353,034 个断言、35,121 组几何输入、29,999 个状态步骤。数量是算法检查数，绝非兼容机型或实机测试数。云端日志是每次执行的依据，不依据 README 宣称某次已经成功。

`Preview/index.html` 若存在，仅为模拟内容网页交互原型，不加载真实 App。`Research/API.md` 记录接口来源与未验证假设。公开参考只用于理解接口，不包含复制的第三方实现。
