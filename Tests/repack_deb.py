#!/usr/bin/env python3
"""Normalize package ownership and emit the downloadable artifact name.

alpha3 stops re-signing the preference bundle with Apple codesign. The panel is
signed once by Theos at link time, exactly like the panels that already load on
device; no extra CodeResources envelope is added. Only package metadata changes,
never bytes inside the staged tree.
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
out=Path(f'dist/JiboSplit_0.1.0-alpha3_{scheme}.deb')
with tempfile.TemporaryDirectory() as td:
    run('dpkg-deb','-R',str(packages[0]),td)
    tree=Path(td)
    root=tree/('var/jb' if scheme=='rootless' else '')
    bundle=root/'Library/PreferenceBundles/JBSplitPrefs.bundle'
    dylib=root/'Library/MobileSubstrate/DynamicLibraries/JiboSplit.dylib'
    assert dylib.is_file() and (bundle/'JBSplitPrefs').is_file()
    before=snapshot(tree)
    # Theos signs the panel as a bundle executable, so the signature carries a
    # resource slot. iOS does not validate bundle resources when dlopening the
    # executable; only macOS --strict does, hence --ignore-resources.
    for target in [dylib,bundle/'JBSplitPrefs']:
        run('/usr/bin/codesign','--verify','--strict','--all-architectures','--ignore-resources','--verbose=2',str(target))
    sealed=snapshot(tree)
    assert sealed==before,'staging changed bytes before repacking'
    run('dpkg-deb','--root-owner-group','-Zgzip','-b',td,str(out))
    with tempfile.TemporaryDirectory() as check:
        run('dpkg-deb','-R',str(out),check)
        after=snapshot(Path(check))
        assert sealed==after,'repack changed bytes or metadata'
print('Theos signature kept; all repacked file bytes identical:',out)
