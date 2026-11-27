import sys, UnityPy
env = UnityPy.load(sys.argv[1])
for obj in env.objects:
    if obj.type.name in ("BuildSettings",):
        tt = obj.read_typetree()
        for k, v in tt.items():
            s = repr(v)
            print(f"{k} = {s[:200]}")
        print("file:", obj.assets_file.name, "path_id:", obj.path_id)
    if obj.type.name == "GraphicsSettings":
        tt = obj.read_typetree()
        for k in tt:
            if "shader" in k.lower() or "tier" in k.lower(): print("GraphicsSettings." + k, "=", repr(tt[k])[:160])
