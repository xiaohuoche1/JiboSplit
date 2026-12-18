#!/usr/bin/env python3
"""Normalize package ownership and emit the downloadable artifact name.

Move the panel into its bundle, authenticate the final Apple-host binaries,
strictly verify signatures, then preserve the sealed tree in the DEB.
"""
from pathlib import Path
import hashlib, subprocess, sys, tempfile
from verify_arm64e import check_objc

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
out=Path(f'dist/JiboSplit_0.2.0-alpha40_{scheme}.deb')
with tempfile.TemporaryDirectory() as td:
    run('dpkg-deb','-R',str(packages[0]),td)
    tree=Path(td)
    root=tree/('var/jb' if scheme=='rootless' else '')
    lib=root/'Library/MobileSubstrate/DynamicLibraries'
    bundle=root/'Library/PreferenceBundles/JBSplitPrefs.bundle'
    assert (lib/'JiboSplit.dylib').is_file()
    assert (bundle/'Info.plist').is_file() and (bundle/'Root.plist').is_file()
    stray=lib/'JBSplitPrefs.dylib'
    if stray.is_file():
        stray.replace(bundle/'JBSplitPrefs')
        (lib/'JBSplitPrefs.plist').unlink(missing_ok=True)
    assert (bundle/'JBSplitPrefs').is_file(),'bundle must ship its executable'
    assert not (lib/'JBSplitPrefs.dylib').exists(),'panel must not stay injected'
    # Reject incompatible arm64e ObjC metadata; never patch PAC or CPU headers.
    for binary in (lib/'JiboSplit.dylib', bundle/'JBSplitPrefs'):
        print('arm64e metadata:', binary.name, check_objc(binary.read_bytes()), flush=True)
    if sys.platform != 'darwin':
        raise SystemExit('Final package requires Apple macOS code signing')
    run('/usr/bin/codesign','--force','--sign','-','--timestamp=none',
        '--identifier','com.jiboteng.split','--entitlements','Sources/JiboSplit.entitlements',str(lib/'JiboSplit.dylib'))
    run('/usr/bin/codesign','--force','--sign','-','--timestamp=none',
        '--identifier','com.jiboteng.split.prefs','--entitlements','Prefs/JBSplitPrefs.entitlements',str(bundle))
    for target in (lib/'JiboSplit.dylib', bundle/'JBSplitPrefs', bundle):
        run('/usr/bin/codesign','--verify','--strict','--verbose=4','--all-architectures',str(target))
    before=snapshot(tree)
    run('dpkg-deb','--root-owner-group','-Zgzip','-b',td,str(out))
    with tempfile.TemporaryDirectory() as check:
        run('dpkg-deb','-R',str(out),check)
        after=snapshot(Path(check))
        assert before==after,'repack changed bytes or metadata'
print('Panel moved into bundle; bytes preserved in:',out)
