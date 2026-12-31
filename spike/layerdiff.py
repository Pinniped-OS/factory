"""layerdiff.py REPO_A REF_A REPO_B REF_B ARCH: what B's new layers hold that A didn't."""
import hashlib, json, sys, tarfile, urllib.request, gzip
ACC="application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json, application/vnd.docker.distribution.manifest.list.v2+json"
class R:
    def __init__(s,repo):
        s.host,s.name=repo.split('/',1); s.h={}
        s.base=('http://' if s.host.startswith('localhost') else 'https://')+s.host+'/v2/'+s.name
        if s.host=='ghcr.io':
            s.h={'Authorization':'Bearer '+json.load(urllib.request.urlopen(f'https://ghcr.io/token?scope=repository:{s.name}:pull'))['token']}
    def get(s,p):
        class NR(urllib.request.HTTPRedirectHandler):
            def redirect_request(self,req,fp,code,msg,hd,new): return urllib.request.Request(new)
        return urllib.request.build_opener(NR).open(urllib.request.Request(s.base+'/'+p,headers={**s.h,'Accept':ACC}))
    def man(s,ref,arch):
        m=json.load(s.get('manifests/'+ref))
        if 'manifests' in m:
            m=json.load(s.get('manifests/'+[x['digest'] for x in m['manifests'] if x['platform']['architecture']==arch][0]))
        return m
def entries(r,l):
    out={}
    with tarfile.open(fileobj=r.get('blobs/'+l['digest']),mode='r|gz') as t:
        for e in t:
            h=hashlib.sha256(t.extractfile(e).read()).hexdigest()[:12] if e.isreg() else (e.linkname or '')
            out[e.name]=(e.type,h,e.mode,e.uid,e.gid,int(e.mtime),e.size,tuple(sorted((k,v) for k,v in e.pax_headers.items() if 'xattr' in k)))
    return out
ra,fa,rb,fb,arch=sys.argv[1:6]
A,B=R(ra),R(rb); ma,mb=A.man(fa,arch),B.man(fb,arch)
da={l['digest'] for l in ma['layers']}; db={l['digest'] for l in mb['layers']}
new=[l for l in mb['layers'] if l['digest'] not in da]; old=[l for l in ma['layers'] if l['digest'] not in db]
tot=sum(l['size'] for l in mb['layers']); n=sum(l['size'] for l in new)
print(f"RESULT {rb}:{fb} vs {fa}: {len(mb['layers'])} layers {tot/1e6:.0f} MB, new {len(new)} layers {n/1e6:.1f} MB, reuse {100*(1-n/tot):.1f}%")
if len(mb['layers'])<10 : sys.exit()
prev={}
for l in old: prev.update(entries(A,l))
F=('type','content','mode','uid','gid','mtime','size','xattr')
for l in sorted(new,key=lambda l:-l['size']):
    e=entries(B,l); c=(l.get('annotations') or {}).get('org.chunkah.component','?')
    print(f"\n-- {l['size']/1e6:.1f} MB {c[:160]}")
    ch=[]
    for p,v in e.items():
        if p not in prev: ch.append((v[6],p,'added'))
        elif prev[p]!=v: ch.append((v[6],p,','.join(f for f,x,y in zip(F,prev[p],v) if x!=y)+ (f" mtime {prev[p][5]}->{v[5]}" if prev[p][5]!=v[5] else '')))
    print(f"   {len(e)} entries, {len(ch)} changed")
    for s,p,w in sorted(ch,key=lambda x:(x[2].startswith('mtime'),-x[0]))[:25]: print(f"   {s:>10} {p}  [{w}]")
