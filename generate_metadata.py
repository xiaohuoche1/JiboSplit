from pathlib import Path
import base64, hashlib, plistlib, shutil
p=Path(__file__).resolve().parent

# Debian sorts pre-releases with '~'; downloadable filenames use '-'.
DEBIAN_VERSION='0.2.0~alpha33'
FILE_VERSION='0.2.0-alpha33'
BUNDLE_VERSION='33'
PREFS_CLASS='JBSplitPrefsController'
PLISTS={}

BUNDLE_DIR='layout/Library/PreferenceBundles/JBSplitPrefs.bundle'
ICON='JBSplitIcon-v4'
# 29/58/87 三档都由矢量稿单独出图（不再从 87px 位图缩小），29pt 下线条才清楚。
ICONS=[('SettingsIcon-v4@3x.b64','@3x',87,'5f6f3684022a5f6d4dea95a4037a50555c97d4f2190c347e83a9a095892e4487'),
       ('SettingsIcon-v4@2x.b64','@2x',58,'5c5b8518d4ef50ddcb4aca0df593d2158386c80e187403675ac01ebc4b50b9a0'),
       ('SettingsIcon-v4.b64','',29,'e58187e44722177e07f8a9da866532d5aa08a323d2ecc3862273b8dc99673229')]
ICON_FILES=[ICON+s+'.png' for _,s,_,_ in ICONS]

def generate_icons():
    resources=p/BUNDLE_DIR; resources.mkdir(parents=True,exist_ok=True)
    for asset,suffix,size,digest in ICONS:
        data=base64.b64decode((p/'Assets'/asset).read_text(),validate=False)
        assert hashlib.sha256(data).hexdigest()==digest,asset
        assert int.from_bytes(data[16:20],'big')==size and int.from_bytes(data[20:24],'big')==size,asset
        (resources/(ICON+suffix+'.png')).write_bytes(data)
    # PreferenceLoader may resolve icons from the entry's source directory,
    # whereas Preferences/organizers may use the target bundle. Supply BOTH,
    # under a fresh unique basename so an old Icon.png cache cannot win.
    entrydir=p/'layout/Library/PreferenceLoader/Preferences'
    entrydir.mkdir(parents=True,exist_ok=True)
    for name in ICON_FILES:
        shutil.copyfile(resources/name,entrydir/name)

# Importing metadata is deliberately side-effect free and needs no Pillow/SDK.
def add_plist(path, data):
    PLISTS[path]=data

# Injection filters live as JiboSplit.plist / JBSplitPrefs.plist at the project
# root: Theos refuses to stage a tweak without one and copies it into
# Library/MobileSubstrate/DynamicLibraries itself.

# 0.2.0-alpha2：真机报错已经明确到"找不到可执行文件"，所以设置包重新带上
# 自己的可执行文件（ldid + entitlements 签名，和季伯归类同一套）。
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
    'CFBundleExecutable':'JBSplitPrefs',
    'NSPrincipalClass':PREFS_CLASS})
base={'defaults':'com.jiboteng.split','PostNotification':'com.jiboteng.split/preferences'}
add_plist(BUNDLE_DIR+'/Root.plist',{'title':'季伯分屏','items':[
    {'cell':'PSGroupCell','footerText':'实验工程：真实双应用显示、触摸与恢复都还在真机验证中。编译与包校验结果请看对应构建日志。'},
    {'cell':'PSGroupCell','label':'功能','footerText':'两项都开启并且解锁后，桌面上会出现“分屏”按钮。'},
    dict(base,cell='PSSwitchCell',label='启用（默认关闭）',key='Enabled',default=False),
    dict(base,cell='PSSwitchCell',label='我了解未实机验证的风险',key='ExperimentalConsent',default=False),
    {'cell':'PSGroupCell','label':'交互','footerText':'整屏渲染：不跟随窗口的 App 也能完整显示；关掉则由 App 自己按窗口重排，画面更清晰。'},
    dict(base,cell='PSSwitchCell',label='应用按整屏渲染再缩放',key='FullScreenRender',default=True),
    dict(base,cell='PSSwitchCell',label='应用列表用系统输入法',key='UseSystemKeyboard',default=False),
    dict(base,cell='PSSwitchCell',label='启动前结束应用旧进程（部分应用会注销）',key='KillBeforeLaunch',default=False),
    dict(base,cell='PSSwitchCell',label='边缘向内轻扫呼出',key='CornerSwipe',default=True),
    dict(base,cell='PSSwitchCell',label='短柄放在右边缘（关掉放左边）',key='SwipeEdgeRight',default=True),
    dict(base,cell='PSSwitchCell',label='双击状态栏呼出（备用）',key='StatusBarDoubleTap',default=False),
    dict(base,cell='PSSwitchCell',label='显示桌面悬浮按钮（默认隐藏）',key='ShowLauncher',default=False),
    dict(base,cell='PSSwitchCell',label='允许微信（可能注销）',key='AllowWeChat',default=True),
    dict(base,cell='PSSwitchCell',label='键盘借 key window 弹出输入法',key='KeyboardKeyWindow',default=True),
    dict(base,cell='PSSwitchCell',label='底部小白条上滑退出分屏',key='BottomSwipeExit',default=True),
    {'cell':'PSGroupCell','label':'使用方式','footerText':'呼出：屏幕边缘的短柄往屏幕里轻扫（默认右边缘，可换成左边）；短柄上下拖可调高度，位置会记住。退出：分屏时底部小白条上滑，或右上角 ✕。也可打开下面的“显示桌面按钮”改用悬浮按钮或左下角内滑。上下分屏：拖动中间细线调比例（松手吸附对半/三七），拖到最上/最下退出那一侧，双击回到对半，单击弹出交换/小窗/结束。悬浮小窗：按住窗口顶部拖动，右下角缩放，贴住左右边缘会收成图标标签，点一下还原。'},
    {'cell':'PSStaticTextCell','label':'模式','default':'上下分屏 / 悬浮小窗'},
    {'cell':'PSStaticTextCell','label':'目标系统（非已验证）','default':'iOS 15.0–17.3.1'},
    {'cell':'PSGroupCell','label':'运行状态','id':'statusGroup','footerText':'这里显示 SpringBoard 侧最后一次回写。若始终显示“尚无回写”，说明插件没有进入 SpringBoard —— 先注销一次桌面。'},
    {'cell':'PSButtonCell','label':'刷新状态（并让按钮重新出现）','action':'refreshStatus'},
    {'cell':'PSGroupCell','label':'帮助与交流','footerText':'赞助完全自愿，不影响功能。QQ群：934601686；未安装 QQ 时会尝试打开 QQ 群网页。'},
    {'cell':'PSButtonCell','label':'赞助一下（喝杯饮料）','action':'showSponsor'},
    {'cell':'PSButtonCell','label':'加入 QQ 群（934601686）','action':'joinQQGroup'}]})
add_plist('layout/Library/PreferenceLoader/Preferences/JiboSplit.plist',{'entry':{
    'bundle':'JBSplitPrefs','cell':'PSLinkCell','detail':PREFS_CLASS,
    'isController':True,'label':'季伯分屏','icon':'JBSplitIcon-v4.png'}})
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
    print('Generated 0.2.0-alpha33 metadata and icons; no packages installed.')

if __name__=='__main__': generate()
