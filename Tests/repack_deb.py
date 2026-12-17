#!/usr/bin/env python3
"""Repack Theos output with root:root ownership; does NOT alter Mach-O bytes."""
from pathlib import Path
import hashlib, subprocess, sys, tempfile
scheme=sys.argv[1]
assert scheme in ('rootless','roothide')
packages=list(Path('packages').glob('*.deb'))
assert len(packages)==1,packages
out=Path(f'dist/JiboSplit_0.1.0-alpha1_{scheme}.deb')
with tempfile.TemporaryDirectory() as td:
    subprocess.run(['dpkg-deb','-R',str(packages[0]),td],check=True)
    before={str(p.relative_to(td)):hashlib.sha256(p.read_bytes()).hexdigest() for p in Path(td).rglob('*') if p.is_file() and p.suffix=='.dylib'}
    assert before, 'no dylib in package'
    subprocess.run(['dpkg-deb','--root-owner-group','-Zgzip','-b',td,str(out)],check=True)
    with tempfile.TemporaryDirectory() as check:
        subprocess.run(['dpkg-deb','-x',str(out),check],check=True)
        after={str(p.relative_to(check)):hashlib.sha256(p.read_bytes()).hexdigest() for p in Path(check).rglob('*') if p.is_file() and p.suffix=='.dylib'}
        assert before==after,'repack changed executable bytes'
print('Ownership normalized; dylib bytes unchanged:',out)
