# Read a remote .pkg (xar) header+TOC via HTTP range requests; print every file with absolute offsets.
# usage: xartoc.py URL
import sys, struct, zlib, urllib.request, xml.etree.ElementTree as ET
url = sys.argv[1]
def rng(a, b):
    req = urllib.request.Request(url, headers={"Range": f"bytes={a}-{b}", "User-Agent": "curl/8"})
    return urllib.request.urlopen(req, timeout=60).read()
h = rng(0, 63)
assert h[:4] == b"xar!", h[:4]
hsize, ver, tocc, tocu, ck = struct.unpack(">HHQQI", h[4:28])
root = ET.fromstring(zlib.decompress(rng(hsize, hsize + tocc - 1)))
heap = hsize + tocc
def walk(el, prefix):
    for f in el.findall("file"):
        name = f.findtext("name"); path = f"{prefix}/{name}" if prefix else name
        d = f.find("data")
        if d is not None:
            enc = d.find("encoding").get("style")
            print(f"{path}\tstart={heap+int(d.findtext('offset'))}\tlen={d.findtext('length')}\tsize={d.findtext('size')}\tenc={enc}")
        walk(f, path)
walk(root.find("toc"), "")
