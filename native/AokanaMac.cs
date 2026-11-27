// Bootstrap assembly for the macOS port. Registered in RuntimeInitializeOnLoads.json (no game code is modified).
using System.Collections.Generic;
using System.Runtime.InteropServices;
using UnityEngine;

public static class AokanaMacBootstrap
{
    [DllImport("aokanaproc")] static extern int aokana_mac_init();

    // loadTypes 4 (SubsystemRegistration): before any scene object's Awake reads Application.dataPath.
    // Init itself must not reference Application.dataPath: Mono resolves an internal call while compiling
    // the caller, which would cache Unity's original before the redirect is registered.
    public static void Init()
    {
        Report(aokana_mac_init());
    }

    [System.Runtime.CompilerServices.MethodImpl(System.Runtime.CompilerServices.MethodImplOptions.NoInlining)]
    static void Report(int r)
    {
        Debug.Log("[AokanaMac] dataPath redirect: " + (r == 1 ? Application.dataPath : "not installed (" + r + ")"));
    }

    // loadTypes 0 (AfterSceneLoad)
    public static void Start()
    {
        var go = new GameObject("AokanaMac");
        Object.DontDestroyOnLoad(go);
        go.AddComponent<AokanaMacShaderFixer>();
        go.AddComponent<AokanaMacScreenLog>();
        Debug.Log("[AokanaMac] shader fixer started");
    }
}

// Asset bundles the game loads at runtime (the font bundle) carry their own copies of shaders compiled only
// for D3D11/Vulkan. After the bundle is unloaded those copies stay alive next to the player data's shaders of the
// same name, which the port ships compiled for Metal; Unity renders the copies through the error shader or a
// by-name fallback. Shader.Find returns the player-data shader for a name, so any material whose shader is not
// that canonical instance is pointed at it: a TextMeshPro text as soon as it is rebuilt (before its canvas renders,
// so a font loaded later or a fallback copy made from one never shows), everything else by a periodic sweep.
public class AokanaMacShaderFixer : MonoBehaviour
{
    float next;
    bool warned;
    readonly Dictionary<Shader, Shader> canonical = new Dictionary<Shader, Shader>();   // shader -> Shader.Find(its name)

    void OnEnable() { TMPro.TMPro_EventManager.TEXT_CHANGED_EVENT.Add(OnTextChanged); }
    void OnDisable() { TMPro.TMPro_EventManager.TEXT_CHANGED_EVENT.Remove(OnTextChanged); }

    // Raised at the end of every TextMeshPro mesh rebuild (each frame while text types out), so it stays allocation-free.
    // An exception here would abort the text's rebuild, hence the catch.
    void OnTextChanged(Object obj)
    {
        var text = obj as TMPro.TMP_Text;
        if (text == null) return;
        try
        {
            int fixedCount = 0;
            foreach (Material m in text.fontSharedMaterials)
                if (Fix(m)) fixedCount++;
            if (fixedCount > 0) Debug.Log("[AokanaMac] re-pointed " + fixedCount + " material(s) of text '" + text.name + "' to the Metal shader of the same name");
        }
        catch (System.Exception e)
        {
            if (!warned) { warned = true; Debug.LogWarning("[AokanaMac] text hook: " + e); }
        }
    }

    void Update()
    {
        float t = Time.unscaledTime;
        if (t < next) return;
        next = t + (t < 60f ? 1f : 5f);

        int fixedCount = 0;
        foreach (Material m in Resources.FindObjectsOfTypeAll<Material>())
            if (Fix(m)) fixedCount++;
        if (fixedCount > 0) Debug.Log("[AokanaMac] re-pointed " + fixedCount + " material(s) to the Metal shader of the same name");
    }

    bool Fix(Material m)
    {
        if (m == null) return false;
        Shader s = m.shader;
        if (s == null) return false;
        Shader c;
        if (!canonical.TryGetValue(s, out c)) { c = Shader.Find(s.name); canonical.Add(s, c); }
        if (c == null || c == s || !c.isSupported) return false;
        m.shader = c;
        return true;
    }
}

// One log line whenever the screen size or mode changes, next to Unity's own "RecreateSurface" lines.
public class AokanaMacScreenLog : MonoBehaviour
{
    int w, h;
    FullScreenMode mode = (FullScreenMode)(-1);

    void Update()
    {
        if (Screen.width == w && Screen.height == h && Screen.fullScreenMode == mode) return;
        w = Screen.width; h = Screen.height; mode = Screen.fullScreenMode;
        Debug.Log("[AokanaMac] screen " + w + "x" + h + " " + mode);
    }
}
