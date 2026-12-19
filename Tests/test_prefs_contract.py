#!/usr/bin/env python3
"""Source/metadata contracts only. Does NOT load iOS Preferences or UIKit."""
from pathlib import Path
import base64,hashlib,importlib.util,re
p=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('metadata',p/'generate_metadata.py')
m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
checks=0
def ok(x,why):
    global checks
    assert x,why
    checks+=1
src=(p/'Prefs/Prefs.m').read_text();make=(p/'Makefile').read_text()
info=m.PLISTS[m.BUNDLE_DIR+'/Info.plist'];page=m.PLISTS[m.BUNDLE_DIR+'/Root.plist']
e=m.PLISTS['layout/Library/PreferenceLoader/Preferences/JiboSplit.plist']['entry']
ok('@interface JBSplitPrefsController : PSListController' in src,'real subclass')
ok('@implementation JBSplitPrefsController' in src,'real implementation')
for forbidden in ['objc_allocateClassPair','objc_registerClassPair','__attribute__((constructor))']:
    ok(forbidden not in src,'no one-shot runtime page registration')
for selector in ['specifiers','bundle','showSponsor','closeSponsorPanel','joinQQGroup','applyStatus','refreshStatus']:
    ok(bool(re.search(r'-\s*\([^)]*\)\s*'+selector+r'\s*\{',src)),'static method '+selector)
# 面板类必须在注入 Preferences 的 dylib 里；设置包本身不许有可执行文件。
ok('TWEAK_NAME = JiboSplit' in make and 'TWEAK_NAME += JBSplitPrefs' in make,'panel compiled as loadable image')
repack=(p/'Tests/repack_deb.py').read_text()
ok('stray.replace(bundle/' in repack and 'JBSplitPrefs.plist' in repack,'packaging moves panel into the bundle')
ok(re.search(r'JBSplitPrefs_FILES\s*=\s*Prefs/Prefs\.m',make) is not None,'panel sources in bundle')
ok('dynamic_lookup' in re.search(r'JBSplitPrefs_LDFLAGS\s*=([^\n]+)',make).group(1),'superclass resolved at load time')
ok('JBSplitPrefs_CODESIGN_FLAGS' in make and 'JiboSplit_CODESIGN_FLAGS' in make,'ldid entitlements per target')
ok('TARGET_CODESIGN' not in make,'Apple codesign override removed')
ok('skip-library-validation' in (p/'Prefs/JBSplitPrefs.entitlements').read_text(),'panel entitlements')
ok('skip-library-validation' in (p/'Sources/JiboSplit.entitlements').read_text(),'tweak entitlements')
ok('dladdr' in src and 'PreferenceBundles/JBSplitPrefs.bundle' in src,'bundle located from dylib path')
ok('[super specifiers]' in src and 'setSpecifiers:' in src,'specifiers via public getters')
ok('class_getInstanceVariable' not in src and 'object_setIvarWithStrongDefault' not in src,'no superclass ivar writes')
ok(info['CFBundleExecutable']=='JBSplitPrefs','bundle declares its executable')
ok(info['NSPrincipalClass']==e['detail']==m.PREFS_CLASS=='JBSplitPrefsController','class names consistent')
ok(page['title']==e['label']=='季伯分屏','name consistent')
ok('Name: 季伯分屏\n' in m.CONTROL,'package name exact')
ok(m.DEBIAN_VERSION=='0.7.7' and m.FILE_VERSION=='0.7.7' and info['CFBundleVersion']=='42','release version')
ok(e['icon']=='JBSplitIcon-v4.png','cache-busting unique icon name')
ok('entrydir/name' in (p/'generate_metadata.py').read_text(),'icons in source dir and bundle')
for asset,suffix,size,digest in m.ICONS:
    data=base64.b64decode((p/'Assets'/asset).read_bytes())
    ok(hashlib.sha256(data).hexdigest()==digest,asset+' untouched')
    ok(int.from_bytes(data[16:20],'big')==int.from_bytes(data[20:24],'big')==size,asset+' exact px')
switches=[r for r in page['items'] if r.get('cell')=='PSSwitchCell' and 'segmentValue' not in r]
switches={r['key']:r['default'] for r in switches}
ok(switches=={'Enabled':False,'FullScreenRender':True,'CornerSwipe':True,'SwipeEdgeRight':True,'BottomSwipeExit':True,'DividerHidePill':False},'switch set/defaults')
# 单选（默认模式/每行列数）用多行开关 + segmentValue 映射同一个 key
radio=[r for r in page['items'] if r.get('cell')=='PSSwitchCell' and 'segmentValue' in r]
ok(sorted((r['key'],r['segmentValue']) for r in radio)==
   [('DefaultMode',0),('DefaultMode',1),('DefaultMode',2)]+
   [('GridColumns',1),('GridColumns',2),('GridColumns',3),('GridColumns',4),('GridColumns',5)],
   'radio rows map DefaultMode/GridColumns')
ok(all(r.get('defaults')=='com.jiboteng.split' for r in radio),'radio rows share tweak domain')
ok('readPreferenceValue:' in (p/'Prefs/Prefs.m').read_text() and
   'setPreferenceValue:' in (p/'Prefs/Prefs.m').read_text(),'radio exclusivity implemented in controller')
ok({r['action'] for r in page['items'] if r.get('cell')=='PSButtonCell'}=={'showSponsor','joinQQGroup','showGuide','showLog','clearCompat'},'support actions retained')
ok('clearCompat' in src and 'NativeOnlyApps' in src,'compatibility records can be reset from settings')
ok(not any(r.get('id')=='statusGroup' for r in page['items']),'runtime status group removed')
pick=(p/'Sources/JBSAppPicker.m').read_text()
ok('Sources/JBSAppPicker.m' in make,'picker compiled into runtime')
ok('allInstalledApplications' in (p/'Sources/JBSFavorites.m').read_text() and
   'didSelectRowAtIndexPath' in (p/'Sources/JBSSheet.m').read_text(),'apps listed for tapping')
ctl=(p/'Sources/JBSController.m').read_text()
ok('UITextField' not in ctl,'no keyboard-dependent input in SpringBoard')
ok('UIAlertController' not in ctl and 'presentViewController' not in ctl,'no risky modal in SpringBoard')
host=(p/'Sources/JBSHostedApp.m').read_text()
ok('FBApplicationProcessLaunchTransaction' in host and 'spawnProcessWithIdentity' in host,'process spawned before scene')
ok('suspended:YES' not in host,'never launch suspended (blank scene)')
ok('fitPresentationView' in (p/'Sources/JBSHostedApp.m').read_text(),'fit presentation view')
ok('UseSystemKeyboard' not in (p/'generate_metadata.py').read_text(),'dead switch removed from settings')
ok('dividerMenu' not in (p/'Sources/JBSController.m').read_text(),'divider tap menu removed, actions moved to top bar')
ok('orderButton' in (p/'Sources/JBSController.m').read_text() and 'floatButton' in (p/'Sources/JBSController.m').read_text(),'top bar carries swap/mode buttons')
ok('swapPanes' in (p/'Sources/JBSController.m').read_text(),'swap panes')
ok('liveDrag' in (p/'Sources/JBSController.m').read_text(),'drag without per-frame scene updates')
ok('watchSystemOverlays' in (p/'Sources/JBSController.m').read_text(),'hide under system overlays')
ok('JBSIsBlockedBundle' not in (p/'Sources/JBSHostedApp.m').read_text(),'no per-bundle block list')
ok('hasPrefix:prefix' not in ctl and '@"com.tencent.xin"' not in ctl,'no hardcoded bundle blacklist in controller')
ok('isNativeOnlyApp' in ctl and 'JBSIsNativeOnly' in ctl,'native-only decided by records, not bundle names')
ok('JBSMarkNativeOnly' in ctl,'failed scenes recorded so they switch to native panes')
ok('killHostedProcesses' in (p/'Sources/JBSController.m').read_text(),'kill hosted processes button')
ok('fitFloating' in (p/'Sources/JBSController.m').read_text(),'aspect-locked floating window')
ok('renderFullScreen' in (p/'Sources/JBSHostedApp.m').read_text(),'full-screen render option')
ok('topPassHeight' in (p/'Sources/JBSController.m').read_text(),'top strip passes system gestures')
ok('SIGKILL' in (p/'Sources/JBSHostedApp.m').read_text(),'kill stale app process before launch')
ok('canBecomeKeyWindow' in (p/'Sources/JBSController.m').read_text(),'overlay window can become key')
ok('watchForHang' in (p/'Sources/JBSController.m').read_text(),'hang watchdog')
ok('sceneSize' in (p/'Sources/JBSHostedApp.m').read_text(),'scene size probe')
ok('buildKeypad' in (p/'Sources/JBSAppPicker.m').read_text(),'builtin keypad')
ok('JBSLatinInitials' in (p/'Sources/JBSFavorites.m').read_text(),'pinyin initials search')
ok('updateSettingsWithBlock' in (p/'Sources/JBSHostedApp.m').read_text(),'scene resize via block')
ok('grip' in (p/'Sources/JBSController.m').read_text(),'window top grip')
ok('reattachIfEmpty' in (p/'Sources/JBSHostedApp.m').read_text(),'empty presenter reattach')
ok('contentLayerCount' in (p/'Sources/JBSHostedApp.m').read_text(),'content layer probe')
ok('crashGuard' in (p/'Sources/JBSController.m').read_text(),'crash guard')
ok('SessionActive' in (p/'Sources/JBSController.m').read_text(),'unfinished session marker')
ok('cornerPan' in (p/'Sources/JBSController.m').read_text(),'corner swipe gesture')
ok('searchField' in (p/'Sources/JBSAppPicker.m').read_text(),'search field')
ok('sectionIndexTitlesForTableView' in (p/'Sources/JBSAppPicker.m').read_text(),'A-Z index')
ok('sceneLevel' in (p/'Sources/JBSHostedApp.m').read_text(),'per-pane scene level')
ok('kickUnreadyScenes' in (p/'Sources/JBSController.m').read_text(),'unready scene kick')
ok('JBSSceneGate.m' in make and 'FBSWorkspaceScenesClient' in (p/'Sources/JBSSceneGate.m').read_text(),'scene gate installed')
ok('passThrough' in (p/'Sources/JBSController.m').read_text(),'floating single window pass-through')
ok('singlePick' in (p/'Sources/JBSAppPicker.m').read_text(),'single pick mode')
ok('_applicationIconImageForBundleIdentifier' in (p/'Sources/JBSAppPicker.m').read_text(),'real app icons')
ok('JBSFavorites.m' in make and 'JBSQuickPairs' in (p/'Sources/JBSController.m').read_text(),'quick pairs wired')
ok('JBSToggleStar' in (p/'Sources/JBSAppPicker.m').read_text(),'star favourites in picker')
ok('JBSNotice.m' in make and 'addSubview' in (p/'Sources/JBSNotice.m').read_text(),'notice shown as plain subview')
ok('LastStatus' in src and "specifierForID:@\"statusGroup\"" in str(Path('Prefs/Prefs.m').read_text()),'status footer wired')
ok('uin=934601686' in src and 'https://qun.qq.com/' in src,'QQ retained')
ok('PreferenceLoader/Preferences/JiboSplit/SponsorQR.png' in src,'local payment art retained')
import plistlib
ok(plistlib.loads((p/'JiboSplit.plist').read_bytes())['Filter']['Bundles']==['com.apple.springboard'],'runtime injected into SpringBoard')
for f in ['Tests/repack_deb.py','Tests/verify_deb.py','.github/workflows/build.yml']:
    s=(p/f).read_text();ok(m.FILE_VERSION in s or m.DEBIAN_VERSION in s,'artifact versions '+f)
print(f'PASS prefs/name/icon contract checks={checks}; source/metadata only, NOT device load verification')
