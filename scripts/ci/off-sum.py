import glob,sys,re,collections
d=collections.Counter(); n=collections.Counter(); s=collections.Counter(); ex={}
for f in glob.glob(sys.argv[1]+'/*'):
    prev=None
    for l in open(f,errors='replace'):
        m=re.match(r'\++ ?@(\d+\.\d+) (\S+?):(\d+) (.*)',l)
        if not m: continue
        t=float(m[1]); k=m[2].split('/')[-1]+':'+m[3]
        if prev: d[prev[1]]+=t-prev[0]
        n[k]+=1; ex.setdefault(k,m[4][:90]); prev=(t,k)
        if re.match(r'sleep |.*/sleep ',m[4]): s[k+' '+m[4][:30]]+=1
print('OFFTIME total',round(sum(d.values()),1),'files',len(glob.glob(sys.argv[1]+'/*')))
for k,v in d.most_common(22): print('OFFTIME',round(v,1),n[k],k,ex[k])
for k,v in s.most_common(14): print('OFFSLEEP',v,k)
