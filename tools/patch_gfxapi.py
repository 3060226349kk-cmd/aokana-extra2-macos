# usage: patch_gfxapi.py <in data.unity3d> <out data.unity3d>  -- set BuildSettings.m_GraphicsAPIs to [Metal]
import sys, UnityPy
src, dst = sys.argv[1], sys.argv[2]
env = UnityPy.load(src)
done = 0
for obj in env.objects:
    if obj.type.name == "BuildSettings":
        tt = obj.read_typetree()
        print("before:", tt["m_GraphicsAPIs"])
        tt["m_GraphicsAPIs"] = [16]          # GfxDeviceRenderer: 16 = Metal
        obj.save_typetree(tt); done += 1
assert done == 1, done
data = env.file.save(packer="lz4")
open(dst, "wb").write(data)
chk = UnityPy.load(dst)
for obj in chk.objects:
    if obj.type.name == "BuildSettings": print("after:", obj.read_typetree()["m_GraphicsAPIs"], "| bytes:", len(data))
