# Produce the port's data.unity3d from the game's original (read-only input).
# usage: patch_data.py <original data.unity3d> <output data.unity3d> [metal_shaders_dir]
#  - BuildSettings.m_GraphicsAPIs -> [Metal] (the macOS player refuses to start Metal otherwise)
#  - with metal_shaders_dir: replace every Shader object by its Metal build of the same name (see transplant_shaders.py)
import sys, UnityPy
src, dst = sys.argv[1], sys.argv[2]
metal_dir = sys.argv[3] if len(sys.argv) > 3 else None
env = UnityPy.load(src)
n = 0
for obj in env.objects:
    if obj.type.name == "BuildSettings":
        tt = obj.read_typetree()
        tt["m_GraphicsAPIs"] = [16]          # GfxDeviceRenderer 16 = Metal
        obj.save_typetree(tt); n += 1
assert n == 1, "BuildSettings not found"
if metal_dir:
    sys.path.insert(0, __import__("os").path.dirname(__file__))
    from transplant_shaders import transplant
    transplant(env, metal_dir)
open(dst, "wb").write(env.file.save(packer="lz4"))
print("wrote", dst)
