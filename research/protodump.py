import sys
from google.protobuf import descriptor_pb2
from google.protobuf.internal.decoder import _DecodeVarint
E=r"C:\Program Files (x86)\Steam\steamapps\common\DragonSword  Awakening\DS\Binaries\Win64\DSClient-Win64-Shipping.exe"
d=open(E,'rb').read()
starts={'DS_ERROR':0x7f5e310,'PACKET_STRUCT':0x7f676d0,'GCPACKET':0x8670dd0,'GC_STRUCT':0x8677d90,'WSPACKET':0x8685800,'CS2GC_PACKET':0x866b790,'GC2CS_PACKET':0x866bd90,'LOG_STRUCT':0x86788b0}
def scan_end(o):
    # walk top-level fields of FileDescriptorProto until invalid
    p=o
    while True:
        try:
            tag,q=_DecodeVarint(d,p)
        except Exception: return p
        fn,wt=tag>>3,tag&7
        if fn<1 or fn>20 or wt not in (0,2): return p
        if wt==0: _,q=_DecodeVarint(d,q)
        else:
            ln,q=_DecodeVarint(d,q); q+=ln
        p=q
TYPES={1:'double',2:'float',3:'int64',4:'uint64',5:'int32',6:'fixed64',7:'fixed32',8:'bool',9:'string',10:'group',11:'msg',12:'bytes',13:'uint32',14:'enum',15:'sfixed32',16:'sfixed64',17:'sint32',18:'sint64'}
for name,o in starts.items():
    e=scan_end(o)
    fd=descriptor_pb2.FileDescriptorProto.FromString(d[o:e])
    out=[f'// {fd.name} ({e-o} bytes) package {fd.package}']
    for en in fd.enum_type:
        out.append(f'enum {en.name} {{'+', '.join(f'{v.name}={v.number}' for v in en.value)+'}')
    def msg(m,ind=''):
        out.append(f'{ind}message {m.name} {{')
        for en in m.enum_type: out.append(ind+'  enum '+en.name+' {'+', '.join(f'{v.name}={v.number}' for v in en.value)+'}')
        for n in m.nested_type: msg(n,ind+'  ')
        for f in m.field:
            t=f.type_name.lstrip('.') if f.type_name else TYPES.get(f.type,f.type)
            rep='repeated ' if f.label==3 else ''
            out.append(f'{ind}  {rep}{t} {f.name} = {f.number};')
        out.append(ind+'}')
    for m in fd.message_type: msg(m)
    open(f'proto/{name}.txt','w',encoding='utf-8').write('\n'.join(out))
    print(name, len(fd.message_type), 'messages', len(fd.enum_type), 'enums')
