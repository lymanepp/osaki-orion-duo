import sys
for f in sys.argv[1:]:
    prev=None; n=bad=0
    print('==',f)
    for l in open(f,errors='replace'):
        if 'onPropertyChanged bluetooth' in l: print(l[6:18],'## switch'); continue
        if 'I/dnake_control' not in l or '<--' not in l: continue
        r=[int(x,16) for x in l.split('<--')[1].split()]
        p=[];i=0
        while i<len(r):
            if r[i]==0x5E and i+1<len(r) and r[i+1] in (0x7D,0x5D): p.append(r[i+1]+1 if r[i+1]==0x7D else 0x5E); i+=2
            else: p.append(r[i]); i+=1
        if len(p)<40 or p[7]!=0x2D: continue
        n+=1
        if sum(p[1:-2])&255!=p[-2]: bad+=1
        s=(p[10], p[38]&0x20)
        if s!=prev: print(l[6:18],f'len={len(p)} power_byte={p[10]:02X} bt={"ON" if s[1] else "off"}'); prev=s
    print('status frames',n,'checksum mismatches',bad)
