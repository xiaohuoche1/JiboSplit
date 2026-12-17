#!/usr/bin/env python3
"""Seal the staged preference bundle, then normalize package ownership.

The tweak dylib bytes are immutable. Only the panel signature and its generated
CodeResources are allowed to change while sealing the complete staged bundle.
Apple strict verification is required before repacking and again after unpacking.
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
out=Path(f'dist/JiboSplit_0.1.0-alpha1_{scheme}.deb')
with tempfile.TemporaryDirectory() as td:
    run('dpkg-deb','-R',str(packages[0]),td)
    tree=Path(td)
    root=tree/('var/jb' if scheme=='rootless' else '')
    bundle=root/'Library/PreferenceBundles/JBSplitPrefs.bundle'
    dylib=root/'Library/MobileSubstrate/DynamicLibraries/JiboSplit.dylib'
    assert dylib.is_file() and (bundle/'JBSplitPrefs').is_file()
    before=snapshot(tree)
    # Theos signs the executable before staging Info.plist. Seal the COMPLETE
    # bundle after staging, including the final Info.plist and Root.plist.
    run('/usr/bin/codesign','--force','--sign','-','--timestamp=none',
        '--identifier','com.jiboteng.split.prefs',str(bundle))
    for target in [dylib,bundle/'JBSplitPrefs',bundle]:
        run('/usr/bin/codesign','--verify','--strict','--all-architectures','--verbose=2',str(target))
    sealed=snapshot(tree)
    allowed={str((bundle/'JBSplitPrefs').relative_to(tree)),
             str((bundle/'_CodeSignature/CodeResources').relative_to(tree))}
    changed={p for p in before.keys()|sealed.keys() if before.get(p)!=sealed.get(p)}
    assert changed<=allowed,('unexpected signing mutation',changed-allowed)
    assert any(p.endswith('JBSplitPrefs') for p in changed),'panel was not re-signed'
    run('dpkg-deb','--root-owner-group','-Zgzip','-b',td,str(out))
    with tempfile.TemporaryDirectory() as check:
        run('dpkg-deb','-R',str(out),check)
        after=snapshot(Path(check))
        assert sealed==after,'repack changed signed bytes or metadata'
print('Staged panel sealed; tweak dylib unchanged; all repacked file bytes identical:',out)
