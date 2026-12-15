import sys, numpy as np
import sys
E = sys.argv.pop(1) if len(sys.argv) > 1 and sys.argv[1].lower().endswith(".exe") else "DSClient-Win64-Shipping.exe"   # path to the game exe
d=np.frombuffer(open(E,'rb').read(),dtype=np.uint8)
RAW,VA,SZ,BASE=0x600,0x1000,0x6ed3a00,0x140000000
t=d[RAW:RAW+SZ]
targets=[int(x,16) for x in sys.argv[1:]]
pos=np.nonzero((t==0xE8)|(t==0xE9))[0]
pos=pos[pos< SZ-5]
rel=(t[pos+1].astype(np.int64)|(t[pos+2].astype(np.int64)<<8)|(t[pos+3].astype(np.int64)<<16)|(t[pos+4].astype(np.int64)<<24))
rel=np.where(rel>=2**31,rel-2**32,rel)
dest=BASE+VA+pos+5+rel
for tg in targets:
    hits=pos[dest==tg]
    print(hex(tg), len(hits), [hex(BASE+VA+h) for h in hits[:20]])
