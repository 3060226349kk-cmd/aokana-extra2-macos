# List every Shader object in Unity files: container file, PathID, name, platforms, passes, keywords, fallback.
# usage: shader_inventory.py <file>... [--json out.json]
import sys, json, UnityPy
PLAT = {4: "d3d11", 14: "metal", 15: "glcore", 18: "vulkan"}
files = [a for a in sys.argv[1:] if not a.startswith("--")]
out = sys.argv[sys.argv.index("--json") + 1] if "--json" in sys.argv else None
rows = []
for f in files:
    env = UnityPy.load(f)
    for obj in env.objects:
        if obj.type.name != "Shader": continue
        try: tt = obj.read_typetree()
        except Exception as e: print("  !", f, obj.path_id, e); continue
        pf = tt["m_ParsedForm"]
        passes = sum(len(s["m_Passes"]) for s in pf["m_SubShaders"])
        rows.append({"file": f.split("/")[-1], "container": obj.assets_file.name, "path_id": obj.path_id,
                     "name": pf["m_Name"], "platforms": [PLAT.get(p, p) for p in tt["platforms"]],
                     "props": [p["m_Name"] for p in pf["m_PropInfo"]["m_Props"]],
                     "subshaders": len(pf["m_SubShaders"]), "passes": passes,
                     "keywords": len(pf.get("m_KeywordNames", [])), "fallback": pf.get("m_FallbackName", ""),
                     "deps": len(tt.get("m_Dependencies", []))})
for r in sorted(rows, key=lambda r: (r["container"], r["name"])):
    print(f'{r["container"]:<28} {r["path_id"]:>6}  {r["name"]:<48} {",".join(r["platforms"]):<14} pass={r["passes"]:<2} kw={r["keywords"]:<3} deps={r["deps"]} fb={r["fallback"]}')
print(len(rows), "shaders")
if out: json.dump(rows, open(out, "w"), ensure_ascii=False, indent=1)
