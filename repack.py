import hashlib, io, lzma, sys, tarfile
src, dylib, out = sys.argv[1], open(sys.argv[2],'rb').read(), sys.argv[3]
data = open(src,'rb').read()
assert data[:8] == b'!<arch>\n'
members, off = {}, 8
while off < len(data):
    hdr = data[off:off+60]
    if len(hdr) < 60: break
    name, size = hdr[:16].decode().strip().rstrip('/'), int(hdr[48:58])
    members[name] = data[off+60:off+60+size]
    off += 60 + size + (size % 2)
def load(name):
    raw = lzma.decompress(members[name]); files = {}
    with tarfile.open(fileobj=io.BytesIO(raw)) as t:
        for m in t.getmembers():
            if m.isfile(): files[m.name] = (t.extractfile(m).read(), m.mode)
    return files
def dump(files):
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode='w', format=tarfile.GNU_FORMAT) as t:
        for name, (content, mode) in sorted(files.items()):
            e = tarfile.TarInfo(name); e.size, e.mode, e.mtime, e.uname, e.gname = len(content), mode, 1797984000, 'root', 'wheel'
            t.addfile(e, io.BytesIO(content))
    return lzma.compress(raw.getvalue(), preset=9)
ctrl, payload = load('control.tar.xz'), load('data.tar.xz')
target = [k for k in payload if k.endswith('Library/MobileSubstrate/DynamicLibraries/EncoreInstaller.dylib')]
assert len(target) == 1, target
payload[target[0]] = (dylib, 0o755)
cname = [k for k in ctrl if k.endswith('control')][0]
ctrl[cname] = (ctrl[cname][0].replace(b'Version: 0.5.5', b'Version: 0.5.5.1'), ctrl[cname][1])
mname = [k for k in ctrl if k.endswith('md5sums')]
if mname:
    lines = []
    for name, (content, _) in sorted(payload.items()):
        lines.append('%s  %s\n' % (hashlib.md5(content).hexdigest(), name.lstrip('./')))
    ctrl[mname[0]] = (''.join(lines).encode(), ctrl[mname[0]][1])
members['control.tar.xz'], members['data.tar.xz'] = dump(ctrl), dump(payload)
deb = b'!<arch>\n'
for name in ('debian-binary', 'control.tar.xz', 'data.tar.xz'):
    body = members[name]
    deb += ('%-16s%-12d%-6d%-6d%-8s%-10d`\n' % (name, 1797984000, 0, 0, '100644', len(body))).encode() + body + b'\n' * (len(body) % 2)
open(out, 'wb').write(deb)
print('repacked', out, 'replaced', target[0])
