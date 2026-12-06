// Bootstrap assembly for the macOS port. Registered in RuntimeInitializeOnLoads.json (no game code is modified).
using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Runtime.Remoting.Messaging;
using System.Runtime.Remoting.Proxies;
using System.Text;
using UnityEngine;
using UnityEngine.SceneManagement;

public static class AokanaMacBootstrap
{
    [DllImport("aokanaproc")] static extern int aokana_mac_init();

    static GameObject runtimeObj;
    static AokanaMacShaderFixer shaderFixer;
    static AokanaMacRuntime macRuntime;

    // loadTypes 4 (SubsystemRegistration): before any scene object's Awake reads Application.dataPath.
    // Init itself must not reference Application.dataPath: Mono resolves an internal call while compiling
    // the caller, which would cache Unity's original before the redirect is registered.
    public static void Init()
    {
        ConfigureInvariantCulture();
        Report(aokana_mac_init());
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    static void ConfigureInvariantCulture()
    {
        // P2-05: Ensure Single.ToString() in BacklogEntry::Export always uses '.' decimal separator,
        // matching ConvertToSingle(..., CultureInfo.InvariantCulture) on comma-decimal locales (e.g. es_ES).
        CultureInfo.DefaultThreadCurrentCulture = CultureInfo.InvariantCulture;
        CultureInfo.DefaultThreadCurrentUICulture = CultureInfo.InvariantCulture;
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    static void Report(int r)
    {
        Debug.Log("[AokanaMac] dataPath redirect: " + (r == 1 ? Application.dataPath : "not installed (" + r + ")"));
    }

    // loadTypes 1 (BeforeSceneLoad): attach runtime components before EngineMain.Awake/Start so
    // sceneLoaded sweeps and audio/display interrupt hooks are active from frame 0.
    public static void BeforeSceneLoad()
    {
        ConfigureInvariantCulture();
        EnsureRuntime("BeforeSceneLoad");
    }

    // loadTypes 0 (AfterSceneLoad): runs right after EngineMain.Awake (which constructs SaveDataFile)
    // and right before EngineMain.Start (which calls LoadGlobalData).
    public static void Start()
    {
        EnsureRuntime("AfterSceneLoad");
        if (macRuntime != null) macRuntime.OnAfterSceneLoad();
        if (shaderFixer != null) shaderFixer.SweepNow("AfterSceneLoad");
    }

    static void EnsureRuntime(string stage)
    {
        if (runtimeObj != null) return;
        runtimeObj = new GameObject("AokanaMac");
        UnityEngine.Object.DontDestroyOnLoad(runtimeObj);
        shaderFixer = runtimeObj.AddComponent<AokanaMacShaderFixer>();
        macRuntime = runtimeObj.AddComponent<AokanaMacRuntime>();
        Debug.Log("[AokanaMac] runtime started (" + stage + ")");
    }
}

// Atomic & corruption-safe SaveDataIO transparent proxy (P1-06 & P2-01).
// Replaces SaveDataLocal without modifying Assembly-CSharp.dll:
// - WriteFile uses native tmp -> write -> fsync -> close -> rename and alerts on I/O failure.
// - ReadFile pre-validates the [4B tag + 4B slen + 4B ulen] segment table past byte 100 so truncated
//   or corrupted .dat files are quarantined into Backups/ instead of freezing Read*Segments in an infinite loop.
internal sealed class AokanaSaveDataIoProxy : RealProxy
{
    [DllImport("aokanaproc")] static extern int aokana_atomic_write_file(string path, byte[] data, int len);
    [DllImport("aokanaproc")] static extern int aokana_atomic_rename_file(string srcPath, string dstPath);
    [DllImport("aokanaproc")] static extern void aokana_report_save_write_error(string fileName, int errCode);

    readonly string saveDir;
    readonly string backupDir;
    readonly Func<string, bool> shouldSkipWrite;

    public AokanaSaveDataIoProxy(Type saveDataIoInterface, string saveDirPath, Func<string, bool> skipPredicate)
        : base(saveDataIoInterface)
    {
        saveDir = saveDirPath;
        string parent = Path.GetDirectoryName(saveDir.TrimEnd('/', '\\')) ?? saveDir;
        backupDir = Path.Combine(parent, "Backups");
        shouldSkipWrite = skipPredicate;
        EnsureSaveDir();
    }

    void EnsureSaveDir()
    {
        if (!Directory.Exists(saveDir)) Directory.CreateDirectory(saveDir);
    }

    string FullSavePath(string fn)
    {
        return Path.Combine(saveDir, fn ?? string.Empty);
    }

    static bool IsValidSaveContainer(byte[] data)
    {
        if (data == null || data.Length < 100) return false;
        // Verify 8-byte ASCII magic "SaveData"
        if (data[0] != (byte)'S' || data[1] != (byte)'a' || data[2] != (byte)'v' || data[3] != (byte)'e' ||
            data[4] != (byte)'D' || data[5] != (byte)'a' || data[6] != (byte)'t' || data[7] != (byte)'a')
        {
            return false;
        }
        int pos = 100;
        while (pos < data.Length)
        {
            if (pos + 12 > data.Length) return false;
            for (int k = 0; k < 4; k++)
            {
                byte c = data[pos + k];
                if (c < 0x20 || c > 0x7E) return false;
            }
            int ulen = BitConverter.ToInt32(data, pos + 8);
            if (ulen < 0 || ulen > data.Length - (pos + 12)) return false;
            pos += 12 + ulen;
        }
        return pos == data.Length;
    }

    void QuarantineCorruptFile(string fullPath, string fn)
    {
        try
        {
            if (!Directory.Exists(backupDir)) Directory.CreateDirectory(backupDir);
            string ts = DateTime.Now.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture);
            string dst = Path.Combine(backupDir, Path.GetFileName(fn) + ".corrupt-" + ts);
            if (aokana_atomic_rename_file(fullPath, dst) != 1)
            {
                File.Copy(fullPath, dst, true);
                File.Delete(fullPath);
            }
            Debug.LogWarning("[AokanaMac] quarantined corrupted/truncated save file to Backups/: " + dst);
        }
        catch (Exception e)
        {
            Debug.LogWarning("[AokanaMac] failed to quarantine corrupted save '" + fn + "': " + e.Message);
        }
    }

    byte[] ReadFileImpl(string fn, long maxlen)
    {
        string full = FullSavePath(fn);
        if (!File.Exists(full)) return new byte[100];
        byte[] buf;
        using (var fs = new FileStream(full, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            long target = maxlen > 0 ? Math.Min(maxlen, fs.Length) : fs.Length;
            int n = checked((int)target);
            buf = new byte[n];
            int off = 0;
            while (off < n)
            {
                int r = fs.Read(buf, off, n - off);
                if (r <= 0) break;
                off += r;
            }
            if (off < n)
            {
                var trimmed = new byte[off];
                Buffer.BlockCopy(buf, 0, trimmed, 0, off);
                buf = trimmed;
            }
        }
        if (maxlen <= 0 && fn != null && fn.EndsWith(".dat", StringComparison.OrdinalIgnoreCase))
        {
            if (!IsValidSaveContainer(buf))
            {
                QuarantineCorruptFile(full, fn);
                // Return a 100-byte zero header so SaveMetaInfo::ValidateHeader rejects cleanly without hanging.
                return new byte[100];
            }
        }
        return buf;
    }

    bool WriteFileImpl(string fn, byte[] data)
    {
        if (string.IsNullOrEmpty(fn) || data == null) return false;
        if (shouldSkipWrite != null && shouldSkipWrite(fn))
        {
            Debug.Log("[AokanaMac] preserved freshly imported save on quit: " + fn);
            return true;
        }
        EnsureSaveDir();
        string full = FullSavePath(fn);
        int rc = aokana_atomic_write_file(full, data, data.Length);
        if (rc != 1)
        {
            int errCode = rc < 0 ? -rc : 5;
            aokana_report_save_write_error(fn, errCode);
            return false;
        }
        return true;
    }

    public override IMessage Invoke(IMessage msg)
    {
        var mc = msg as IMethodCallMessage;
        if (mc == null) return null;
        try
        {
            object[] args = mc.Args;
            object ret = null;
            switch (mc.MethodName)
            {
                case "ExistFile":
                    ret = File.Exists(FullSavePath(args != null && args.Length > 0 ? args[0] as string : ""));
                    break;
                case "ReadFile":
                    ret = ReadFileImpl(
                        args != null && args.Length > 0 ? args[0] as string : "",
                        args != null && args.Length > 1 && args[1] is long ? (long)args[1] : 0L);
                    break;
                case "WriteFile":
                    ret = WriteFileImpl(
                        args != null && args.Length > 0 ? args[0] as string : "",
                        args != null && args.Length > 1 ? args[1] as byte[] : null);
                    break;
                case "DeleteFile":
                {
                    string p = FullSavePath(args != null && args.Length > 0 ? args[0] as string : "");
                    if (File.Exists(p)) File.Delete(p);
                    break;
                }
                case "RenameFile":
                {
                    string s = FullSavePath(args != null && args.Length > 0 ? args[0] as string : "");
                    string d = FullSavePath(args != null && args.Length > 1 ? args[1] as string : "");
                    if (aokana_atomic_rename_file(s, d) != 1 && File.Exists(s))
                    {
                        if (File.Exists(d)) File.Delete(d);
                        File.Move(s, d);
                    }
                    break;
                }
                case "GetType":
                    ret = GetProxiedType();
                    break;
                case "ToString":
                    ret = "AokanaSaveDataIoProxy(" + saveDir + ")";
                    break;
                case "GetHashCode":
                    ret = saveDir.GetHashCode();
                    break;
                case "Equals":
                    ret = ReferenceEquals(GetTransparentProxy(), args != null && args.Length > 0 ? args[0] : null);
                    break;
            }
            return new ReturnMessage(ret, null, 0, mc.LogicalCallContext, mc);
        }
        catch (Exception ex)
        {
            return new ReturnMessage(ex, mc);
        }
    }
}

// Defense-in-depth shader fixer: Mount/font already points at the Metal-patched font AssetBundle,
// eliminating boot-time TMP shader ERROR logs. If any custom or fallback AssetBundle ever introduces
// a non-canonical Shader instance, this fixer re-points its Materials to Shader.Find(name) immediately
// on sceneLoaded, on TMP text rebuild, and on a lightweight periodic sweep.
public class AokanaMacShaderFixer : MonoBehaviour
{
    float next;
    bool warned;
    readonly Dictionary<Shader, Shader> canonical = new Dictionary<Shader, Shader>();

    void OnEnable()
    {
        TMPro.TMPro_EventManager.TEXT_CHANGED_EVENT.Add(OnTextChanged);
        SceneManager.sceneLoaded += OnSceneLoaded;
    }

    void OnDisable()
    {
        TMPro.TMPro_EventManager.TEXT_CHANGED_EVENT.Remove(OnTextChanged);
        SceneManager.sceneLoaded -= OnSceneLoaded;
    }

    void OnSceneLoaded(Scene scene, LoadSceneMode mode)
    {
        SweepNow("sceneLoaded:" + scene.name);
    }

    public void SweepNow(string reason)
    {
        int fixedCount = 0;
        foreach (Material m in Resources.FindObjectsOfTypeAll<Material>())
            if (Fix(m)) fixedCount++;
        if (fixedCount > 0)
            Debug.Log("[AokanaMac] re-pointed " + fixedCount + " material(s) to Metal shader (" + reason + ")");
    }

    // Raised at the end of every TextMeshPro mesh rebuild (each frame while text types out), so it stays allocation-free.
    void OnTextChanged(UnityEngine.Object obj)
    {
        var text = obj as TMPro.TMP_Text;
        if (text == null) return;
        try
        {
            int fixedCount = 0;
            foreach (Material m in text.fontSharedMaterials)
                if (Fix(m)) fixedCount++;
            if (fixedCount > 0)
                Debug.Log("[AokanaMac] re-pointed " + fixedCount + " material(s) of text '" + text.name + "' to Metal shader");
        }
        catch (Exception e)
        {
            if (!warned) { warned = true; Debug.LogWarning("[AokanaMac] text hook: " + e); }
        }
    }

    void Update()
    {
        float t = Time.unscaledTime;
        if (t < next) return;
        next = t + (t < 60f ? 1f : 5f);
        SweepNow("periodic");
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

// Handles display changes, interrupt & audio stream recovery, atomic save I/O & hot-import sync,
// SIGTERM graceful save flush + exit(0), CG viewer continuous trackpad panning, IME/hotkey guards,
// and TMP_InputField surrogate safety.
public class AokanaMacRuntime : MonoBehaviour
{
    [DllImport("aokanaproc")] static extern int aokana_poll_display_change();
    [DllImport("aokanaproc")] static extern void aokana_poll_interrupt_state(out int wake, out int focusGen, out int appActive);
    [DllImport("aokanaproc")] static extern void aokana_clamp_window(int center);
    [DllImport("aokanaproc")] static extern int aokana_has_ime_marked_text();
    [DllImport("aokanaproc")] static extern void aokana_set_text_input_focused(int focused);
    [DllImport("aokanaproc")] static extern void aokana_set_continuous_scroll_mode(int enabled);
    [DllImport("aokanaproc")] static extern int aokana_consume_text_edit_action();
    [DllImport("aokanaproc")] static extern int aokana_consume_imported_saves();
    [DllImport("aokanaproc")] static extern int aokana_poll_sigterm();
    [DllImport("aokanaproc")] static extern void aokana_complete_sigterm_flush();

    int lastW, lastH;
    int lastProperFSW, lastProperFSH;
    FullScreenMode lastMode = (FullScreenMode)(-1);
    int lastDisplayGen;
    int lastWakeGen;
    int lastFocusGen;
    int lastTextFocused = -1;
    int lastContinuousScroll = 0;
    float lastImeActiveTime = -10f;
    bool pendingAudioRecover;
    float recoverNotBefore;
    bool reflectionInit;
    bool warnedReflect;
    bool saveIoInstalled;
    bool bootGlobalNormalized;
    bool handlingSigterm;
    bool quittingSession;
    bool protectImportedSlot999;
    int lastAdvLineWhenImported = -1;
    bool wasInGallery;
    bool wasGalleryCharActive;
    int confirmKdownUnheldFrames;
    GameObject lastFocusedInputGo;
    GameObject pendingDeselectInputGo;

    // Cached reflection handles into Assembly-CSharp (zero game binary modification).
    const BindingFlags kAll = BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance | BindingFlags.Static;
    Type engineType;
    Type saveDataIoType;
    Type uiDefContainerType;
    Type videoType;
    FieldInfo fEngineStatic;
    FieldInfo fAllowQuit;
    FieldInfo fSaveData;
    FieldInfo fSaveDataIo;
    FieldInfo fProperFSW;
    FieldInfo fProperFSH;
    FieldInfo fSkipping;
    FieldInfo fSysPause;
    FieldInfo fAChannels;
    FieldInfo fUIFlow;
    FieldInfo fOps;
    FieldInfo fImgTrack;
    FieldInfo fActScr;
    FieldInfo fPrefs;
    FieldInfo fFontLoader;
    FieldInfo fEngineLangStatic;
    PropertyInfo pSysPauseRunning;
    FieldInfo[] saChannelFields;
    FieldInfo fSaBgm;
    FieldInfo fSaMovie;
    FieldInfo fChSource;
    FieldInfo fChStream;
    PropertyInfo pChTargetActive;
    PropertyInfo pChFn;
    MethodInfo mLoadGlobalData;
    MethodInfo mSaveGlobalData;
    MethodInfo mLoadVBookmarkData;
    MethodInfo mSaveFile;
    PropertyInfo pUiMode;
    FieldInfo fUiQ;
    FieldInfo fUiTitleMenu;
    FieldInfo fUiTitleMenuEx;
    FieldInfo fUiSysConfirm;
    FieldInfo fUiGalleryCg;
    FieldInfo fUiGalleryReplay;
    FieldInfo fUiGalleryChar;
    FieldInfo fUiVBookmark;
    FieldInfo fUiSaveUi;
    FieldInfo fGalImgViewObj;
    FieldInfo fConfirmKdown;
    FieldInfo fConfirmCg;
    FieldInfo fTitleGalleryBtn;
    FieldInfo fTitleBgo0;
    FieldInfo fTitleBgo1;
    FieldInfo fTitleBtnGrpCg;
    FieldInfo fOpsFlags;
    MethodInfo mOpBgm;
    MethodInfo mFlagsGetVal;
    MethodInfo mFlagsSetVal;
    FieldInfo fImgTrackStat;
    FieldInfo fScrCurLine;
    FieldInfo fVideoInst;
    PropertyInfo pVideoActive;
    FieldInfo fVideoVplay;
    PropertyInfo pVpIsPlaying;
    MethodInfo mTmpAppendStr;

    readonly HashSet<object> activeChannelSnapshot = new HashSet<object>();
    readonly HashSet<int> hookedInputIds = new HashSet<int>();
    readonly List<TMPro.TMP_InputField> hookedInputs = new List<TMPro.TMP_InputField>();
    readonly Dictionary<int, string> pendingUnpairedSurrogateText = new Dictionary<int, string>();
    bool sanitizingInput;

    void OnEnable()
    {
        lastDisplayGen = aokana_poll_display_change();
        int appActive;
        aokana_poll_interrupt_state(out lastWakeGen, out lastFocusGen, out appActive);
        AudioSettings.OnAudioConfigurationChanged += OnAudioConfigurationChanged;
        SceneManager.sceneLoaded += OnSceneLoaded;
        Application.wantsToQuit += OnApplicationWantsToQuit;
    }

    void OnDisable()
    {
        AudioSettings.OnAudioConfigurationChanged -= OnAudioConfigurationChanged;
        SceneManager.sceneLoaded -= OnSceneLoaded;
        Application.wantsToQuit -= OnApplicationWantsToQuit;
        aokana_set_text_input_focused(0);
        aokana_set_continuous_scroll_mode(0);
    }

    bool IsEngineAllowQuit(object eng)
    {
        return eng != null && fAllowQuit != null && (bool)fAllowQuit.GetValue(eng);
    }

    bool OnApplicationWantsToQuit()
    {
        // Only mark quittingSession=true when the engine has genuinely authorized exit (allowQuit==true) or SIGTERM arrived;
        // if ⌘Q / window-close is vetoed by EngineMain::QuitHandler (allowQuit==false), quittingSession stays false.
        object eng = GetEngine();
        quittingSession = handlingSigterm || IsEngineAllowQuit(eng);
        if (eng != null) ApplyPendingSaveImports(eng);
        return true;
    }

    void OnSceneLoaded(Scene scene, LoadSceneMode mode)
    {
        SweepTmpInputFields();
    }

    public void OnAfterSceneLoad()
    {
        object eng = GetEngine();
        if (eng != null) InstallAtomicSaveIoIfNeeded(eng);
        SweepTmpInputFields();
    }

    // Runs at GUI.depth = -1000 (strictly before UIConfirm::OnGUI at -100, UIGallerySprite::OnGUI at 0,
    // and UIFlow::OnGUI at 10) to block IME composition/post-commit keys (C/E/J/T, Esc, Space, Return, arrows)
    // and modifier-held Return/C/E/J/T KeyUp from triggering unintended UI actions.
    void OnGUI()
    {
        GUI.depth = -1000;
        Event e = Event.current;
        if (e == null) return;
        bool imeNow = !string.IsNullOrEmpty(Input.compositionString) || aokana_has_ime_marked_text() != 0;
        if (imeNow) lastImeActiveTime = Time.unscaledTime;

        if (lastTextFocused == 1) return;

        bool imeRecent = imeNow || (Time.unscaledTime - lastImeActiveTime < 0.25f);
        EventType et = e.type;
        if (et != EventType.KeyUp && et != EventType.KeyDown) return;

        KeyCode kc = e.keyCode;
        if (imeRecent)
        {
            if (IsImeGuardedKey(kc))
            {
                if (et == EventType.KeyUp && IsReturnKey(kc)) ReleaseConfirmKdownIfNeeded(GetEngine());
                e.Use();
                return;
            }
        }

        if (et == EventType.KeyUp)
        {
            bool hasMod = e.command || e.control || e.alt;
            if (hasMod && (kc == KeyCode.C || kc == KeyCode.E || kc == KeyCode.J || kc == KeyCode.T))
            {
                e.Use();
                return;
            }
            if (hasMod && IsReturnKey(kc))
            {
                ReleaseConfirmKdownIfNeeded(GetEngine());
                e.Use();
            }
        }
    }

    static bool IsReturnKey(KeyCode kc)
    {
        return kc == KeyCode.Return || kc == KeyCode.KeypadEnter || kc == (KeyCode)10;
    }

    static bool IsImeGuardedKey(KeyCode kc)
    {
        switch (kc)
        {
            case KeyCode.C:
            case KeyCode.E:
            case KeyCode.J:
            case KeyCode.T:
            case KeyCode.Escape:
            case KeyCode.Space:
            case KeyCode.Return:
            case KeyCode.KeypadEnter:
            case (KeyCode)10:
            case KeyCode.Backspace:
            case KeyCode.UpArrow:
            case KeyCode.DownArrow:
            case KeyCode.LeftArrow:
            case KeyCode.RightArrow:
            case KeyCode.PageUp:
            case KeyCode.PageDown:
                return true;
            default:
                return false;
        }
    }

    // P2-11: Prevent UTF-16 supplementary surrogate pairs from splitting into a lone high surrogate at characterLimit.
    static string StripOrphanSurrogates(string s, int limit)
    {
        if (string.IsNullOrEmpty(s)) return s;
        var sb = new StringBuilder(s.Length);
        for (int i = 0; i < s.Length; i++)
        {
            char c = s[i];
            if (char.IsHighSurrogate(c))
            {
                if (i + 1 < s.Length && char.IsLowSurrogate(s[i + 1]))
                {
                    if (limit > 0 && sb.Length + 2 > limit) break;
                    sb.Append(c);
                    sb.Append(s[i + 1]);
                    i++;
                }
            }
            else if (!char.IsLowSurrogate(c))
            {
                if (limit > 0 && sb.Length + 1 > limit) break;
                sb.Append(c);
            }
        }
        return sb.Length == s.Length ? s : sb.ToString();
    }

    void SanitizeSingleInputField(TMPro.TMP_InputField inp, bool immediate)
    {
        if (sanitizingInput || inp == null) return;
        string val = inp.text;
        int id = inp.GetInstanceID();
        if (string.IsNullOrEmpty(val))
        {
            pendingUnpairedSurrogateText.Remove(id);
            return;
        }
        string clean = StripOrphanSurrogates(val, inp.characterLimit);
        if (ReferenceEquals(clean, val) || clean == val)
        {
            pendingUnpairedSurrogateText.Remove(id);
            return;
        }
        if (!immediate && inp.isFocused)
        {
            // Defer by 1 frame if focused so multi-event surrogate pair delivery is never split mid-pair.
            string prev;
            if (!pendingUnpairedSurrogateText.TryGetValue(id, out prev) || prev != val)
            {
                pendingUnpairedSurrogateText[id] = val;
                return;
            }
        }
        pendingUnpairedSurrogateText.Remove(id);
        sanitizingInput = true;
        try { inp.text = clean; }
        finally { sanitizingInput = false; }
    }

    void HookInputField(TMPro.TMP_InputField inp)
    {
        if (inp == null) return;
        int id = inp.GetInstanceID();
        if (!hookedInputIds.Add(id)) return;
        hookedInputs.Add(inp);

        TMPro.TMP_InputField.OnValidateInput prevValidator = inp.onValidateInput;
        inp.onValidateInput = (string text, int charIndex, char addedChar) =>
        {
            int limit = inp.characterLimit;
            int curLen = text != null ? text.Length : 0;
            if (char.IsHighSurrogate(addedChar))
            {
                if (text != null && charIndex > 0 && charIndex <= curLen && char.IsHighSurrogate(text[charIndex - 1]))
                    return '\0';
                if (limit > 0 && curLen + 2 > limit) return '\0';
            }
            else if (char.IsLowSurrogate(addedChar))
            {
                if (text == null || charIndex <= 0 || charIndex > curLen || !char.IsHighSurrogate(text[charIndex - 1]))
                    return '\0';
                if (charIndex < curLen && char.IsLowSurrogate(text[charIndex])) return '\0';
                if (limit > 0 && curLen + 1 > limit) return '\0';
            }
            else
            {
                if (text != null && charIndex > 0 && charIndex <= curLen && char.IsHighSurrogate(text[charIndex - 1]))
                    return '\0';
                if (limit > 0 && curLen + 1 > limit) return '\0';
            }
            return prevValidator != null ? prevValidator(text, charIndex, addedChar) : addedChar;
        };

        // NOTE: Do NOT run StripOrphanSurrogates inside onValueChanged! On macOS (InPlaceEditing() == true),
        // TMP_InputField::Append(string) calls Insert(highSurrogate) -> SendOnValueChanged() BEFORE Append(lowSurrogate).
        // Stripping inside onValueChanged would erase valid high surrogates mid-pair. Sanitize on onEndEdit & LateUpdate instead.
        inp.onEndEdit.AddListener((string val) => SanitizeSingleInputField(inp, immediate: true));
    }

    void SanitizeHookedInputFields()
    {
        for (int i = hookedInputs.Count - 1; i >= 0; i--)
        {
            TMPro.TMP_InputField inp = hookedInputs[i];
            if (inp == null)
            {
                hookedInputs.RemoveAt(i);
                continue;
            }
            SanitizeSingleInputField(inp, immediate: !inp.isFocused);
        }
    }

    void SweepTmpInputFields()
    {
        foreach (TMPro.TMP_InputField inp in Resources.FindObjectsOfTypeAll<TMPro.TMP_InputField>())
        {
            HookInputField(inp);
        }
    }

    // P2-10: Execute Cut / Copy / Paste / SelectAll triggered by clicking the macOS Chinese Edit menu bar.
    void ProcessQueuedTextEditAction(TMPro.TMP_InputField activeTmp)
    {
        int action = aokana_consume_text_edit_action();
        if (action == 0 || activeTmp == null || !activeTmp.isFocused) return;

        string cur = activeTmp.text ?? string.Empty;
        int a = Mathf.Clamp(activeTmp.selectionStringAnchorPosition, 0, cur.Length);
        int b = Mathf.Clamp(activeTmp.selectionStringFocusPosition, 0, cur.Length);
        int lo = Mathf.Min(a, b);
        int hi = Mathf.Max(a, b);

        switch (action)
        {
            case 1: // Cut
                if (hi > lo && !activeTmp.readOnly)
                {
                    GUIUtility.systemCopyBuffer = cur.Substring(lo, hi - lo);
                    activeTmp.text = cur.Remove(lo, hi - lo);
                    activeTmp.stringPosition = lo;
                    activeTmp.selectionStringAnchorPosition = lo;
                    activeTmp.selectionStringFocusPosition = lo;
                }
                break;
            case 2: // Copy
                if (hi > lo)
                {
                    GUIUtility.systemCopyBuffer = cur.Substring(lo, hi - lo);
                }
                break;
            case 3: // Paste
                if (!activeTmp.readOnly)
                {
                    string clip = GUIUtility.systemCopyBuffer;
                    if (!string.IsNullOrEmpty(clip))
                    {
                        if (mTmpAppendStr == null)
                            mTmpAppendStr = typeof(TMPro.TMP_InputField).GetMethod("Append", kAll, null, new[] { typeof(string) }, null);
                        if (mTmpAppendStr != null)
                        {
                            mTmpAppendStr.Invoke(activeTmp, new object[] { clip });
                        }
                        else
                        {
                            if (hi > lo) cur = cur.Remove(lo, hi - lo);
                            string merged = cur.Insert(Mathf.Clamp(lo, 0, cur.Length), clip);
                            activeTmp.text = StripOrphanSurrogates(merged, activeTmp.characterLimit);
                        }
                    }
                }
                break;
            case 4: // SelectAll
                activeTmp.selectionStringAnchorPosition = 0;
                activeTmp.selectionStringFocusPosition = cur.Length;
                break;
        }
    }

    void UpdateTextInputFocusState()
    {
        int focused = 0;
        TMPro.TMP_InputField focusedTmp = null;
        var es = UnityEngine.EventSystems.EventSystem.current;

        // P2-08: Clear stale EventSystem selection one frame after TMP_InputField loses focus (once Esc/Return is released)
        // so UIGallerySprite::OnGUI stops swallowing Esc and C/E/J/T.
        if (pendingDeselectInputGo != null && es != null)
        {
            bool navHeld = Input.GetKey(KeyCode.Escape) || Input.GetKey(KeyCode.Return) || Input.GetKey(KeyCode.KeypadEnter);
            if (!navHeld)
            {
                if (es.currentSelectedGameObject == pendingDeselectInputGo)
                {
                    var checkTmp = pendingDeselectInputGo.GetComponent<TMPro.TMP_InputField>();
                    if (checkTmp == null || !checkTmp.isFocused)
                    {
                        es.SetSelectedGameObject(null);
                    }
                }
                pendingDeselectInputGo = null;
            }
        }

        if (es != null)
        {
            GameObject sel = es.currentSelectedGameObject;
            if (sel != null)
            {
                var tmpInput = sel.GetComponent<TMPro.TMP_InputField>();
                if (tmpInput != null)
                {
                    HookInputField(tmpInput);
                    if (tmpInput.isFocused)
                    {
                        focused = 1;
                        focusedTmp = tmpInput;
                        lastFocusedInputGo = sel;
                        pendingDeselectInputGo = null;
                    }
                }
                else
                {
                    var uiInput = sel.GetComponent<UnityEngine.UI.InputField>();
                    if (uiInput != null && uiInput.isFocused)
                    {
                        focused = 1;
                        lastFocusedInputGo = sel;
                        pendingDeselectInputGo = null;
                    }
                }
            }
        }

        if (focused != lastTextFocused)
        {
            if (lastTextFocused == 1 && focused == 0 && lastFocusedInputGo != null)
            {
                pendingDeselectInputGo = lastFocusedInputGo;
            }
            lastTextFocused = focused;
            aokana_set_text_input_focused(focused);
        }

        if (focusedTmp != null)
        {
            ProcessQueuedTextEditAction(focusedTmp);
        }
        else
        {
            aokana_consume_text_edit_action();
        }
    }

    void EnsureReflection()
    {
        if (reflectionInit) return;
        reflectionInit = true;
        try
        {
            foreach (Assembly asm in AppDomain.CurrentDomain.GetAssemblies())
            {
                engineType = asm.GetType("EngineMain");
                if (engineType != null) break;
            }
            if (engineType == null) return;
            Assembly gameAsm = engineType.Assembly;

            fEngineStatic = engineType.GetField("engine", kAll);
            fAllowQuit = engineType.GetField("allowQuit", kAll);
            fSaveData = engineType.GetField("savedata", kAll);
            fProperFSW = engineType.GetField("properFSW", kAll);
            fProperFSH = engineType.GetField("properFSH", kAll);
            fSkipping = engineType.GetField("skipping", kAll);
            fSysPause = engineType.GetField("syspause", kAll);
            fAChannels = engineType.GetField("achannels", kAll);
            fUIFlow = engineType.GetField("uiflow", kAll);
            fOps = engineType.GetField("ops", kAll);
            fImgTrack = engineType.GetField("imgtrack", kAll);
            fActScr = engineType.GetField("actscr", kAll);
            fPrefs = engineType.GetField("prefs", kAll);
            fFontLoader = engineType.GetField("fontloader", kAll);
            fEngineLangStatic = engineType.GetField("lang", BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Static);

            saveDataIoType = gameAsm.GetType("SaveDataIO");
            uiDefContainerType = gameAsm.GetType("UIDefContainer");
            videoType = gameAsm.GetType("Video");

            Type sdfType = gameAsm.GetType("SaveDataFile");
            if (sdfType != null)
            {
                fSaveDataIo = sdfType.GetField("io", kAll);
                mLoadGlobalData = sdfType.GetMethod("LoadGlobalData", kAll);
                mSaveGlobalData = sdfType.GetMethod("SaveGlobalData", kAll);
                mLoadVBookmarkData = sdfType.GetMethod("LoadVBookmarkData", kAll);
                mSaveFile = sdfType.GetMethod("SaveFile", kAll, null, new[] { typeof(int) }, null);
            }

            if (fSysPause != null)
                pSysPauseRunning = fSysPause.FieldType.GetProperty("isRunning", kAll);
            if (fAChannels != null)
            {
                saChannelFields = fAChannels.FieldType.GetFields(BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance);
                fSaBgm = fAChannels.FieldType.GetField("bgm", kAll);
                fSaMovie = fAChannels.FieldType.GetField("movie", kAll);
            }
            Type chType = gameAsm.GetType("AudioChannel");
            if (chType != null)
            {
                fChSource = chType.GetField("source", kAll);
                fChStream = chType.GetField("stream", kAll);
                pChTargetActive = chType.GetProperty("targetActive", kAll);
                pChFn = chType.GetProperty("fn", kAll);
            }

            Type uiflowType = gameAsm.GetType("UIFlow");
            if (uiflowType != null)
            {
                pUiMode = uiflowType.GetProperty("mode", kAll);
                fUiQ = uiflowType.GetField("uiQ", kAll);
                fUiTitleMenu = uiflowType.GetField("titleMenu", kAll);
                fUiTitleMenuEx = uiflowType.GetField("titleMenuEx", kAll);
                fUiSysConfirm = uiflowType.GetField("sysConfirm", kAll);
                fUiGalleryCg = uiflowType.GetField("galleryCg", kAll);
                fUiGalleryReplay = uiflowType.GetField("galleryReplay", kAll);
                fUiGalleryChar = uiflowType.GetField("galleryChar", kAll);
                fUiVBookmark = uiflowType.GetField("vbookmark", kAll);
                fUiSaveUi = uiflowType.GetField("saveui", kAll);
            }

            Type uiGalType = gameAsm.GetType("UIGallery");
            if (uiGalType != null) fGalImgViewObj = uiGalType.GetField("imgviewobj", kAll);

            Type uiConfType = gameAsm.GetType("UIConfirm");
            if (uiConfType != null)
            {
                fConfirmKdown = uiConfType.GetField("kdown", kAll);
                fConfirmCg = uiConfType.GetField("cg", kAll);
            }

            Type uiTitleType = gameAsm.GetType("UITitle");
            if (uiTitleType != null)
            {
                fTitleGalleryBtn = uiTitleType.GetField("gallerybtn", kAll);
                fTitleBgo0 = uiTitleType.GetField("bgo0", kAll);
                fTitleBgo1 = uiTitleType.GetField("bgo1", kAll);
                fTitleBtnGrpCg = uiTitleType.GetField("btngrpcg", kAll);
            }

            Type opsType = gameAsm.GetType("ScriptOps");
            if (opsType != null)
            {
                fOpsFlags = opsType.GetField("flags", kAll);
                mOpBgm = opsType.GetMethod("Op_bgm", kAll);
            }
            Type flagsType = gameAsm.GetType("ScriptFlags");
            if (flagsType != null)
            {
                mFlagsGetVal = flagsType.GetMethod("GetVal", kAll);
                mFlagsSetVal = flagsType.GetMethod("SetVal", kAll);
            }

            Type imgTrackType = gameAsm.GetType("ImgTracker");
            if (imgTrackType != null) fImgTrackStat = imgTrackType.GetField("stat", kAll);

            Type scrType = gameAsm.GetType("ScriptAokana");
            if (scrType != null) fScrCurLine = scrType.GetField("scrCurLine", kAll);

            if (videoType != null)
            {
                fVideoInst = videoType.GetField("_inst", kAll);
                pVideoActive = videoType.GetProperty("active", kAll);
                fVideoVplay = videoType.GetField("vplay", kAll);
                if (fVideoVplay != null)
                    pVpIsPlaying = fVideoVplay.FieldType.GetProperty("isPlaying", kAll);
            }
        }
        catch (Exception e)
        {
            if (!warnedReflect) { warnedReflect = true; Debug.LogWarning("[AokanaMac] reflection init: " + e); }
        }
    }

    object GetEngine()
    {
        EnsureReflection();
        return fEngineStatic != null ? fEngineStatic.GetValue(null) : null;
    }

    bool IsSysRunning(object eng)
    {
        if (eng == null || fSysPause == null || pSysPauseRunning == null) return true;
        object sp = fSysPause.GetValue(eng);
        if (sp == null) return true;
        return (bool)pSysPauseRunning.GetValue(sp, null);
    }

    // P1-06 & P2-01: Install atomic + segment-validated SaveDataIO proxy onto EngineMain.engine.savedata.io.
    void InstallAtomicSaveIoIfNeeded(object eng)
    {
        if (saveIoInstalled || eng == null || fSaveData == null || fSaveDataIo == null || saveDataIoType == null) return;
        object sd = fSaveData.GetValue(eng);
        if (sd == null) return;
        try
        {
            string saveDir = Path.GetFullPath(Application.dataPath + "/../SaveData");
            var proxy = new AokanaSaveDataIoProxy(
                saveDataIoType,
                saveDir,
                fn =>
                {
                    if (!protectImportedSlot999 || !string.Equals(fn, "AoKanaExtra2_999.dat", StringComparison.OrdinalIgnoreCase))
                        return false;
                    object curEng = GetEngine();
                    bool isQuitting = quittingSession || handlingSigterm || IsEngineAllowQuit(curEng);
                    if (isQuitting) return true;
                    // An explicit player-initiated Quick Save during normal gameplay supersedes the imported slot 999.
                    protectImportedSlot999 = false;
                    return false;
                });
            fSaveDataIo.SetValue(sd, proxy.GetTransparentProxy());
            saveIoInstalled = true;
            Debug.Log("[AokanaMac] atomic SaveDataIO installed (" + saveDir + ")");
        }
        catch (Exception e)
        {
            saveIoInstalled = true;
            Debug.LogWarning("[AokanaMac] failed installing atomic SaveDataIO: " + e.Message);
        }
    }

    // P2-RT-02: If a Full-CG system.dat has >=150 unlocked IMGT entries while global story-clear flag[10]==0,
    // set flag[10]=1 so Title -> Extra -> Gallery is unlocked without touching normal uncleared player saves.
    void NormalizeFullCgGalleryFlagIfNeeded(object eng)
    {
        if (eng == null || fImgTrack == null || fImgTrackStat == null || fOps == null ||
            fOpsFlags == null || mFlagsGetVal == null || mFlagsSetVal == null) return;
        try
        {
            object it = fImgTrack.GetValue(eng);
            var stat = it != null ? fImgTrackStat.GetValue(it) as IDictionary : null;
            if (stat == null || stat.Count < 150) return;

            int unlocked = 0;
            foreach (DictionaryEntry de in stat)
            {
                if (de.Value is bool && (bool)de.Value) unlocked++;
            }
            if (unlocked < 150) return;

            object ops = fOps.GetValue(eng);
            object flags = ops != null ? fOpsFlags.GetValue(ops) : null;
            if (flags == null) return;

            int curFlag10 = Convert.ToInt32(mFlagsGetVal.Invoke(flags, new object[] { 10, true }), CultureInfo.InvariantCulture);
            if (curFlag10 == 0)
            {
                ParameterInfo[] ps = mFlagsSetVal.GetParameters();
                object valArg = (ps.Length >= 3 && ps[2].ParameterType == typeof(byte)) ? (object)(byte)1 : (object)1;
                mFlagsSetVal.Invoke(flags, new object[] { 10, true, valArg });
                Debug.Log("[AokanaMac] enabled global flag[10]=1 for Full-CG system.dat (" + unlocked + " unlocked entries)");
                RefreshTitleGalleryState(eng);
            }
        }
        catch (Exception e)
        {
            Debug.LogWarning("[AokanaMac] full-CG gallery flag check: " + e.Message);
        }
    }

    void RefreshTitleGalleryState(object eng)
    {
        if (eng == null || fUIFlow == null || fUiTitleMenu == null || fOps == null || fOpsFlags == null || mFlagsGetVal == null) return;
        try
        {
            object uiflow = fUIFlow.GetValue(eng);
            var titleGo = uiflow != null ? fUiTitleMenu.GetValue(uiflow) as GameObject : null;
            if (titleGo == null) return;
            Component uiTitle = titleGo.GetComponent("UITitle");
            if (uiTitle == null) return;

            object ops = fOps.GetValue(eng);
            object flags = ops != null ? fOpsFlags.GetValue(ops) : null;
            if (flags == null) return;
            bool unlocked = Convert.ToInt32(mFlagsGetVal.Invoke(flags, new object[] { 10, true }), CultureInfo.InvariantCulture) == 1;

            if (fTitleGalleryBtn != null)
            {
                var galBtn = fTitleGalleryBtn.GetValue(uiTitle) as UnityEngine.UI.Selectable;
                if (galBtn != null) galBtn.interactable = unlocked;
            }
            if (fTitleBgo0 != null && fTitleBgo1 != null)
            {
                var b0 = fTitleBgo0.GetValue(uiTitle) as GameObject;
                var b1 = fTitleBgo1.GetValue(uiTitle) as GameObject;
                if (b0 != null && b1 != null && titleGo.activeInHierarchy)
                {
                    b0.SetActive(!unlocked);
                    b1.SetActive(unlocked);
                }
            }
        }
        catch { }
    }

    int GetCurScrLine(object eng)
    {
        if (eng == null || fActScr == null || fScrCurLine == null) return -1;
        object scr = fActScr.GetValue(eng);
        return scr != null ? (int)fScrCurLine.GetValue(scr) : -1;
    }

    static Component FindComponentInTree(GameObject root, string typeName)
    {
        if (root == null) return null;
        Component direct = root.GetComponent(typeName);
        if (direct != null) return direct;
        foreach (MonoBehaviour mb in root.GetComponentsInChildren<MonoBehaviour>(true))
        {
            if (mb != null && mb.GetType().Name == typeName)
                return mb;
        }
        return null;
    }

    // P1-05: Hot-load Windows saves imported via menu bar so QuitGame never overwrites them with stale memory,
    // and immediately refresh any open Gallery, Voice Bookmark, or Save/Load UI screen.
    void ApplyPendingSaveImports(object eng)
    {
        if (eng == null || fSaveData == null) return;
        int flags = aokana_consume_imported_saves();
        if (flags == 0) return;

        object sd = fSaveData.GetValue(eng);
        if (sd == null) return;

        bool refreshOpenUi = !quittingSession && !handlingSigterm && !IsEngineAllowQuit(eng);
        object uiflow = fUIFlow != null ? fUIFlow.GetValue(eng) : null;
        bool langChanged = false;

        try
        {
            if ((flags & 1) != 0 && mLoadGlobalData != null)
            {
                int prevLang = fEngineLangStatic != null ? Convert.ToInt32(fEngineLangStatic.GetValue(null), CultureInfo.InvariantCulture) : -1;
                mLoadGlobalData.Invoke(sd, null);
                NormalizeFullCgGalleryFlagIfNeeded(eng);
                RefreshTitleGalleryState(eng);

                if (fPrefs != null && fEngineLangStatic != null)
                {
                    object prefs = fPrefs.GetValue(eng);
                    FieldInfo fSysLang = prefs != null ? prefs.GetType().GetField("sysLang", kAll) : null;
                    object optLang = fSysLang != null ? fSysLang.GetValue(prefs) : null;
                    FieldInfo fOptVal = optLang != null ? optLang.GetType().GetField("value", kAll) : null;
                    if (fOptVal != null)
                    {
                        int newLang = Convert.ToInt32(fOptVal.GetValue(optLang), CultureInfo.InvariantCulture);
                        if (newLang != prevLang)
                        {
                            langChanged = true;
                            fEngineLangStatic.SetValue(null, newLang);
                            if (uiDefContainerType != null)
                            {
                                MethodInfo mReload = uiDefContainerType.GetMethod("ReloadAll", kAll);
                                if (mReload != null) mReload.Invoke(null, null);
                            }
                            if (fFontLoader != null)
                            {
                                object fl = fFontLoader.GetValue(eng);
                                MethodInfo mApplyFont = fl != null ? fl.GetType().GetMethod("ApplyAll", kAll) : null;
                                if (mApplyFont != null) mApplyFont.Invoke(fl, null);
                            }
                        }
                    }
                }

                if (refreshOpenUi && uiflow != null && fUiGalleryCg != null)
                {
                    var galCgGo = fUiGalleryCg.GetValue(uiflow) as GameObject;
                    Component uiGal = FindComponentInTree(galCgGo, "UIGallery");
                    if (uiGal != null && galCgGo != null && galCgGo.activeInHierarchy)
                    {
                        FieldInfo fInitDone = uiGal.GetType().GetField("initdone", kAll);
                        bool initDone = fInitDone == null || (fInitDone.GetValue(uiGal) is bool && (bool)fInitDone.GetValue(uiGal));
                        if (initDone)
                        {
                            MethodInfo mGalRefresh = uiGal.GetType().GetMethod("RefreshUI", kAll, null, new[] { typeof(bool) }, null);
                            if (mGalRefresh != null) mGalRefresh.Invoke(uiGal, new object[] { true });
                        }
                    }
                }
                Debug.Log("[AokanaMac] hot-reloaded imported system.dat into live engine state");
            }

            if (((flags & 2) != 0 || langChanged) && mLoadVBookmarkData != null && uiflow != null && fUiVBookmark != null)
            {
                var vbmGo = fUiVBookmark.GetValue(uiflow) as GameObject;
                Component uiVbm = FindComponentInTree(vbmGo, "UIVBookmark");
                FieldInfo fBmArr = uiVbm != null ? uiVbm.GetType().GetField("bookmarks", kAll) : null;
                if (uiVbm != null && fBmArr != null && fBmArr.GetValue(uiVbm) != null)
                {
                    if ((flags & 2) != 0)
                    {
                        mLoadVBookmarkData.Invoke(sd, null);
                        Debug.Log("[AokanaMac] hot-reloaded imported vbookmark.dat");
                    }
                    if (refreshOpenUi && vbmGo != null && vbmGo.activeInHierarchy)
                    {
                        MethodInfo mVbmRefresh = uiVbm.GetType().GetMethod("RefreshUI", kAll, null, Type.EmptyTypes, null);
                        if (mVbmRefresh != null) mVbmRefresh.Invoke(uiVbm, null);
                    }
                }
            }

            if ((flags & 4) != 0)
            {
                protectImportedSlot999 = true;
                lastAdvLineWhenImported = GetCurScrLine(eng);
            }

            if (refreshOpenUi && ((flags & 8) != 0 || (flags & 4) != 0 || langChanged) && uiflow != null && fUiSaveUi != null)
            {
                var saveuiGo = fUiSaveUi.GetValue(uiflow) as GameObject;
                Component uiLoadSave = FindComponentInTree(saveuiGo, "UILoadSave");
                FieldInfo fItems = uiLoadSave != null ? uiLoadSave.GetType().GetField("items", kAll) : null;
                if (uiLoadSave != null && fItems != null && fItems.GetValue(uiLoadSave) != null)
                {
                    MethodInfo mFindLatest = uiLoadSave.GetType().GetMethod("FindLatestFile", kAll, null, Type.EmptyTypes, null);
                    FieldInfo fLatestIdx = uiLoadSave.GetType().GetField("latestIdx", kAll);
                    if (mFindLatest != null && fLatestIdx != null)
                    {
                        fLatestIdx.SetValue(uiLoadSave, mFindLatest.Invoke(uiLoadSave, null));
                    }
                    if (saveuiGo != null && saveuiGo.activeInHierarchy)
                    {
                        MethodInfo mSaveRefresh = uiLoadSave.GetType().GetMethod("RefreshUI", kAll, null, new[] { typeof(bool) }, null);
                        if (mSaveRefresh != null)
                        {
                            mSaveRefresh.Invoke(uiLoadSave, new object[] { true });
                            Debug.Log("[AokanaMac] refreshed open Save/Load UI for imported slots");
                        }
                    }
                }
            }
        }
        catch (Exception e)
        {
            Debug.LogWarning("[AokanaMac] hot-reload imported saves: " + e.Message);
        }
    }

    // P2-RT-01: Graceful SIGTERM handler — flushes system.dat (and slot 999 in ADV mode) atomically and exits 0.
    void HandleSigtermIfRequested(object eng)
    {
        if (handlingSigterm || aokana_poll_sigterm() == 0) return;
        handlingSigterm = true;
        quittingSession = true;
        Debug.Log("[AokanaMac] SIGTERM received: flushing save data and exiting cleanly");
        try
        {
            if (eng != null)
            {
                InstallAtomicSaveIoIfNeeded(eng);
                ApplyPendingSaveImports(eng);
                if (fAllowQuit != null) fAllowQuit.SetValue(eng, true);
                object sd = fSaveData != null ? fSaveData.GetValue(eng) : null;
                if (sd != null && mSaveGlobalData != null)
                {
                    mSaveGlobalData.Invoke(sd, null);
                }
                if (sd != null && mSaveFile != null && fUIFlow != null && pUiMode != null && !protectImportedSlot999)
                {
                    object uiflow = fUIFlow.GetValue(eng);
                    int mode = uiflow != null ? Convert.ToInt32(pUiMode.GetValue(uiflow, null), CultureInfo.InvariantCulture) : 0;
                    if (mode == 2)
                    {
                        mSaveFile.Invoke(sd, new object[] { 999 });
                    }
                }
            }
        }
        catch (Exception e)
        {
            Debug.LogWarning("[AokanaMac] SIGTERM save flush warning: " + e.Message);
        }
        aokana_complete_sigterm_flush();
        Application.Quit(0);
    }

    GameObject PeekUiTop(object uiflow)
    {
        if (uiflow == null || fUiQ == null) return null;
        object q = fUiQ.GetValue(uiflow);
        if (q == null) return null;
        PropertyInfo pCount = q.GetType().GetProperty("Count", kAll);
        if (pCount != null && (int)pCount.GetValue(q, null) <= 0) return null;
        MethodInfo mPeek = q.GetType().GetMethod("Peek", kAll);
        return mPeek != null ? mPeek.Invoke(q, null) as GameObject : null;
    }

    // P1-02 & P2-07 & P2-11: Track Gallery states for continuous CG scroll, Sprite input sweep, and Title BGM stop-fade race recovery.
    void UpdateGalleryAndInputHooks(object eng)
    {
        if (eng == null || fUIFlow == null) return;
        object uiflow = fUIFlow.GetValue(eng);
        if (uiflow == null) return;

        var galCgGo = fUiGalleryCg != null ? fUiGalleryCg.GetValue(uiflow) as GameObject : null;
        var galReplayGo = fUiGalleryReplay != null ? fUiGalleryReplay.GetValue(uiflow) as GameObject : null;
        var galCharGo = fUiGalleryChar != null ? fUiGalleryChar.GetValue(uiflow) as GameObject : null;

        bool cgActive = galCgGo != null && galCgGo.activeInHierarchy;
        bool replayActive = galReplayGo != null && galReplayGo.activeInHierarchy;
        bool charActive = galCharGo != null && galCharGo.activeInHierarchy;

        // P2-11: Sweep TMP_InputFields whenever Sprite Viewer activates
        if (charActive && !wasGalleryCharActive)
        {
            SweepTmpInputFields();
        }
        wasGalleryCharActive = charActive;

        // P1-02: Enable smooth continuous trackpad + momentum scrolling while viewing a full-screen CG image
        int wantContinuous = 0;
        if (cgActive && fGalImgViewObj != null)
        {
            Component uiGal = galCgGo.GetComponent("UIGallery");
            var imgViewObj = uiGal != null ? fGalImgViewObj.GetValue(uiGal) as GameObject : null;
            if (imgViewObj != null && imgViewObj.activeInHierarchy)
            {
                wantContinuous = 1;
            }
        }
        if (wantContinuous != lastContinuousScroll)
        {
            lastContinuousScroll = wantContinuous;
            aokana_set_continuous_scroll_mode(wantContinuous);
        }

        // P2-07: Recover Title BGM when exiting Music Gallery during the 100ms BgmStop fade-out window
        bool inGalleryNow = cgActive || replayActive || charActive;
        if (wasInGallery && !inGalleryNow && pUiMode != null && fOps != null && mOpBgm != null && fAChannels != null && fSaBgm != null)
        {
            int mode = Convert.ToInt32(pUiMode.GetValue(uiflow, null), CultureInfo.InvariantCulture);
            GameObject top = PeekUiTop(uiflow);
            var titleGo = fUiTitleMenu != null ? fUiTitleMenu.GetValue(uiflow) as GameObject : null;
            var titleExGo = fUiTitleMenuEx != null ? fUiTitleMenuEx.GetValue(uiflow) as GameObject : null;
            if (mode == 1 && (top == titleGo || top == titleExGo))
            {
                bool titleTransitioning = false;
                if (titleGo != null && fTitleBtnGrpCg != null)
                {
                    Component uiTitle = titleGo.GetComponent("UITitle");
                    var cg = uiTitle != null ? fTitleBtnGrpCg.GetValue(uiTitle) as CanvasGroup : null;
                    if (cg != null && !cg.interactable) titleTransitioning = true;
                }
                if (!titleTransitioning)
                {
                    object sac = fAChannels.GetValue(eng);
                    object bgmCh = sac != null ? fSaBgm.GetValue(sac) : null;
                    if (bgmCh != null)
                    {
                        string fn = pChFn != null ? (pChFn.GetValue(bgmCh, null) as string) : null;
                        bool targetActive = pChTargetActive != null && (bool)pChTargetActive.GetValue(bgmCh, null);
                        var src = fChSource != null ? fChSource.GetValue(bgmCh) as AudioSource : null;
                        if (fn != "EX2_TLBGM" || !targetActive || src == null || !src.isPlaying)
                        {
                            object ops = fOps.GetValue(eng);
                            if (ops != null) mOpBgm.Invoke(ops, new object[] { "EX2_TLBGM", 0, -1f, 1f });
                        }
                    }
                }
            }
        }
        wasInGallery = inGalleryNow;
    }

    // P2-09: Prevent UIConfirm::cg.interactable from locking false if Return KeyUp was lost across focus switch.
    void ReleaseConfirmKdownIfNeeded(object eng)
    {
        if (eng == null || fUIFlow == null || fUiSysConfirm == null || fConfirmKdown == null || fConfirmCg == null) return;
        object uiflow = fUIFlow.GetValue(eng);
        var confGo = uiflow != null ? fUiSysConfirm.GetValue(uiflow) as GameObject : null;
        if (confGo == null || !confGo.activeInHierarchy) return;
        Component uiConfirm = confGo.GetComponent("UIConfirm");
        if (uiConfirm == null) return;
        if ((bool)fConfirmKdown.GetValue(uiConfirm))
        {
            fConfirmKdown.SetValue(uiConfirm, false);
            var cg = fConfirmCg.GetValue(uiConfirm) as CanvasGroup;
            if (cg != null) cg.interactable = true;
            confirmKdownUnheldFrames = 0;
        }
    }

    void MonitorConfirmKdownState(object eng)
    {
        if (eng == null || fUIFlow == null || fUiSysConfirm == null || fConfirmKdown == null || fConfirmCg == null) return;
        object uiflow = fUIFlow.GetValue(eng);
        var confGo = uiflow != null ? fUiSysConfirm.GetValue(uiflow) as GameObject : null;
        if (confGo == null || !confGo.activeInHierarchy)
        {
            confirmKdownUnheldFrames = 0;
            return;
        }
        Component uiConfirm = confGo.GetComponent("UIConfirm");
        if (uiConfirm == null || !(bool)fConfirmKdown.GetValue(uiConfirm))
        {
            confirmKdownUnheldFrames = 0;
            return;
        }
        bool retHeld = Input.GetKey(KeyCode.Return) || Input.GetKey(KeyCode.KeypadEnter) || Input.GetKey((KeyCode)10);
        if (retHeld)
        {
            confirmKdownUnheldFrames = 0;
        }
        else if (++confirmKdownUnheldFrames >= 2)
        {
            // Normal KeyUp runs in OnGUI on frame 1 after GetKey turns false; >=2 frames means KeyUp was lost.
            ReleaseConfirmKdownIfNeeded(eng);
        }
    }

    // Track ONLY channels that are currently active (targetActive && isPlaying). AudioChannel::Stop() keeps
    // source and stream non-null while setting targetActive=false, so stopped channels must be evicted immediately.
    void SnapshotPlayingChannels(object eng)
    {
        if (eng == null || fAChannels == null || saChannelFields == null || fChSource == null || fChStream == null) return;
        object sac = fAChannels.GetValue(eng);
        if (sac == null) return;
        for (int i = 0; i < saChannelFields.Length; i++)
        {
            object ch = saChannelFields[i].GetValue(sac);
            if (ch == null) continue;
            var src = fChSource.GetValue(ch) as AudioSource;
            object stream = fChStream.GetValue(ch);
            bool targetActive = pChTargetActive != null && (bool)pChTargetActive.GetValue(ch, null);
            if (src != null && stream != null && targetActive && src.isPlaying)
                activeChannelSnapshot.Add(ch);
            else
                activeChannelSnapshot.Remove(ch);
        }
    }

    void OnAudioConfigurationChanged(bool deviceWasChanged)
    {
        Debug.Log("[AokanaMac] audio configuration changed (deviceWasChanged=" + deviceWasChanged + ")");
        object eng = GetEngine();
        if (eng != null && IsSysRunning(eng))
        {
            RecoverStreamingAudio(eng, forceAllTargetActive: deviceWasChanged);
        }
        else
        {
            pendingAudioRecover = true;
            recoverNotBefore = Time.unscaledTime + 0.1f;
        }
    }

    static int ReadStreamIntMember(Type st, object stream, string name)
    {
        FieldInfo fi = st.GetField(name, kAll);
        if (fi != null) return Convert.ToInt32(fi.GetValue(stream), CultureInfo.InvariantCulture);
        PropertyInfo pi = st.GetProperty(name, kAll);
        if (pi != null) return Convert.ToInt32(pi.GetValue(stream, null), CultureInfo.InvariantCulture);
        return 0;
    }

    void RecoverStreamingAudio(object eng, bool forceAllTargetActive)
    {
        if (eng == null || fAChannels == null || saChannelFields == null || fChSource == null || fChStream == null) return;
        object sac = fAChannels.GetValue(eng);
        if (sac == null) return;

        int recovered = 0;
        for (int i = 0; i < saChannelFields.Length; i++)
        {
            object ch = saChannelFields[i].GetValue(sac);
            if (ch == null) continue;
            var src = fChSource.GetValue(ch) as AudioSource;
            object stream = fChStream.GetValue(ch);
            if (src == null || stream == null) continue;

            // Never resurrect a channel that the game explicitly stopped (targetActive == false).
            bool targetActive = pChTargetActive != null && (bool)pChTargetActive.GetValue(ch, null);
            if (!targetActive)
            {
                activeChannelSnapshot.Remove(ch);
                continue;
            }
            bool wasPlaying = activeChannelSnapshot.Contains(ch);
            if (!forceAllTargetActive)
            {
                if (!wasPlaying || src.isPlaying) continue;
            }
            else
            {
                if (!wasPlaying && !src.isPlaying && !src.loop) continue;
            }

            try
            {
                Type st = stream.GetType();
                FieldInfo fDisposed = st.GetField("disposed", kAll);
                if (fDisposed != null && (bool)fDisposed.GetValue(stream)) continue;

                PropertyInfo pPos = st.GetProperty("pos", kAll);
                int pos = pPos != null ? (int)pPos.GetValue(stream, null) : 0;
                int samples = ReadStreamIntMember(st, stream, "samples");
                int channels = ReadStreamIntMember(st, stream, "channels");
                int freq = ReadStreamIntMember(st, stream, "freq");

                // Do not replay non-looping one-shots/voices that already reached EOF.
                if (!src.loop && samples > 0 && pos >= samples) continue;
                if (pos < 0) pos = 0;
                // OpusStream::_pos increments monotonically across loops; wrap modulo samples to resume seamlessly.
                if (samples > 0 && pos >= samples) pos = pos % samples;

                bool loop = src.loop;
                float vol = src.volume;
                float pan = src.panStereo;
                AudioClip oldClip = src.clip;
                // Stop the old clip BEFORE seeking the shared stream decoder.
                src.Stop();
                src.clip = null;

                AudioClip newClip = null;
                FieldInfo fUnderPos = st.GetField("_pos", kAll);
                FieldInfo fCurSample = st.GetField("cursample", kAll);

                // P1-04: For non-looping voices/SFX mid-playback (pos > 0), create a streaming AudioClip of exact
                // remaining length (samples - pos) so isPlaying ends immediately at EOF without trailing dead silence
                // (VorbisStream) or looping back to sample 0 (OpusStream).
                if (!loop && pos > 0 && samples > pos && channels > 0 && freq > 0)
                {
                    if (pPos != null && pPos.CanWrite) pPos.SetValue(stream, pos, null);
                    if (fUnderPos != null) fUnderPos.SetValue(stream, pos);
                    if (fCurSample != null) fCurSample.SetValue(stream, (long)pos * channels);
                    var pcmCb = Delegate.CreateDelegate(typeof(AudioClip.PCMReaderCallback), stream, "Read", false, false)
                                as AudioClip.PCMReaderCallback;
                    if (pcmCb != null)
                    {
                        newClip = AudioClip.Create(string.Empty, samples - pos, channels, freq, true, pcmCb);
                    }
                }

                if (newClip == null)
                {
                    MethodInfo mGetClip = st.GetMethod("GetAudioClip", kAll, null, new[] { typeof(int) }, null);
                    if (mGetClip != null)
                    {
                        newClip = mGetClip.Invoke(stream, new object[] { pos }) as AudioClip;
                        if (fUnderPos != null) fUnderPos.SetValue(stream, pos);
                        if (fCurSample != null && channels > 0) fCurSample.SetValue(stream, (long)pos * channels);
                    }
                }

                if (newClip == null)
                {
                    if (oldClip != null) UnityEngine.Object.Destroy(oldClip);
                    continue;
                }
                src.clip = newClip;
                src.loop = loop;
                src.volume = vol;
                src.panStereo = pan;
                src.Play();
                if (oldClip != null && oldClip != newClip) UnityEngine.Object.Destroy(oldClip);
                activeChannelSnapshot.Add(ch);
                recovered++;
            }
            catch (Exception e)
            {
                Debug.LogWarning("[AokanaMac] audio stream recovery failed: " + e.Message);
            }
        }

        // P2-07: Resume OP/ED VideoPlayer companion AudioSource (achannels.movie, stream == null) after CoreAudio reset.
        if (forceAllTargetActive && fSaMovie != null && fVideoInst != null && pVideoActive != null && fVideoVplay != null && pVpIsPlaying != null)
        {
            try
            {
                object vid = fVideoInst.GetValue(null);
                if (vid != null && (bool)pVideoActive.GetValue(vid, null))
                {
                    object vp = fVideoVplay.GetValue(vid);
                    if (vp != null && (bool)pVpIsPlaying.GetValue(vp, null))
                    {
                        object movieCh = fSaMovie.GetValue(sac);
                        var movieSrc = movieCh != null ? fChSource.GetValue(movieCh) as AudioSource : null;
                        if (movieSrc != null && !movieSrc.isPlaying)
                        {
                            movieSrc.Play();
                            recovered++;
                        }
                    }
                }
            }
            catch (Exception e)
            {
                Debug.LogWarning("[AokanaMac] movie audio recovery failed: " + e.Message);
            }
        }

        if (recovered > 0)
            Debug.Log("[AokanaMac] recovered " + recovered + " streaming audio channel(s)");
    }

    void RefreshDisplayMetrics(object eng)
    {
        Resolution cur = Screen.currentResolution;
        if (eng != null && fProperFSW != null && fProperFSH != null && cur.width > 0 && cur.height > 0)
        {
            fProperFSW.SetValue(eng, cur.width);
            fProperFSH.SetValue(eng, cur.height);
            // P1-01: Deduplicate identical properFS resolution logs.
            if (cur.width != lastProperFSW || cur.height != lastProperFSH)
            {
                lastProperFSW = cur.width;
                lastProperFSH = cur.height;
                Debug.Log("[AokanaMac] refreshed display metrics: properFS=" + cur.width + "x" + cur.height);
            }
        }
        if (Screen.fullScreen)
        {
            if (cur.width > 0 && cur.height > 0 && (Screen.width != cur.width || Screen.height != cur.height))
                Screen.SetResolution(cur.width, cur.height, Screen.fullScreenMode);
        }
        else
        {
            aokana_clamp_window(0);
        }
    }

    void Update()
    {
        object eng = GetEngine();
        if (!handlingSigterm) quittingSession = IsEngineAllowQuit(eng);
        if (eng != null)
        {
            InstallAtomicSaveIoIfNeeded(eng);
            if (!bootGlobalNormalized)
            {
                bootGlobalNormalized = true;
                NormalizeFullCgGalleryFlagIfNeeded(eng);
            }
            ApplyPendingSaveImports(eng);
            if (protectImportedSlot999 && GetCurScrLine(eng) != lastAdvLineWhenImported)
            {
                protectImportedSlot999 = false;
            }
        }

        HandleSigtermIfRequested(eng);
        if (handlingSigterm) return;

        UpdateTextInputFocusState();
        if (!string.IsNullOrEmpty(Input.compositionString)) lastImeActiveTime = Time.unscaledTime;

        UpdateGalleryAndInputHooks(eng);
        MonitorConfirmKdownState(eng);

        // 1. Track screen mode/size changes and enforce windowed visibleFrame clamping & centering.
        if (Screen.width != lastW || Screen.height != lastH || Screen.fullScreenMode != lastMode)
        {
            bool wasFS = lastMode != (FullScreenMode)(-1) && lastMode != FullScreenMode.Windowed;
            bool nowWin = Screen.fullScreenMode == FullScreenMode.Windowed;
            lastW = Screen.width; lastH = Screen.height; lastMode = Screen.fullScreenMode;
            Debug.Log("[AokanaMac] screen " + lastW + "x" + lastH + " " + lastMode);
            if (nowWin) aokana_clamp_window(wasFS ? 1 : 0);
        }

        // 2. Multi-display / backing-scale change refresh.
        int dgen = aokana_poll_display_change();
        if (dgen != lastDisplayGen)
        {
            lastDisplayGen = dgen;
            RefreshDisplayMetrics(eng);
        }

        // 3. Interrupt recovery (focus loss, wake from sleep, CoreAudio hot-swap).
        int wgen, fgen, appActive;
        aokana_poll_interrupt_state(out wgen, out fgen, out appActive);
        if (fgen != lastFocusGen)
        {
            lastFocusGen = fgen;
            if (appActive == 0)
            {
                // Prevent stuck Ctrl-hold skip mode and stuck UIConfirm Return key when switching away via ⌘Tab.
                if (eng != null && fSkipping != null) fSkipping.SetValue(eng, false);
                ReleaseConfirmKdownIfNeeded(eng);
                if (eng != null && IsSysRunning(eng)) SnapshotPlayingChannels(eng);
            }
            else
            {
                ReleaseConfirmKdownIfNeeded(eng);
                // Returning from background: verify active streaming audio didn't stall while inactive.
                if (eng != null && IsSysRunning(eng))
                    RecoverStreamingAudio(eng, forceAllTargetActive: false);
            }
        }
        if (wgen != lastWakeGen)
        {
            lastWakeGen = wgen;
            pendingAudioRecover = true;
            recoverNotBefore = Time.unscaledTime + 0.25f;
        }
        if (pendingAudioRecover && Time.unscaledTime >= recoverNotBefore)
        {
            if (eng != null && IsSysRunning(eng))
            {
                pendingAudioRecover = false;
                RecoverStreamingAudio(eng, forceAllTargetActive: true);
            }
        }
        else if (!pendingAudioRecover && eng != null && IsSysRunning(eng))
        {
            SnapshotPlayingChannels(eng);
        }
    }

    void LateUpdate()
    {
        if (handlingSigterm || quittingSession) return;
        SanitizeHookedInputFields();
    }
}
