import sys, re, dnfile
pe = dnfile.dnPE(sys.argv[1])
st = None
for s in pe.net.metadata.streams_list:
    if s.struct.Name.rstrip(b'\0') == b'#US':
        st = s; break
data = st.__data__
i = 1; out = []
while i < len(data):
    b = data[i]
    if b & 0x80 == 0: n = b; i += 1
    elif b & 0xC0 == 0x80: n = ((b & 0x3F) << 8) | data[i+1]; i += 2
    else: n = ((b & 0x1F) << 24) | (data[i+1] << 16) | (data[i+2] << 8) | data[i+3]; i += 4
    if n == 0: continue
    raw = data[i:i+n-1]; i += n
    try: out.append(raw.decode('utf-16le'))
    except: pass
pat = re.compile(sys.argv[2], re.I) if len(sys.argv) > 2 else None
for s in out:
    if pat is None or pat.search(s): print(repr(s))
print(len(out), "strings total", file=sys.stderr)
