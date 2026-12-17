#!/usr/bin/env python3
"""Normalize package ownership and emit the downloadable artifact name.

alpha4 ships the settings page as a Preferences-injected dylib plus a binary-free
PreferenceBundle, so there is no bundle executable to sign or verify here. Only
package metadata changes; bytes inside the staged tree stay identical.
"""
from pathlib import Path
import hashlib, subprocess, sys, tempfile

def run(*args):
    print('$', ' '.join(map(str,args)), flush=True)
    r=subprocess.run(args,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    print(r.stdout.strip(), flush=True)
    r.check_returncode()

def snapshot(root):
    return {str(p.relative_to(root)):hashlib.sha256(p.read_bytes()).hexdigest()
            for p in Path(root).rglob('*') if p.is_file()}

scheme=sys.argv[1]
assert scheme in ('rootless','roothide')
packages=list(Path('packages').glob('*.deb'))
assert len(packages)==1,packages
out=Path(f'dist/JiboSplit_0.2.0-alpha23_{scheme}.deb')
with tempfile.TemporaryDirectory() as td:
    run('dpkg-deb','-R',str(packages[0]),td)
    tree=Path(td)
    root=tree/('var/jb' if scheme=='rootless' else '')
    lib=root/'Library/MobileSubstrate/DynamicLibraries'
    bundle=root/'Library/PreferenceBundles/JBSplitPrefs.bundle'
    assert (lib/'JiboSplit.dylib').is_file()
    assert (bundle/'Info.plist').is_file() and (bundle/'Root.plist').is_file()
    # Theos 把设置面板编成 loadable image，落在 DynamicLibraries 里；设置包需要的是
    # bundle 内名为 JBSplitPrefs 的可执行文件，所以在这里搬进去并删掉注入副本。
    stray=lib/'JBSplitPrefs.dylib'
    if stray.is_file():
        stray.replace(bundle/'JBSplitPrefs')
        (lib/'JBSplitPrefs.plist').unlink(missing_ok=True)
    assert (bundle/'JBSplitPrefs').is_file(),'bundle must ship its executable'
    assert not (lib/'JBSplitPrefs.dylib').exists(),'panel must not stay injected'
    before=snapshot(tree)
    run('dpkg-deb','--root-owner-group','-Zgzip','-b',td,str(out))
    with tempfile.TemporaryDirectory() as check:
        run('dpkg-deb','-R',str(out),check)
        after=snapshot(Path(check))
        assert before==after,'repack changed bytes or metadata'
print('Panel moved into the bundle; all other repacked bytes identical:',out)
