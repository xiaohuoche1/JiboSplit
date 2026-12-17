from pathlib import Path
import base64, hashlib, plistlib, shutil, subprocess
p=Path(__file__).resolve().parent

# Debian sorts pre-releases with '~'; downloadable filenames use '-'.
DEBIAN_VERSION='0.1.0~alpha4'
FILE_VERSION='0.1.0-alpha4'
BUNDLE_VERSION='4'
PREFS_CLASS='JBSplitPrefsController'
PLISTS={}

BUNDLE_DIR='layout/Library/PreferenceBundles/JBSplitPrefs.bundle'

def generate_icons():
    # User-selected artwork; preserve the full square composition at all scales.
    resources=p/BUNDLE_DIR; resources.mkdir(parents=True,exist_ok=True)
    icon=base64.b64decode((p/'Assets/SettingsIcon87.b64').read_text(),validate=False)
    assert hashlib.sha256(icon).hexdigest()=='67384e330e0f63d2427957be49bfa096cb2434686430dca6e1230bb3cd6e8119'
    source=resources/'JBSplitIcon-v2@3x.png'; source.write_bytes(icon)
    for size,name in [(29,'JBSplitIcon-v2.png'),(58,'JBSplitIcon-v2@2x.png')]:
        target=resources/name
        if shutil.which('sips'):
            subprocess.run(['sips','-z',str(size),str(size),str(source),'--out',str(target)],check=True,stdout=subprocess.DEVNULL)
        else:
            from PIL import Image
            Image.open(source).convert('RGB').resize((size,size),Image.Resampling.LANCZOS).save(target)
    # PreferenceLoader may resolve icons from the entry's source directory,
    # whereas Preferences/organizers may use the target bundle. Supply BOTH,
    # under a fresh unique basename so an old Icon.png cache cannot win.
    entrydir=p/'layout/Library/PreferenceLoader/Preferences'
    entrydir.mkdir(parents=True,exist_ok=True)
    for name in ['JBSplitIcon-v2.png','JBSplitIcon-v2@2x.png','JBSplitIcon-v2@3x.png']:
        shutil.copyfile(resources/name,entrydir/name)

# Importing metadata is deliberately side-effect free and needs no Pillow/SDK.
def add_plist(path, data):
    PLISTS[path]=data

# Injection filters: SpringBoard runtime and the Preferences page dylib.
add_plist('layout/Library/MobileSubstrate/DynamicLibraries/JiboSplit.plist',
          {'Filter':{'Bundles':['com.apple.springboard']}})
add_plist('layout/Library/MobileSubstrate/DynamicLibraries/JBSplitPrefs.plist',
          {'Filter':{'Bundles':['com.apple.Preferences']}})

# The bundle carries NO executable on purpose: Preferences finds NSPrincipalClass
# in the injected JBSplitPrefs.dylib, so nothing inside the bundle has to dlopen.
add_plist(BUNDLE_DIR+'/Info.plist',{
    'CFBundleDevelopmentRegion':'zh_CN',
    'CFBundleDisplayName':'季伯分屏',
    'CFBundleIdentifier':'com.jiboteng.split.prefs',
    'CFBundleInfoDictionaryVersion':'6.0',
    'CFBundleName':'季伯分屏',
    'CFBundlePackageType':'BNDL',
    'CFBundleShortVersionString':'0.1.0',
    'CFBundleSignature':'????',
    'CFBundleVersion':BUNDLE_VERSION,
    'NSPrincipalClass':PREFS_CLASS})
base={'defaults':'com.jiboteng.split','PostNotification':'com.jiboteng.split/preferences'}
add_plist(BUNDLE_DIR+'/Root.plist',{'title':'季伯分屏','items':[
    {'cell':'PSGroupCell','footerText':'实验工程：编译与包校验状态请查看对应构建日志；未验证任何 iOS 版本上的真实双应用显示、触摸、键盘和恢复。不是可用发行版。双模式布局测试不能证明系统兼容。'},
    dict(base,cell='PSSwitchCell',label='启用（默认关闭）',key='Enabled',default=False),
    dict(base,cell='PSSwitchCell',label='我了解未实机验证的风险',key='ExperimentalConsent',default=False),
    {'cell':'PSGroupCell','footerText':'仅在可恢复的测试设备使用。两项均开启且解锁后出现“分屏”按钮。工程版手填两个不同应用 Bundle ID；先分别正常打开应用。私有接口不匹配直接拒绝，不提供截图替代。'},
    {'cell':'PSStaticTextCell','label':'模式','default':'上下分屏 / 悬浮小窗'},
    {'cell':'PSStaticTextCell','label':'目标系统（非已验证）','default':'15.0–17.3.1'},
    {'cell':'PSGroupCell','footerText':'锁屏、旋转、关闭或禁用触发恢复尝试；私有接口异常可能仍需注销。Rootless 与 RootHide 只解决打包路径，不代表所有系统具备注入环境。'},
    {'cell':'PSGroupCell','label':'支持与交流','footerText':'赞助完全自愿，不影响功能。QQ群：934601686；未安装 QQ 时会尝试打开 QQ 群网页。'},
    {'cell':'PSButtonCell','label':'赞助一下（喝杯饮料）','action':'showSponsor'},
    {'cell':'PSButtonCell','label':'加入 QQ 群（934601686）','action':'joinQQGroup'}]})
add_plist('layout/Library/PreferenceLoader/Preferences/JiboSplit.plist',{'entry':{
    'bundle':'JBSplitPrefs','cell':'PSLinkCell','detail':PREFS_CLASS,
    'isController':True,'label':'季伯分屏','icon':'JBSplitIcon-v2.png'}})
CONTROL=f'''Package: com.jiboteng.split
Name: 季伯分屏
Version: {DEBIAN_VERSION}
Architecture: iphoneos-arm64
Description: Experimental split/floating source prototype. NOT device verified.
Maintainer: 季伯腾
Author: 季伯腾
Section: Tweaks
Depends: mobilesubstrate, preferenceloader, firmware (>= 15.0), firmware (<= 17.3.1)
'''

def generate():
    generate_icons()
    for path,data in PLISTS.items():
        f=p/path; f.parent.mkdir(parents=True,exist_ok=True)
        f.write_bytes(plistlib.dumps(data,fmt=plistlib.FMT_XML,sort_keys=False))
    (p/'control').write_text(CONTROL)
    (p/'dist').mkdir(exist_ok=True)
    print('Generated alpha4 metadata and icons; no packages installed.')

if __name__=='__main__': generate()
