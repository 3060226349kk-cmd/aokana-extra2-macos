import sys, UnityPy
env = UnityPy.load(sys.argv[1])
for obj in env.objects:
    if obj.type.name == "PlayerSettings":
        tt = obj.read_typetree()
        keys = [k for k in tt if any(s in k.lower() for s in ("graphicsapi", "retina", "resolution", "fullscreen", "defaultscreen", "macos", "mac", "resizable", "aspect", "colorspace", "companyname", "productname"))]
        for k in keys: print(f"{k} = {tt[k]!r}"[:300])
        print("source file:", obj.assets_file.name, "path_id:", obj.path_id)
