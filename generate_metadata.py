from pathlib import Path
import plistlib
p=Path(__file__).resolve().parent

def write(path, data):
    f=p/path; f.parent.mkdir(parents=True,exist_ok=True)
    f.write_bytes(plistlib.dumps(data,fmt=plistlib.FMT_XML,sort_keys=False))

write('JiboSplit.plist',{'Filter':{'Bundles':['com.apple.springboard']}})
write('Prefs/Resources/Info.plist',{
    'CFBundleIdentifier':'com.jiboteng.split.prefs','CFBundleName':'JBSplitPrefs',
    'CFBundleExecutable':'JBSplitPrefs','CFBundlePackageType':'BNDL',
    'CFBundleShortVersionString':'0.1.0','CFBundleVersion':'1',
    'NSPrincipalClass':'JBSplitPrefsController'})
base={'defaults':'com.jiboteng.split','PostNotification':'com.jiboteng.split/preferences'}
write('Prefs/Resources/Root.plist',{'title':'季伯分屏 · 工程原型','items':[
    {'cell':'PSGroupCell','footerText':'实验工程：编译与包校验状态请查看对应构建日志；未验证任何 iOS 版本上的真实双应用显示、触摸、键盘和恢复。不是可用发行版。双模式布局测试不能证明系统兼容。'},
    dict(base,cell='PSSwitchCell',label='启用（默认关闭）',key='Enabled',default=False),
    dict(base,cell='PSSwitchCell',label='我了解未实机验证的风险',key='ExperimentalConsent',default=False),
    {'cell':'PSGroupCell','footerText':'仅在可恢复的测试设备使用。两项均开启且解锁后出现“分屏”按钮。工程版手填两个不同应用 Bundle ID；先分别正常打开应用。私有接口不匹配直接拒绝，不提供截图替代。'},
    {'cell':'PSStaticTextCell','label':'模式','default':'上下分屏 / 悬浮小窗'},
    {'cell':'PSStaticTextCell','label':'目标系统（非已验证）','default':'15.0–17.3.1'},
    {'cell':'PSGroupCell','footerText':'锁屏、旋转、关闭或禁用触发恢复尝试；私有接口异常可能仍需注销。Rootless 与 RootHide 只解决打包路径，不代表所有系统具备注入环境。'}]})
write('layout/Library/PreferenceLoader/Preferences/JiboSplit.plist',{'entry':{
    'bundle':'JBSplitPrefs','cell':'PSLinkCell','detail':'JBSplitPrefsController',
    'isController':True,'label':'季伯分屏 · 工程原型'}})
(p/'control').write_text('''Package: com.jiboteng.split
Name: 季伯分屏（工程原型，未验证）
Version: 0.1.0~alpha1
Architecture: iphoneos-arm64
Description: Experimental split/floating source prototype. NOT device verified.
Maintainer: 季伯腾
Author: 季伯腾
Section: Tweaks
Depends: mobilesubstrate, preferenceloader, firmware (>= 15.0), firmware (<= 17.3.1)
''')
print('Generated package metadata and four plists. No packages built.')
