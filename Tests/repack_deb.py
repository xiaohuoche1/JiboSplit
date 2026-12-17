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
out=Path(f'dist/JiboSplit_0.2.0-alpha1_{scheme}.deb')
with tempfile.TemporaryDirectory() as td:
    run('dpkg-deb','-R',str(packages[0]),td)
    tree=Path(td)
    root=tree/('var/jb' if scheme=='rootless' else '')
    lib=root/'Library/MobileSubstrate/DynamicLibraries'
    bundle=root/'Library/PreferenceBundles/JBSplitPrefs.bundle'
    assert (lib/'JiboSplit.dylib').is_file() and (lib/'JBSplitPrefs.dylib').is_file()
    assert (bundle/'Info.plist').is_file() and (bundle/'Root.plist').is_file()
    assert not any(f.is_file() and f.read_bytes()[:4]==b'\xcf\xfa\xed\xfe'
                   for f in bundle.iterdir()),'bundle must not ship a Mach-O executable'
    before=snapshot(tree)
    run('dpkg-deb','--root-owner-group','-Zgzip','-b',td,str(out))
    with tempfile.TemporaryDirectory() as check:
        run('dpkg-deb','-R',str(out),check)
        after=snapshot(Path(check))
        assert before==after,'repack changed bytes or metadata'
print('Binary-free preference bundle; all repacked file bytes identical:',out)
