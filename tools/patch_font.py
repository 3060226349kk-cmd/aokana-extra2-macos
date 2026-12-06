# Produce a Metal-patched copy of the game's font AssetBundle (read-only input).
# Replaces the 2 D3D11/Vulkan-only TextMeshPro Shader objects inside the bundle with their Metal builds
# from MetalShaders.app so FontLoader::Init / ApplyAll emit zero "platform 14 is not available" or
# "ERROR: Shader TextMeshPro/Mobile/Distance Field shader is not supported" logs at boot.
# usage: patch_font.py <original font bundle> <output font bundle> <metal_shaders_dir>
import os
import sys
import UnityPy

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from transplant_shaders import METAL, transplant

src, dst, metal_dir = sys.argv[1], sys.argv[2], sys.argv[3]
env = UnityPy.load(src)
replaced, missing = transplant(env, metal_dir)
assert len(replaced) > 0, "no Shader objects found in font bundle"
assert not missing, f"missing Metal shaders for font bundle: {missing}"
out_bytes = env.file.save(packer="lz4")
with open(dst, "wb") as f:
    f.write(out_bytes)

# Post-write sanity check: every Shader in output must include Metal platform 14.
verify_env = UnityPy.load(dst)
verified = 0
for obj in verify_env.objects:
    if obj.type.name == "Shader":
        tt = obj.read_typetree()
        assert METAL in tt["platforms"], f"shader {tt['m_ParsedForm']['m_Name']} missing Metal platform 14"
        verified += 1
assert verified == len(replaced), f"expected {len(replaced)} shaders after write, got {verified}"
print(f"wrote {dst} ({verified} Metal TMP shader(s), {len(out_bytes) / 1048576:.1f} MB)")
