import sys, collections, UnityPy
PLAT = {0:"GL(legacy)",4:"D3D11",5:"GLES20",9:"GLES3",14:"Metal",15:"GLCore",18:"Vulkan",21:"WebGPU?"}
for path in sys.argv[1:]:
    env = UnityPy.load(path)
    types = collections.Counter(o.type.name for o in env.objects)
    print("=" * 10, path.split("/")[-1], "| objects:", dict(types.most_common(12)))
    for o in env.objects:
        t = o.type.name
        if t == "Shader":
            try:
                tt = o.read_typetree()
                name = tt.get("m_ParsedForm", {}).get("m_Name") or tt.get("m_Name")
                plats = [PLAT.get(p, p) for p in tt.get("platforms", [])]
                print(f"  Shader {name!r}: {plats}")
            except Exception as e:
                print("  Shader <unreadable>", type(e).__name__, str(e)[:120])
        elif t == "VideoClip":
            try:
                tt = o.read_typetree()
                print(f"  VideoClip {tt.get('m_Name')!r}: path={tt.get('m_OriginalPath')!r} {tt.get('Width')}x{tt.get('Height')} fps={tt.get('m_FrameRate')} "
                      f"size={tt.get('m_ExternalResources',{}).get('m_Size')}")
            except Exception as e:
                print("  VideoClip <unreadable>", type(e).__name__, str(e)[:120])
