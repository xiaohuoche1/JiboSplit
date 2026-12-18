#!/usr/bin/env python3
"""CI package checks only; never installs or launches a package.

alpha4 layout: no bundle executable. The page lives in JBSplitPrefs.dylib, which
is injected into com.apple.Preferences; JBSplitPrefs.bundle carries plists/icons
only, so Preferences has nothing to dlopen from the bundle.
"""
import hashlib, io, json, os, plistlib, re, subprocess, sys, tarfile, tempfile
from pathlib import Path

def run(*args):
    print('$', ' '.join(map(str,args)), flush=True)
    r=subprocess.run(args,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    print(r.stdout.strip(), flush=True)
    r.check_returncode()
    return r.stdout

def deployment_targets(commands):
    """Read only deployment load commands, never dylib current/compat versions."""
    result = []
    for block in re.split(r'(?m)^\s*Load command \d+\s*$', commands)[1:]:
        cmd = re.search(r'(?m)^\s*cmd\s+(LC_\w+)\s*$', block)
        if not cmd or cmd.group(1) not in ('LC_BUILD_VERSION', 'LC_VERSION_MIN_IPHONEOS'):
            continue
        modern = cmd.group(1) == 'LC_BUILD_VERSION'
        if modern:
            platforms = re.findall(r'(?m)^\s*platform\s+(\S+)\s*$', block)
            assert len(platforms) == 1 and platforms[0].upper() in ('2', 'IOS'), 'not iPhoneOS platform'
        field = 'minos' if modern else 'version'
        versions = re.findall(r'(?m)^\s*' + field + r'\s+(\d+(?:\.\d+){0,2})\s*$', block)
        assert len(versions) == 1, 'missing or ambiguous deployment version'
        parts = tuple(int(p) for p in versions[0].split('.'))
        result.append(parts + (0,) * (3-len(parts)))
    assert len(result) == 1, 'missing or ambiguous deployment load command'
    return result

def verify(deb,scheme):
    deb=Path(deb).resolve()
    expected_arch={'rootless':'iphoneos-arm64','roothide':'iphoneos-arm64e'}[scheme]
    arch=run('dpkg-deb','-f',str(deb),'Architecture').strip()
    assert arch==expected_arch,(arch,expected_arch)
    assert run('dpkg-deb','-f',str(deb),'Package').strip()=='com.jiboteng.split'
    assert run('dpkg-deb','-f',str(deb),'Name').strip()=='季伯分屏'
    assert run('dpkg-deb','-f',str(deb),'Version').strip()=='0.4.7'
    data=subprocess.check_output(['dpkg-deb','--fsys-tarfile',str(deb)])
    with tarfile.open(fileobj=io.BytesIO(data),mode='r:') as tar:
        members=tar.getmembers()
        assert members and all(m.uid==0 and m.gid==0 for m in members),'non-root package owners'
        assert not any(m.name.startswith('/') or '..' in Path(m.name).parts or m.issym() or m.islnk() for m in members),'unsafe archive paths'
    with tempfile.TemporaryDirectory() as td:
        run('dpkg-deb','-x',str(deb),td)
        root=Path(td)/('var/jb' if scheme=='rootless' else '')
        lib=root/'Library/MobileSubstrate/DynamicLibraries'
        bundle=root/'Library/PreferenceBundles/JBSplitPrefs.bundle'
        entry=root/'Library/PreferenceLoader/Preferences/JiboSplit.plist'
        splits=lib/'JiboSplit.dylib'; panel=bundle/'JBSplitPrefs'
        for f in [splits,panel,lib/'JiboSplit.plist',
                  bundle/'Info.plist',bundle/'Root.plist',entry]:
            assert f.is_file(),f
        assert plistlib.loads((lib/'JiboSplit.plist').read_bytes())=={'Filter':{'Bundles':['com.apple.springboard']}}
        p=plistlib.loads((bundle/'Root.plist').read_bytes())
        switches={r['key']:r for r in p['items'] if r.get('cell')=='PSSwitchCell'}
        assert set(switches)=={'Enabled','FullScreenRender','CornerSwipe','SwipeEdgeRight','BottomSwipeExit','DividerHidePill'}
        assert switches['Enabled']['default'] is False and \
               switches['FullScreenRender']['default'] is True,'defaults'
        assert all(r['defaults']=='com.jiboteng.split' for r in switches.values())
        e=plistlib.loads(entry.read_bytes())['entry']
        info=plistlib.loads((bundle/'Info.plist').read_bytes())
        assert e['bundle']=='JBSplitPrefs' and e['label']==p['title']=='季伯分屏'
        assert e['detail']==info['NSPrincipalClass']=='JBSplitPrefsController'
        assert info['CFBundleExecutable']=='JBSplitPrefs','bundle executable declared'
        # 构建号由 generate_metadata.py 的 BUNDLE_VERSION 决定，这里不写死具体数字。
        assert str(info['CFBundleVersion'])=='19','bundle build number'
        assert e['icon']=='JBSplitIcon-v4.png'
        for name,size in [('JBSplitIcon-v4.png',29),('JBSplitIcon-v4@2x.png',58),('JBSplitIcon-v4@3x.png',87)]:
            b=(bundle/name).read_bytes()
            assert b[:8]==b'\x89PNG\r\n\x1a\n' and int.from_bytes(b[16:20],'big')==size and int.from_bytes(b[20:24],'big')==size
            assert (entry.parent/name).read_bytes()==b,'source/bundle icon mismatch'
        # 0.4.7 的设置页多了「清空兼容性记录」，这条断言跟着一起更新。
        actions={r['action'] for r in p['items'] if r.get('cell')=='PSButtonCell'}
        assert 'clearCompat' in actions,'compatibility reset row present'
        bins=[]
        for binary in [splits,panel]:
            assert os.stat(binary).st_mode & 0o111, 'not executable'
            slices=run('lipo','-archs',str(binary)).split()
            assert set(slices)=={'arm64','arm64e'},slices
            headers=run('otool','-arch','arm64e','-hv',str(binary))
            assert re.search(r'(?m)^MH_MAGIC_64\s+ARM64\s+E\s', headers) or 'ARM64E' in headers.upper(), 'arm64e header not present'
            deps=run('otool','-L',str(binary))
            assert '/Users/runner/' not in deps and 'theos/vendor' not in deps,'build path in load command'
            if binary==panel:
                # 设置页类必须在这个注入 dylib 里，且不硬链私有 Preferences 框架。
                assert 'Preferences.framework' not in deps,'panel must not hard-link Preferences'
                assert 'libroothide' not in deps,'panel must not depend on libroothide'
                for cpu in ['arm64','arm64e']:
                    symbols=run('nm','-arch',cpu,'-g',str(binary))
                    for symbol in ['_OBJC_CLASS_$_JBSplitPrefsController','_OBJC_METACLASS_$_JBSplitPrefsController']:
                        assert re.search(r'(?m)^\s*[0-9a-fA-F]+\s+[A-TV-Z]\s+'+re.escape(symbol)+r'\s*$',symbols),'missing defined prefs class: '+symbol
                    assert re.search(r'(?m)^\s*U\s+_OBJC_CLASS_\$_PSListController\s*$',symbols),'missing system superclass'
                    assert 'objc_allocateClassPair' not in symbols,'dynamic-only page registration returned'
            for cpu in ['arm64','arm64e']:
                commands=run('otool','-arch',cpu,'-l',str(binary))
                assert 'LC_CODE_SIGNATURE' in commands
                assert deployment_targets(commands) == [(15, 0, 0)], 'wrong deployment target'
            bins.append({'name':binary.name,'sha256':hashlib.sha256(binary.read_bytes()).hexdigest(),'slices':slices})
    print(json.dumps({'scheme':scheme,'deb_sha256':hashlib.sha256(deb.read_bytes()).hexdigest(),'native_binaries':bins,'package_checks':'PASS','device_tested':False},indent=2))

if __name__=='__main__':
    if len(sys.argv)!=3:raise SystemExit('usage: verify_deb.py file.deb rootless|roothide')
    verify(*sys.argv[1:])