#!/usr/bin/env python3
"""Offline deployment-command parser regressions; no Apple SDK required."""
from verify_deb import deployment_targets

def modern(version, platform='2'):
    return f'Load command 8\n cmd LC_BUILD_VERSION\n cmdsize 32\n platform {platform}\n minos {version}\n sdk 18.0\n'

def legacy(version):
    return f'Load command 3\n cmd LC_VERSION_MIN_IPHONEOS\n cmdsize 16\n version {version}\n sdk 18.0\n'

def rejected(text):
    try:
        deployment_targets(text)
    except AssertionError:
        return
    raise AssertionError('accepted malformed/ambiguous deployment command: '+text)

checks=0
for make in (modern, legacy):
    for v in ('15', '15.0', '15.0.0'):
        assert deployment_targets(make(v)) == [(15,0,0)]
        checks += 1
    for v in ('15.0.1', '15.1', '16.0', '115.0'):
        assert deployment_targets(make(v)) != [(15,0,0)]
        checks += 1
    for v in ('', '15.x', '15.0.0.0', '-15.0', '15.0 trailing'):
        rejected(make(v)); checks += 1
for p in ('1','7','IOSSIMULATOR','MACOS'):
    rejected(modern('15.0',p)); checks += 1
assert deployment_targets(modern('15.0','IOS')) == [(15,0,0)]; checks += 1
noise='Load command 9\n cmd LC_LOAD_DYLIB\n current version 15.0.0\n compatibility version 15.0.0\n'
assert deployment_targets(modern('16.0')+noise) == [(16,0,0)]; checks += 1
for s in ('',noise,modern('15.0')+legacy('15.0'),modern('15.0')+modern('15.0'),modern('15.0').replace(' platform 2\n',''),modern('15.0').replace(' minos 15.0\n',' minos 15.0\n minos 16.0\n')):
    rejected(s); checks += 1
print(f'PASS deployment parser checks={checks}; offline only, not device validation')
