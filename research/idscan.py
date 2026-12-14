import re, sys, capstone
E=r"C:\Program Files (x86)\Steam\steamapps\common\DragonSword  Awakening\DS\Binaries\Win64\DSClient-Win64-Shipping.exe"
d=open(E,'rb').read()
TEXT_RAW, TEXT_VA, TEXT_SZ = 0x600, 0x1000, 0x6ed3a00
BASE=0x140000000
def va(off): return BASE + TEXT_VA + (off - TEXT_RAW)
md=capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_64)
ids=[int(x) for x in sys.argv[1:]]
for pid in ids:
    imm=pid.to_bytes(4,'little')
    text=d[TEXT_RAW:TEXT_RAW+TEXT_SZ]
    hits=[]
    for m in re.finditer(re.escape(imm), text):
        o=m.start()
        # decode a few bytes before as instruction start candidates
        for back in range(1,4):
            s=o-back
            ins=list(md.disasm(text[s:s+12], va(TEXT_RAW+s), count=1))
            if ins and ins[0].size==back+4 and ins[0].op_str.endswith(hex(pid)):
                hits.append((va(TEXT_RAW+s), ins[0].mnemonic+' '+ins[0].op_str)); break
    print(pid, hex(pid), len(hits))
    for h in hits[:40]: print('  ', hex(h[0]), h[1])
