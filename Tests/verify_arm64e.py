#!/usr/bin/env python3
"""Fail-closed structural arm64e Objective-C ABI gate; never edits binaries."""
import json, struct, sys, uuid
from pathlib import Path

def arm64e_slice(data):
    if data[:4] == b'\xcf\xfa\xed\xfe': return data
    if data[:4] not in (b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf'): raise ValueError('unsupported Mach-O container')
    wide = data[3] == 0xbf
    count = struct.unpack_from('>I', data, 4)[0]
    if count > 32: raise ValueError('invalid fat count')
    found=[]
    for i in range(count):
        p=8+i*(32 if wide else 20)
        cpu,sub=struct.unpack_from('>II',data,p)
        off,size=struct.unpack_from('>QQ' if wide else '>II',data,p+8)
        if off+size>len(data): raise ValueError('fat slice out of bounds')
        if cpu==0x100000c and sub&0xffffff==2: found.append(data[off:off+size])
    if len(found)!=1: raise ValueError('expected exactly one arm64e slice')
    return found[0]

def check_objc(blob):
    data=arm64e_slice(blob)
    def u(fmt,off): return struct.unpack_from('<'+fmt,data,off)
    magic,cpu,sub,kind,ncmd,cmdbytes=u('6I',0)
    if (magic,cpu,sub&0xffffff,kind)!=(0xfeedfacf,0x100000c,2,6): raise ValueError('not an arm64e dylib')
    if 32+cmdbytes>len(data) or ncmd>1024: raise ValueError('invalid Mach-O commands')
    sections={}; ident=None; chained=False; pos=32
    for _ in range(ncmd):
        cmd,length=u('II',pos)
        if length<8 or pos+length>32+cmdbytes: raise ValueError('invalid load command')
        if cmd==0x1b: ident=str(uuid.UUID(bytes=data[pos+8:pos+24]))
        if cmd==0x80000034: chained=True
        if cmd==0x19:
            ns=u('I',pos+64)[0]
            if 72+ns*80>length: raise ValueError('invalid section table')
            for j in range(ns):
                s=pos+72+j*80; name=data[s:s+16].rstrip(b'\0')
                if name not in (b'__objc_data',b'__objc_imageinfo',b'__objc_classlist'): continue
                size,off=u('QI',s+40)
                if name in sections or off+size>len(data): raise ValueError('ambiguous/out-of-range Objective-C section')
                sections[name]=data[off:off+size]
        pos+=length
    if pos!=32+cmdbytes or not ident or not chained: raise ValueError('missing UUID/chained fixups')
    flags=struct.unpack('<II',sections[b'__objc_imageinfo'])[1]
    raw,listing=sections[b'__objc_data'],sections[b'__objc_classlist']
    classes=len(listing)//8
    if not classes or len(listing)!=classes*8 or len(raw)!=classes*80: raise ValueError('unexpected Objective-C class_t layout')
    # arm64e ABI v2 uses authenticated class isa + superclass pointers.
    # class_ro auth is optional; imageinfo signed-class-ro flag must match.
    auth={}
    for name,(field,disc) in {'isa':(0,0x6ae1),'superclass':(8,0xb5ab),'class_ro':(32,0x61f8)}.items():
        auth[name]=sum((struct.unpack_from('<Q',raw,p+field)[0]>>32 & 0x8007ffff)==(0x80050000|disc) for p in range(0,len(raw),40))
    signed_ro=bool(flags&0x10); expected_ro=classes*2 if signed_ro else 0
    report=dict(uuid=ident,cpu_subtype=hex(sub),image_flags=hex(flags),classes=classes,records=classes*2,authenticated=auth,signed_class_ro=signed_ro)
    if sub!=0x80000002 or auth['isa']!=classes*2 or auth['superclass']!=classes*2 or auth['class_ro']!=expected_ro:
        raise ValueError('incompatible arm64e Objective-C metadata: '+json.dumps(report,sort_keys=True))
    return report

if __name__=='__main__':
    if len(sys.argv)<2: raise SystemExit('usage: verify_arm64e.py Mach-O [Mach-O ...]')
    out=[dict(path=p,**check_objc(Path(p).read_bytes())) for p in sys.argv[1:]]
    print(json.dumps(dict(static_abi_gate='PASS',device_tested=False,images=out),indent=2))
