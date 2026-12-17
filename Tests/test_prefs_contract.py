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
info=m.PLISTS['Prefs/Resources/Info.plist'];page=m.PLISTS['Prefs/Resources/Root.plist']
e=m.PLISTS['layout/Library/PreferenceLoader/Preferences/JiboSplit.plist']['entry']
ok('@interface JBSplitPrefsController : PSListController' in src,'real subclass')
ok('@implementation JBSplitPrefsController' in src,'real implementation')
for forbidden in ['objc_allocateClassPair','objc_registerClassPair','__attribute__((constructor))','Dl_info']:
    ok(forbidden not in src,'no one-shot runtime page registration')
for selector in ['specifiers','bundle','showSponsor','closeSponsorPanel','joinQQGroup']:
    ok(bool(re.search(r'-\s*\([^)]*\)\s*'+selector+r'\s*\{',src)),'static method '+selector)
frameworks=re.search(r'JBSplitPrefs_FRAMEWORKS\s*=([^\n]+)',make).group(1).split()
ok(frameworks==['Foundation','UIKit'],'panel links system frameworks only')
ok('-undefined\n dynamic_lookup' not in make and '-undefined dynamic_lookup' in re.search(r'JBSplitPrefs_LDFLAGS\s*=([^\n]+)',make).group(1),'superclass resolved at load time')
ok('class_getInstanceVariable' not in src and 'object_setIvarWithStrongDefault' not in src,'no superclass ivar writes')
ok('_jbsRows' in src,'own specifier array')
ok('bundleForClass:JBSplitPrefsController.class' in src,'bundle owns static class')
ok(info['NSPrincipalClass']==e['detail']==m.PREFS_CLASS=='JBSplitPrefsController','class names consistent')
ok(page['title']==e['label']=='季伯分屏','name consistent')
ok('Name: 季伯分屏\n' in m.CONTROL,'package name exact')
ok(m.DEBIAN_VERSION=='0.1.0~alpha3' and m.FILE_VERSION=='0.1.0-alpha3' and info['CFBundleVersion']=='3','upgrade version')
ok(all(k in info for k in ['CFBundleInfoDictionaryVersion','CFBundleSignature','CFBundleDevelopmentRegion','MinimumOSVersion','CFBundleDisplayName']),'complete bundle Info.plist')
ok(e['icon']=='JBSplitIcon-v2.png','cache-busting unique icon name')
ok('entrydir/name' in (p/'generate_metadata.py').read_text(),'icons in source dir and bundle')
icon=base64.b64decode((p/'Assets/SettingsIcon87.b64').read_bytes())
ok(hashlib.sha256(icon).hexdigest()=='67384e330e0f63d2427957be49bfa096cb2434686430dca6e1230bb3cd6e8119','original user artwork unchanged')
switches=[r for r in page['items'] if r.get('cell')=='PSSwitchCell']
ok(len(switches)==2 and all(r['default'] is False for r in switches),'default off')
ok({r['action'] for r in page['items'] if r.get('cell')=='PSButtonCell'}=={'showSponsor','joinQQGroup'},'support actions retained')
ok('uin=934601686' in src and 'https://qun.qq.com/' in src,'QQ retained')
ok('PreferenceLoader/Preferences/JiboSplit/SponsorQR.png' in src,'local payment art retained')
ok('FrameworkStubs' not in make,'stub framework no longer linked')
for f in ['Tests/repack_deb.py','.github/workflows/build.yml']:
    s=(p/f).read_text();ok('0.1.0-alpha1' not in s and m.FILE_VERSION in s,'artifact versions '+f)
print(f'PASS prefs/name/icon contract checks={checks}; source/metadata only, NOT device load verification')
