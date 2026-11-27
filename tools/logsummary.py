# usage: logsummary.py player.log  -> grouped summary of a Unity player log
import sys, re, collections
lines = open(sys.argv[1], encoding="utf-8", errors="replace").read().splitlines()
app = re.compile(r"/[^\n]*?\.app(?=/)")   # any absolute path to the app bundle -> <APP>
lines = [app.sub("<APP>", l) for l in lines]
print("lines:", len(lines))
print("== engine ==")
for l in lines:
    if re.match(r"(GfxDevice|Metal|Forc|Renderer|Vendor|Version|Initialize engine|Begin MonoManager|- Completed reload|PlayerInit|Failed to|Loading player data|UnloadTime|Input initialized|Setting up)", l):
        print("  " + l[:160])
print("== unsupported shaders ==")
sh = sorted({m.group(1) for l in lines for m in [re.search(r"Shader (.+?) shader is not supported|Shader Unsupported: '(.+?)'", l)] if m and m.group(1)}
            | {m.group(2) for l in lines for m in [re.search(r"Shader (.+?) shader is not supported|Shader Unsupported: '(.+?)'", l)] if m and m.group(2)})
print("  %d: %s" % (len(sh), ", ".join(sh)))
print("== exceptions (type: message | first frame) x count ==")
ex = collections.Counter(); first = {}
for i, l in enumerate(lines):
    m = re.match(r"(\w+(?:\.\w+)*Exception): (.*)", l)
    if m:
        frame = next((x.strip() for x in lines[i+1:i+4] if x.strip().startswith("at ")), "")
        key = f"{m.group(1)}: {m.group(2)[:90]} | {frame[:110]}"
        ex[key] += 1; first.setdefault(key, i)
for k, n in sorted(ex.items(), key=lambda kv: first[kv[0]]): print(f"  x{n:<6} {k}")
print("== native libs not found ==")
nf = collections.Counter(re.sub(r"/[^ ]*/", "", l.split("library ")[-1]) for l in lines if "could not load library" in l)
for k, n in nf.most_common(12): print(f"  x{n:<4} {k}")
print("== other errors/warnings (unique, first 25) ==")
seen = set(); c = 0
for l in lines:
    if re.search(r"(?i)\b(error|warning|failed|not found|missing|cannot|could not)\b", l) and "Shader" not in l and "could not load library" not in l and not l.startswith("  at "):
        k = l[:150]
        if k not in seen:
            seen.add(k); c += 1
            if c <= 25: print("  " + k)
print("== Debug.Log lines from game (unique, first 25) ==")
seen = set(); c = 0
for i, l in enumerate(lines):
    if l and not l.startswith(" ") and not re.search(r"Exception|Shader|Fallback handler|^\(Filename|^UnityEngine\.|^\w+:\w+\(", l) and i > 8:
        if l not in seen:
            seen.add(l); c += 1
            if c <= 25: print("  " + l[:160])
