import sys, capstone
import sys
E = sys.argv.pop(1) if len(sys.argv) > 1 and sys.argv[1].lower().endswith(".exe") else "DSClient-Win64-Shipping.exe"   # path to the game exe
d=open(E,'rb').read()
BASE=0x140000000
def off(v): return v-BASE-0x1000+0x600
md=capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_64)
a=int(sys.argv[1],16); before=int(sys.argv[2],0) if len(sys.argv)>2 else 0x40; n=int(sys.argv[3]) if len(sys.argv)>3 else 40
s=a-before
for i in md.disasm(d[off(s):off(s)+0x400], s):
    print(('>> ' if i.address==a else '   ')+hex(i.address), i.mnemonic, i.op_str)
    n-=1
    if n<=0: break
