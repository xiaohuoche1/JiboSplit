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
for selector in ['specifiers','bundle','showSponsor','closeSponsorPanel','joinQQGroup','applyStatus','refreshStatus','clearCompat']:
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
ok(m.DEBIAN_VERSION=='0.4.8' and m.FILE_VERSION=='0.4.8' and info['CFBundleVersion']=='21','release version')
ok(e['icon']=='JBSplitIcon-v4.png','cache-busting unique icon name')
ok('entrydir/name' in (p/'generate_metadata.py').read_text(),'icons in source dir and bundle')
for asset,suffix,size,digest in m.ICONS:
    data=base64.b64decode((p/'Assets'/asset).read_bytes())
    ok(hashlib.sha256(data).hexdigest()==digest,asset+' untouched')
    ok(int.from_bytes(data[16:20],'big')==int.from_bytes(data[20:24],'big')==size,asset+' exact px')
switches=[r for r in page['items'] if r.get('cell')=='PSSwitchCell']
switches={r['key']:r['default'] for r in switches}
ok(switches=={'Enabled':False,'FullScreenRender':True,'CornerSwipe':True,'SwipeEdgeRight':True,'BottomSwipeExit':True,'DividerHidePill':False},'switch set/defaults')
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
ok('fitPresentationView' in host,'fit presentation view')
# 悬浮小窗必须等比缩进：按宽度裁切只能在面板已经铺满屏幕时用。
ok('paneIsFullWidth' in host,'floating window scales instead of cropping')
ok('clearStandbyIfReady' in host,'standby overlay removed once content shows')
ok('onSwitchToNative' in host,'panel offers direct switch to native pane')
ok('UseSystemKeyboard' not in (p/'generate_metadata.py').read_text(),'dead switch removed from settings')
ok('dividerMenu' not in ctl,'divider tap menu removed, actions moved to top bar')
ok('orderButton' in ctl and 'floatButton' in ctl,'top bar carries swap/mode buttons')
ok('swapPanes' in ctl,'swap panes')
ok('liveDrag' in ctl,'drag without per-frame scene updates')
ok('watchSystemOverlays' in ctl,'hide under system overlays')
ok('JBSIsBlockedBundle' not in host,'no per-bundle block list')
ok('hasPrefix:prefix' not in ctl and '@"com.tencent.xin"' not in ctl,'no hardcoded bundle blacklist in controller')
ok('isNativeOnlyApp' in ctl and 'JBSIsNativeOnly' in ctl,'native-only decided by records, not bundle names')
ok('JBSMarkNativeOnly' in ctl,'failed scenes recorded so they switch to native panes')
ok('launchNativeApp' in ctl and ctl.count('launchNativeApp:')>=2,'native pane path actually called')
ok('nat iveSeeds' not in ctl,'placeholder')
ok('killHostedProcesses' in ctl,'kill hosted processes button')
ok('fitFloating' in ctl,'aspect-locked floating window')
ok('renderFullScreen' in host,'full-screen render option')
ok('topPassHeight' in ctl,'top strip passes system gestures')
ok('SIGKILL' in host,'kill stale app process before launch')
ok('canBecomeKeyWindow' in ctl,'overlay window can become key')
ok('watchForHang' in ctl,'hang watchdog')
ok('sceneSize' in host,'scene size probe')
ok('buildKeypad' in pick,'builtin keypad')
ok('JBSLatinInitials' in (p/'Sources/JBSFavorites.m').read_text(),'pinyin initials search')
ok('updateSettingsWithBlock' in host,'scene resize via block')
ok('grip' in ctl,'window top grip')
ok('reattachIfEmpty' in host,'empty presenter reattach')
ok('contentLayerCount' in host,'content layer probe')
ok('crashGuard' in ctl,'crash guard')
ok('SessionActive' in ctl,'unfinished session marker')
ok('cornerPan' in ctl,'corner swipe gesture')
ok('searchField' in pick,'search field')
ok('sectionIndexTitlesForTableView' in pick,'A-Z index')
ok('sceneLevel' in host,'per-pane scene level')
ok('kickUnreadyScenes' in ctl,'unready scene kick')
ok('JBSSceneGate.m' in make and 'FBSWorkspaceScenesClient' in (p/'Sources/JBSSceneGate.m').read_text(),'scene gate installed')
ok('passThrough' in ctl,'floating single window pass-through')
ok('singlePick' in pick,'single pick mode')
ok('_applicationIconImageForBundleIdentifier' in pick,'real app icons')
ok('JBSFavorites.m' in make and 'JBSQuickPairs' in ctl,'quick pairs wired')
ok('JBSToggleStar' in pick,'star favourites in picker')
ok('JBSNotice.m' in make and 'addSubview' in (p/'Sources/JBSNotice.m').read_text(),'notice shown as plain subview')
ok('LastStatus' in src and "specifierForID:@\"statusGroup\"" in src,'status footer wired')
ok('uin=934601686' in src and 'https://qun.qq.com/' in src,'QQ retained')
ok('PreferenceLoader/Preferences/JiboSplit/SponsorQR.png' in src,'local payment art retained')
import plistlib
ok(plistlib.loads((p/'JiboSplit.plist').read_bytes())['Filter']['Bundles']==['com.apple.springboard'],'runtime injected into SpringBoard')
for f in ['Tests/repack_deb.py','Tests/verify_deb.py','.github/workflows/build.yml']:
    s=(p/f).read_text();ok(m.FILE_VERSION in s or m.DEBIAN_VERSION in s,'artifact versions '+f)
print(f'PASS prefs/name/icon contract checks={checks}; source/metadata only, NOT device load verification')