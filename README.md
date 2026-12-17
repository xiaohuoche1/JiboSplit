# 季伯分屏 · 0.1.0-alpha1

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

构建前执行普通 C11 与 UBSan 回归（含失败清理所有权、停止重试和阻止会话覆盖），另运行部署版本/平台负样本检查；构建后用 Apple codesign 严格验证 arm64 / arm64e、逐加载命令精确解析的 15.0 deployment target、包路径、root:root 所有权、默认关闭的开关、SpringBoard 注入过滤。重打包不改动态库字节。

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
