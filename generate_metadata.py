from pathlib import Path
import base64, hashlib, plistlib, shutil
p=Path(__file__).resolve().parent

# Debian sorts pre-releases with '~'; downloadable filenames use '-'.
DEBIAN_VERSION='0.7.7'
FILE_VERSION='0.7.7'
BUNDLE_VERSION='42'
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
    {'cell':'PSGroupCell','label':'基础','footerText':'打开后必须注销一次桌面（respring），SpringBoard 才会加载插件。'},
    dict(base,cell='PSSwitchCell',label='启用季伯分屏',key='Enabled',default=False),

    {'cell':'PSGroupCell','label':'呼出方式','footerText':'短柄长按可左右换边，上下拖动可调高度，位置会自动记住。'},
    dict(base,cell='PSSwitchCell',label='边缘向内轻扫呼出',key='CornerSwipe',default=True),
    dict(base,cell='PSSwitchCell',label='短柄放在右边缘（可长按切换）',key='SwipeEdgeRight',default=True),

    {'cell':'PSGroupCell','label':'打开面板时默认选中','footerText':'每次呼出面板时预先选中的模式；在面板里临时点别的卡片只对这一次生效。'},
    dict(base,cell='PSSwitchCell',label='上下分屏',key='DefaultMode',segmentValue=0,default=True),
    dict(base,cell='PSSwitchCell',label='悬浮小窗',key='DefaultMode',segmentValue=1,default=False),
    dict(base,cell='PSSwitchCell',label='全屏打开',key='DefaultMode',segmentValue=2,default=False),

    {'cell':'PSGroupCell','label':'面板每行显示几个应用','footerText':'1 个就是原来的横排列表；网格模式图标在上、名字在下，右上角小星可收藏，列数越多字越小。'},
    dict(base,cell='PSSwitchCell',label='每行 1 个（原来的列表）',key='GridColumns',segmentValue=1,default=True),
    dict(base,cell='PSSwitchCell',label='每行 2 个',key='GridColumns',segmentValue=2,default=False),
    dict(base,cell='PSSwitchCell',label='每行 3 个',key='GridColumns',segmentValue=3,default=False),
    dict(base,cell='PSSwitchCell',label='每行 4 个',key='GridColumns',segmentValue=4,default=False),
    dict(base,cell='PSSwitchCell',label='每行 5 个',key='GridColumns',segmentValue=5,default=False),

    {'cell':'PSGroupCell','label':'短柄长度','footerText':'60–220，默认 140。太短不好抓，太长会挡内容。'},
    dict(base,cell='PSSliderCell',label='长度',key='ShortHandleLength',default=140,min=60,max=220),

    {'cell':'PSGroupCell','label':'分屏与窗口','footerText':'整屏渲染：不跟随窗口的应用也能完整显示；关掉则由应用自己按窗口重排，画面更清晰。'},
    dict(base,cell='PSSwitchCell',label='应用按整屏渲染再缩放',key='FullScreenRender',default=True),
    dict(base,cell='PSSwitchCell',label='底部小白条上滑退出分屏',key='BottomSwipeExit',default=True),
    dict(base,cell='PSSwitchCell',label='隐藏分隔条中间的小抓手',key='DividerHidePill',default=False),

    {'cell':'PSGroupCell','label':'兼容性','footerText':'强校验的应用第一次放进窗口可能接不上画面，确认后会改走系统原生窗格。清空记录可以让它们重新尝试。'},
    {'cell':'PSButtonCell','label':'清空兼容性记录','action':'clearCompat'},
    {'cell':'PSButtonCell','label':'查看运行日志','action':'showLog'},

    {'cell':'PSGroupCell','label':'说明与帮助','footerText':'季伯分屏 · 由 季伯腾 制作。赞助完全自愿，不影响任何功能。QQ群：934601686。'},
    {'cell':'PSButtonCell','label':'使用说明','action':'showGuide'},
    {'cell':'PSButtonCell','label':'赞助一下（喝杯饮料）','action':'showSponsor'},
    {'cell':'PSButtonCell','label':'加入 QQ 群（934601686）','action':'joinQQGroup'}]})
add_plist('layout/Library/PreferenceLoader/Preferences/JiboSplit.plist',{'entry':{
    'bundle':'JBSplitPrefs','cell':'PSLinkCell','detail':PREFS_CLASS,
    'isController':True,'label':'季伯分屏','icon':'JBSplitIcon-v4.png'}})
CONTROL=f'''Package: com.jiboteng.split
Name: 季伯分屏
Version: {DEBIAN_VERSION}
Architecture: iphoneos-arm64
Description: 季伯分屏 —— 让 iPhone 同时开两个应用：上下分屏、悬浮小窗、全屏打开。
 上下分屏：两个应用各占一半，各自独立操作。拖中间药丸调比例，
 双击回对半，拖到最上或最下即退出那一侧。
 悬浮小窗：任意应用做成可拖动小窗浮在桌面，右下角缩放，
 贴边自动收成半隐藏的方块按钮，点一下还原；窗上横幅可随时换应用。
 全屏打开：面板里选一个应用，跳过窗口直接整屏拉起。
 关窗不杀进程：点「关闭」只收窗口，应用继续在后台跑；
 顶栏「结束」一次收掉所有由插件拉起的进程。
 选应用面板：底部卡片，常用 / 工作 / 生活 / 全部 四页，长按 ★ 换分类；
 支持中文名、全拼、拼音首字母搜索，点一下选中、再点一下取消。
 呼出方式：屏幕边缘短柄向内轻扫或轻点即出面板，长按可左右换边、
 上下拖动调位置；分屏时底部小白条上滑立即退出。
 强校验的应用改走系统原生窗格：由系统正规启动后再缩放其窗口，
 不再把桌面带崩。
 适配 iOS 15.0 - 17.3.1，无根（Dopamine 等）与隐根（roothide）双包可选。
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
    print('Generated 0.7.7 metadata and icons; no packages installed.')

if __name__=='__main__': generate()
