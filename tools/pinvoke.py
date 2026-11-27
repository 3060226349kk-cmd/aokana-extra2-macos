import sys, dnfile
for path in sys.argv[1:]:
    pe = dnfile.dnPE(path)
    t = pe.net.mdtables
    mods = [r.Name for r in t.ModuleRef] if t.ModuleRef else []
    rows = []
    for r in (t.ImplMap or []):
        mod = r.ImportScope.row.Name if hasattr(r.ImportScope, "row") and r.ImportScope.row else "?"
        rows.append((str(mod), str(r.ImportName)))
    print("==", path.split("/")[-1], "| modules:", mods, "| P/Invokes:", len(rows))
    if "firstpass" not in path:
        for m, n in sorted(set(rows)):
            print(f"   {m:<12} {n}")
