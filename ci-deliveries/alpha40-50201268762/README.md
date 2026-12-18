# 季伯分屏 · 0.2.0-alpha2

## 本轮：分屏引擎重写（自己造 scene，不再借前台 App 的窗口）
- 结论先摆明：0.1.x 的实现不可能工作。它做的是 `SBApplicationController → app.mainScene.hostManager → enableHostingForRequester:`，即"借"目标应用**已经存在**的那个窗口再挂一个宿主。iPhone 上一次只有一个前台 App，后台应用的 scene 会被系统断开，所以要么 `mainScene` 为空，要么挂出来的宿主视图是空的；`FBSceneHostWrapperView` 也只接受系统自己注册的宿主。
- 0.2.0 改成按系统内部真正的做法：**给目标应用新造一个 scene，再把它的 `presentationView` 放进我们的面板**。调用链参考开源实现 FrontBoardAppLauncher（LiveContainer 的 MultitaskSupport 即基于它）：
  `launchApplicationWithIdentifier:suspended:` → `RBSProcessHandle` → `FBProcessManager registerProcessForAuditToken:` → `FBSMutableSceneDefinition`（`FBSSceneIdentity` / `FBSSceneClientIdentity` / `UIApplicationSceneSpecification`）→ `UIMutableApplicationSceneSettings`（frame / foreground / level）→ `FBSceneManager createSceneWithDefinition:initialParameters:` → `scene.uiPresentationManager createPresenterWithIdentifier:` → `activate` → `presentationView`。
- 面板尺寸变化时直接把新 frame 下发给 scene（`updateSettings:withTransitionContext:`），应用按面板真实大小重排，不再用 `transform` 整体缩放画面。
- SpringBoard 侧 dylib 补齐了 `com.apple.frontboard.launchapplications`、`com.apple.runningboard.*`、`com.apple.backboard.client`、`QuartzCore.displayable-context`、`platform-application` 等权限，否则系统会拒绝创建别的应用的 scene。
- 已知限制（与开源实现一致，必须真机确认）：单场景应用适配差；窗口在上层时键盘位置可能偏；关闭时要 `destroyScene` 并把我们自己拉起的进程 SIGTERM。本轮全部未实机验证。
- 设置页（真机已给出准确原因）：binary-free 的 bundle 在设备上直接报「未能载入软件包…因为未能找到其可执行文件的位置」。所以 0.2.0-alpha2 起设置包重新带上自己的可执行文件 `JBSplitPrefs`，用 ldid + entitlements 签名（季伯归类同款），不再用 macOS codesign，也不硬链 `Preferences.framework`。
- 图标换成作者提供的矢量稿里带「季伯 / 分屏」四字的那张，29/58/87 由 1024 图的圆角版分别下采样，不再从 87px 二次缩。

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
