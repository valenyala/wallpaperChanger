#Requires -Version 5.1
<#
.SYNOPSIS
    Builds WallpaperSaver.scr - a multi-monitor slideshow screensaver.
.DESCRIPTION
    Unlike the built-in Photos screensaver (which covers only one display),
    WallpaperSaver opens one fullscreen slideshow window per monitor. Each
    monitor uses the folder saved for it by WallpaperUI (ui-settings.json);
    monitors without a saved folder fall back to the DefaultFolder in
    saver-settings.json. Register it with Set-Screensaver.ps1.

    A .scr is just a renamed .exe that honors the screensaver command lines:
      /s            run fullscreen (what Windows invokes on idle)
      /p <hwnd>     draw the small preview inside the Screen Saver dialog
      /c            show config info (settings live in the json files)
      /w [folder] [seconds]   windowed debug mode: small non-topmost windows,
                    auto-exits after ~3 image changes, logs picks to
                    %LOCALAPPDATA%\wallpaperChanger\saver-debug.log
.EXAMPLE
    .\Build-WallpaperSaver.ps1
#>
[CmdletBinding()]
param(
    [Alias('h')][switch] $Help,
    [Parameter(ValueFromRemainingArguments = $true)] $Rest
)

if ($Help -or ($Rest -contains '--help') -or ($Rest -contains '-h')) {
    @'
Build-WallpaperSaver.ps1 - compile WallpaperSaver.scr, a multi-monitor slideshow screensaver.

The .scr shows a shuffled slideshow on EVERY monitor at once (the built-in Photos
screensaver only covers one). Per-monitor folders come from the Wallpaper UI's saved
settings; Set-Screensaver.ps1 registers the .scr and writes the fallback config.

USAGE
    .\Build-WallpaperSaver.ps1
'@
    return
}

# The screensaver. Same IDesktopWallpaper interop as WallpaperEngine.psm1 (exact
# vtable order; see the module) - used here only to map each WinForms Screen back
# to its monitor device path, so ui-settings.json folders apply per monitor.
# Compiled by PS 5.1's CodeDom, so the source must stay C# 5 (no $"", no ?.).
$saverSource = @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace WallpaperSaver
{
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }

    [ComImport, Guid("B92B56A9-8B55-4E14-9A89-0199BBB6F93B"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDesktopWallpaper
    {
        void SetWallpaper([MarshalAs(UnmanagedType.LPWStr)] string monitorID,
                          [MarshalAs(UnmanagedType.LPWStr)] string wallpaper);
        [return: MarshalAs(UnmanagedType.LPWStr)]
        string GetWallpaper([MarshalAs(UnmanagedType.LPWStr)] string monitorID);
        [return: MarshalAs(UnmanagedType.LPWStr)]
        string GetMonitorDevicePathAt(uint monitorIndex);
        uint GetMonitorDevicePathCount();
        RECT GetMonitorRECT([MarshalAs(UnmanagedType.LPWStr)] string monitorID);
    }

    static class Native
    {
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
        [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hWnd, out RECT rect);
        [DllImport("user32.dll")] public static extern IntPtr SetParent(IntPtr child, IntPtr parent);
        [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int index);
        [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int index, int value);
        [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
        public const int GWL_STYLE = -16;
        public const int WS_CHILD = 0x40000000;
    }

    class MonitorInfo { public string Id; public int Left; public int Top; }

    static class DesktopMonitors
    {
        // Maps each attached monitor to its device path + top-left corner.
        // GetMonitorRECT throws for detached monitors; skip those.
        public static List<MonitorInfo> GetMonitors()
        {
            List<MonitorInfo> list = new List<MonitorInfo>();
            try
            {
                Type t = Type.GetTypeFromCLSID(new Guid("C2CF3110-460E-4fc1-B9D0-8A1C0C9CC4BD"));
                IDesktopWallpaper dw = (IDesktopWallpaper)Activator.CreateInstance(t);
                uint n = dw.GetMonitorDevicePathCount();
                for (uint i = 0; i < n; i++)
                {
                    try
                    {
                        string id = dw.GetMonitorDevicePathAt(i);
                        RECT r = dw.GetMonitorRECT(id);
                        MonitorInfo mi = new MonitorInfo();
                        mi.Id = id; mi.Left = r.Left; mi.Top = r.Top;
                        list.Add(mi);
                    }
                    catch { }
                }
            }
            catch { }
            return list;
        }
    }

    class Config
    {
        public string DefaultFolder;
        public int IntervalSeconds = 10;
        public Dictionary<string, string> MonitorFolders = new Dictionary<string, string>();

        public static string Dir
        {
            get
            {
                return Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    "wallpaperChanger");
            }
        }

        public static Config Load()
        {
            Config c = new Config();
            JavaScriptSerializer js = new JavaScriptSerializer();
            try
            {
                string p = Path.Combine(Dir, "saver-settings.json");
                if (File.Exists(p))
                {
                    Dictionary<string, object> d =
                        js.Deserialize<Dictionary<string, object>>(File.ReadAllText(p));
                    object v;
                    if (d != null && d.TryGetValue("DefaultFolder", out v) && v is string)
                        c.DefaultFolder = (string)v;
                    if (d != null && d.TryGetValue("IntervalSeconds", out v))
                        c.IntervalSeconds = Convert.ToInt32(v);
                }
            }
            catch { }
            try
            {
                // Reuse the folders the Wallpaper UI saved per monitor. The Include
                // flag is ignored: it means "rotate this monitor's wallpaper", not
                // "blank this monitor's screensaver".
                string p = Path.Combine(Dir, "ui-settings.json");
                if (File.Exists(p))
                {
                    Dictionary<string, object> d =
                        js.Deserialize<Dictionary<string, object>>(File.ReadAllText(p));
                    if (d != null)
                    {
                        foreach (KeyValuePair<string, object> kv in d)
                        {
                            Dictionary<string, object> m = kv.Value as Dictionary<string, object>;
                            if (m == null) continue;
                            object f;
                            if (m.TryGetValue("Folder", out f) && f is string && ((string)f).Length > 0)
                                c.MonitorFolders[kv.Key] = (string)f;
                        }
                    }
                }
            }
            catch { }
            return c;
        }

        public string FolderFor(Rectangle screenBounds, List<MonitorInfo> monitors)
        {
            foreach (MonitorInfo m in monitors)
            {
                if (m.Left == screenBounds.Left && m.Top == screenBounds.Top)
                {
                    string f;
                    if (MonitorFolders.TryGetValue(m.Id, out f) && Directory.Exists(f)) return f;
                    break;
                }
            }
            if (DefaultFolder != null && Directory.Exists(DefaultFolder)) return DefaultFolder;
            return null;
        }
    }

    // Same idea as Get-NextWallpaper in the module, minus on-disk state (a
    // screensaver session is ephemeral): shuffle everything into a queue, hand
    // out one per call, rescan + reshuffle when empty, never repeat the last
    // image across the reshuffle boundary.
    class ShuffleBag
    {
        public static readonly string[] Exts = { ".jpg", ".jpeg", ".png", ".bmp" };
        static readonly Random Rng = new Random();   // shared: per-instance seeds collide
        readonly string folder;
        // Non-null only when this screen shares its folder with another screen:
        // a fixed slice of the folder's images (computed once in RunSaver, split
        // across the sharing screens) that this bag reshuffles from instead of
        // rescanning the whole folder - see RunSaver's per-folder grouping.
        readonly List<string> fixedPool;
        readonly List<string> queue = new List<string>();
        string last;

        public string Folder { get { return folder; } }
        public ShuffleBag(string folder, List<string> fixedPool)
        {
            this.folder = folder;
            this.fixedPool = fixedPool;
        }

        public string Next()
        {
            if (queue.Count == 0) Refill();
            if (queue.Count == 0) return null;
            string pick = queue[0];
            queue.RemoveAt(0);
            last = pick;
            return pick;
        }

        void Refill()
        {
            List<string> files;
            if (fixedPool != null)
            {
                files = new List<string>(fixedPool);
            }
            else
            {
                files = new List<string>();
                try
                {
                    foreach (string f in Directory.GetFiles(folder))
                    {
                        string ext = Path.GetExtension(f).ToLowerInvariant();
                        if (Array.IndexOf(Exts, ext) >= 0) files.Add(f);
                    }
                }
                catch { return; }
            }
            Shuffle(files);
            if (files.Count > 1 && files[0] == last)
            {
                int j = Rng.Next(1, files.Count);
                string t = files[0]; files[0] = files[j]; files[j] = t;
            }
            queue.AddRange(files);
        }

        public static void Shuffle(List<string> files)
        {
            for (int i = files.Count - 1; i > 0; i--)
            {
                int j = Rng.Next(i + 1);
                string t = files[i]; files[i] = files[j]; files[j] = t;
            }
        }
    }

    class SaverForm : Form
    {
        // Baseline for "did the mouse really move" is captured on the FIRST mouse
        // event, not at startup: Cursor.Position read before the first window
        // exists is in a different (pre-DPI-init) coordinate space, which made the
        // first event look like a huge jump and killed the saver instantly.
        static Point startCursor;
        static bool cursorCaptured;

        const int FadeMs = 400;   // crossfade duration between images

        readonly int screenIndex;
        readonly bool interactive;   // false in /w debug mode: no input-exit
        ShuffleBag bag;
        Image current;
        Image fadingOut;
        System.Diagnostics.Stopwatch fadeWatch;
        Timer fadeTimer;
        string message;

        public SaverForm(int screenIndex, Rectangle bounds, string folder, List<string> fixedPool, int intervalSeconds, bool interactive)
        {
            this.screenIndex = screenIndex;
            this.interactive = interactive;
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint |
                     ControlStyles.OptimizedDoubleBuffer, true);
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            Bounds = bounds;
            BackColor = Color.Black;
            if (interactive) { TopMost = true; ShowInTaskbar = false; }

            if (folder == null)
            {
                message = "No image folder configured for this screen.\r\n" +
                          "Set folders in WallpaperUI or run Set-Screensaver.ps1 -DefaultFolder <path>.";
            }
            else
            {
                bag = new ShuffleBag(folder, fixedPool);
                LoadInitial();
                Timer timer = new Timer();
                timer.Interval = Math.Max(1, intervalSeconds) * 1000;
                timer.Tick += delegate { Advance(0); };
                timer.Start();
            }
        }

        // The very first image, loaded synchronously before Show(): there's no
        // fade to protect (StartFade no-ops when fadingOut is null) and the form
        // has no window handle yet for BeginInvoke, so this can't be async.
        void LoadInitial()
        {
            for (int attempt = 0; attempt < 5; attempt++)
            {
                string path = bag.Next();
                if (path == null)
                {
                    message = "No images (.jpg .jpeg .png .bmp) in\r\n" + bag.Folder;
                    break;
                }
                try
                {
                    using (Image raw = Image.FromStream(new MemoryStream(File.ReadAllBytes(path))))
                    {
                        current = RenderCover(raw, ClientSize);
                    }
                    message = null;
                    Program.DebugLog("screen " + screenIndex + " -> " + path);
                    break;
                }
                catch { }
            }
        }

        // Decoding a 4K wallpaper (File.ReadAllBytes + Image.FromStream) and then
        // resampling it with HighQualityBicubic can together take hundreds of ms;
        // doing that on the UI thread stalls WM_PAINT/WM_TIMER for every monitor's
        // form (one shared message loop), so the crossfade timer never gets to
        // paint its in-between frames and the swap looks instant. Do both the
        // decode AND the one-time cover-fill resize on a threadpool thread, and
        // marshal back only an already-sized bitmap that OnPaint can blit as-is -
        // repeating a full HQ resize on every fade frame was the other half
        // of the stutter.
        void Advance(int attempt)
        {
            if (attempt >= 5) return;
            string path = bag.Next();
            if (path == null)
            {
                message = "No images (.jpg .jpeg .png .bmp) in\r\n" + bag.Folder;
                Invalidate();
                return;
            }
            Size targetSize = ClientSize;
            System.Threading.ThreadPool.QueueUserWorkItem(delegate
            {
                Bitmap scaled = null;
                try
                {
                    // Load via MemoryStream so the file on disk is never locked.
                    using (Image raw = Image.FromStream(new MemoryStream(File.ReadAllBytes(path))))
                    {
                        scaled = RenderCover(raw, targetSize);
                    }
                }
                catch { }
                try
                {
                    if (IsHandleCreated && !IsDisposed)
                    {
                        BeginInvoke(new MethodInvoker(delegate
                        {
                            if (scaled != null)
                            {
                                StartFade(scaled);
                                message = null;
                                Program.DebugLog("screen " + screenIndex + " -> " + path);
                                Invalidate();
                            }
                            else
                            {
                                Advance(attempt + 1);
                            }
                        }));
                    }
                }
                catch { }
            });
        }

        // Cover-fill: scale so the image fills the whole target with no gaps,
        // keeping aspect ratio (no stretch), cropping whatever overflows past
        // each edge. Math.Max (not Min) is what makes it "cover" instead of
        // "fit" - GDI+ simply doesn't render the parts of the scaled image that
        // fall outside the target-sized bitmap, so no explicit clip is needed.
        static Bitmap RenderCover(Image src, Size target)
        {
            Bitmap bmp = new Bitmap(Math.Max(1, target.Width), Math.Max(1, target.Height));
            using (Graphics g = Graphics.FromImage(bmp))
            {
                g.Clear(Color.Black);
                float scale = Math.Max((float)target.Width / src.Width, (float)target.Height / src.Height);
                int w = (int)(src.Width * scale), h = (int)(src.Height * scale);
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.DrawImage(src, (target.Width - w) / 2, (target.Height - h) / 2, w, h);
            }
            return bmp;
        }

        // Crossfades from whatever is showing now to `next` (already scaled to
        // cover ClientSize) over FadeMs. The outgoing bitmap is kept alive (as
        // fadingOut) until the fade timer finishes painting it at alpha 0.
        void StartFade(Image next)
        {
            if (fadingOut != null) fadingOut.Dispose();
            fadingOut = current;
            current = next;
            if (fadingOut == null) return;   // first image on this screen: show instantly

            fadeWatch = System.Diagnostics.Stopwatch.StartNew();
            if (fadeTimer == null)
            {
                fadeTimer = new Timer();
                // 120fps target (1000/120 = 8.33ms). Windows clamps WM_TIMER to a
                // 10ms floor (USER_TIMER_MINIMUM) regardless of what's requested
                // below that, so this actually ticks at ~100fps, same as asking
                // for 10 - it's the practical ceiling for a message-loop Timer.
                fadeTimer.Interval = 8;
                fadeTimer.Tick += delegate { TickFade(); };
            }
            fadeTimer.Start();
        }

        void TickFade()
        {
            if (fadeWatch.ElapsedMilliseconds >= FadeMs)
            {
                fadeTimer.Stop();
                if (fadingOut != null) { fadingOut.Dispose(); fadingOut = null; }
            }
            Invalidate();
        }

        // img is already pre-rendered at ClientSize (cover-filled, no black
        // bars) - just an alpha blit, no per-frame resampling.
        void DrawCovered(Graphics g, Image img, float opacity)
        {
            if (opacity >= 0.999f)
            {
                g.DrawImage(img, 0, 0);
                return;
            }
            if (opacity <= 0f) return;
            ColorMatrix cm = new ColorMatrix();
            cm.Matrix33 = opacity;
            using (ImageAttributes ia = new ImageAttributes())
            {
                ia.SetColorMatrix(cm, ColorMatrixFlag.Default, ColorAdjustType.Bitmap);
                g.DrawImage(img, new Rectangle(0, 0, img.Width, img.Height), 0, 0, img.Width, img.Height,
                    GraphicsUnit.Pixel, ia);
            }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Color.Black);
            float alpha = 1f;
            if (fadingOut != null && fadeWatch != null)
            {
                alpha = (float)fadeWatch.ElapsedMilliseconds / FadeMs;
                if (alpha > 1f) alpha = 1f;
                if (alpha < 0f) alpha = 0f;
                DrawCovered(g, fadingOut, 1f - alpha);
            }
            if (current != null)
            {
                DrawCovered(g, current, alpha);
            }
            else if (message != null)
            {
                using (Font f = new Font("Segoe UI", 14f))
                using (Brush b = new SolidBrush(Color.Gray))
                using (StringFormat sf = new StringFormat())
                {
                    sf.Alignment = StringAlignment.Center;
                    sf.LineAlignment = StringAlignment.Center;
                    g.DrawString(message, f, b, ClientRectangle, sf);
                }
            }
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            if (!interactive) return;
            Program.DebugLog("exit: keydown " + e.KeyCode + " on screen " + screenIndex);
            Application.Exit();
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            if (!interactive) return;
            Program.DebugLog("exit: mousedown " + e.Button + " on screen " + screenIndex);
            Application.Exit();
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            if (!interactive) return;
            // The cursor always jitters a pixel or two when the saver starts;
            // only real movement (> 8 px from where it began) should exit.
            Point p = Cursor.Position;
            if (!cursorCaptured) { startCursor = p; cursorCaptured = true; return; }
            if (Math.Abs(p.X - startCursor.X) > 8 || Math.Abs(p.Y - startCursor.Y) > 8)
            {
                Program.DebugLog("exit: mousemove " + startCursor + " -> " + p + " on screen " + screenIndex);
                Application.Exit();
            }
        }
    }

    // The tiny live thumbnail inside the Screen Saver control-panel dialog.
    class PreviewForm : Form
    {
        readonly IntPtr parent;

        public PreviewForm(IntPtr parentHwnd)
        {
            parent = parentHwnd;
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint |
                     ControlStyles.OptimizedDoubleBuffer, true);
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            BackColor = Color.Black;
            RECT r;
            Native.GetClientRect(parentHwnd, out r);
            Native.SetWindowLong(Handle, Native.GWL_STYLE,
                Native.GetWindowLong(Handle, Native.GWL_STYLE) | Native.WS_CHILD);
            Native.SetParent(Handle, parentHwnd);
            Bounds = new Rectangle(0, 0, r.Right, r.Bottom);
            // The dialog destroys the parent without closing us; poll and bail.
            Timer t = new Timer();
            t.Interval = 1000;
            t.Tick += delegate { if (!Native.IsWindow(parent)) Application.Exit(); };
            t.Start();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Color.Black);
            using (Font f = new Font("Segoe UI", 7f))
            using (Brush b = new SolidBrush(Color.White))
            using (StringFormat sf = new StringFormat())
            {
                sf.Alignment = StringAlignment.Center;
                sf.LineAlignment = StringAlignment.Center;
                g.DrawString("Slideshow on\r\nevery monitor", f, b, ClientRectangle, sf);
            }
        }
    }

    static class Program
    {
        public static string DebugLogPath;   // set only in /w debug mode

        public static void DebugLog(string line)
        {
            if (DebugLogPath == null) return;
            try
            {
                File.AppendAllText(DebugLogPath,
                    DateTime.Now.ToString("HH:mm:ss.f") + " " + line + Environment.NewLine);
            }
            catch { }
        }

        [STAThread]
        static void Main(string[] args)
        {
            // Per-monitor DPI awareness so Screen.AllScreens and window bounds are
            // physical pixels, matching IDesktopWallpaper's monitor RECTs.
            bool dpiOk = false;
            try { dpiOk = Native.SetProcessDpiAwarenessContext(new IntPtr(-4)); } // PER_MONITOR_AWARE_V2
            catch { }
            if (!dpiOk) { try { Native.SetProcessDPIAware(); } catch { } }
            Application.EnableVisualStyles();

            // Opt-in diagnostics for any mode (the /w flow enables it regardless).
            if (Environment.GetEnvironmentVariable("WALLPAPERSAVER_DEBUG") == "1")
            {
                DebugLogPath = Path.Combine(Config.Dir, "saver-debug.log");
                DebugLog("--- start: args [" + string.Join(" ", args) + "]");
            }

            // Windows invokes: /s (run), /p <hwnd> (preview), /c[:hwnd] (configure).
            string mode = "/c", tail = null;
            if (args.Length > 0)
            {
                string a = args[0].Trim().ToLowerInvariant();
                if (a.Length >= 2) mode = a.Substring(0, 2);
                if (a.Length > 3 && a[2] == ':') tail = a.Substring(3);
                else if (args.Length > 1) tail = args[1];
            }

            switch (mode)
            {
                case "/s":
                    RunSaver(false, null, 0);
                    break;
                case "/w":   // windowed debug: /w [folder] [seconds]
                    DebugLogPath = Path.Combine(Config.Dir, "saver-debug.log");
                    try
                    {
                        Directory.CreateDirectory(Config.Dir);
                        File.WriteAllText(DebugLogPath, "");
                    }
                    catch { DebugLogPath = null; }
                    int secs = 0;
                    if (args.Length > 2) int.TryParse(args[2], out secs);
                    RunSaver(true, args.Length > 1 ? args[1] : null, secs);
                    break;
                case "/p":
                    long hwnd;
                    if (tail != null && long.TryParse(tail, out hwnd) && hwnd != 0)
                        Application.Run(new PreviewForm(new IntPtr(hwnd)));
                    break;
                default:
                    MessageBox.Show(
                        "Multi-monitor slideshow screensaver (wallpaperChanger).\r\n\r\n" +
                        "Per-screen folders come from the Wallpaper UI's saved settings:\r\n" +
                        "  %LOCALAPPDATA%\\wallpaperChanger\\ui-settings.json\r\n" +
                        "Fallback folder and per-image seconds:\r\n" +
                        "  %LOCALAPPDATA%\\wallpaperChanger\\saver-settings.json\r\n\r\n" +
                        "Configure with Set-Screensaver.ps1 in the wallpaperChanger folder.",
                        "WallpaperSaver", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    break;
            }
        }

        static void RunSaver(bool windowed, string overrideFolder, int overrideIntervalSeconds)
        {
            Config cfg = Config.Load();
            List<MonitorInfo> monitors = DesktopMonitors.GetMonitors();
            int interval = overrideIntervalSeconds > 0 ? overrideIntervalSeconds : cfg.IntervalSeconds;
            if (interval < 1) interval = 10;

            if (!windowed) Cursor.Hide();

            Screen[] screens = Screen.AllScreens;
            string[] folders = new string[screens.Length];
            for (int i = 0; i < screens.Length; i++)
                folders[i] = overrideFolder != null ? overrideFolder : cfg.FolderFor(screens[i].Bounds, monitors);

            // All screens run in this one process, so screens sharing a folder can
            // split its (full, unrestricted) image list between them up front,
            // instead of each independently shuffling the whole folder - see
            // ShuffleBag's fixedPool. Screens with a folder nobody else uses keep
            // scanning the directory fresh on every reshuffle (fixedPool == null).
            Dictionary<string, List<int>> byFolder = new Dictionary<string, List<int>>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < screens.Length; i++)
            {
                if (folders[i] == null) continue;
                string full;
                try { full = Path.GetFullPath(folders[i]); } catch { full = folders[i]; }
                List<int> idxs;
                if (!byFolder.TryGetValue(full, out idxs)) { idxs = new List<int>(); byFolder[full] = idxs; }
                idxs.Add(i);
            }

            List<string>[] pools = new List<string>[screens.Length];
            foreach (KeyValuePair<string, List<int>> kv in byFolder)
            {
                List<int> idxs = kv.Value;
                if (idxs.Count < 2) continue;   // not shared: ShuffleBag rescans the folder itself

                List<string> files = new List<string>();
                try
                {
                    foreach (string f in Directory.GetFiles(kv.Key))
                    {
                        string ext = Path.GetExtension(f).ToLowerInvariant();
                        if (Array.IndexOf(ShuffleBag.Exts, ext) >= 0) files.Add(f);
                    }
                }
                catch { }
                if (files.Count < idxs.Count) continue;   // not enough images to give everyone a slice

                ShuffleBag.Shuffle(files);
                for (int i = 0; i < idxs.Count; i++) pools[idxs[i]] = new List<string>();
                for (int i = 0; i < files.Count; i++) pools[idxs[i % idxs.Count]].Add(files[i]);
            }

            int j = 0;
            foreach (Screen s in screens)
            {
                string folder = folders[j];
                Rectangle bounds = windowed
                    ? new Rectangle(60 + j * 80, 60 + j * 80, 480, 270)
                    : s.Bounds;
                int idx = j;
                SaverForm f = new SaverForm(j, bounds, folder, pools[j], interval, !windowed);
                f.FormClosed += delegate { DebugLog("form closed: screen " + idx); Application.Exit(); };
                f.Show();
                j++;
            }

            if (windowed)
            {
                DebugLog("windowed run: " + screens.Length + " screen(s), interval " + interval + "s");
                Timer quit = new Timer();
                quit.Interval = (interval * 3 + 3) * 1000;
                quit.Tick += delegate { Application.Exit(); };
                quit.Start();
            }

            Application.Run();
        }
    }
}
'@

$scrPath = Join-Path $PSScriptRoot 'WallpaperSaver.scr'
$exeTmp  = Join-Path $PSScriptRoot 'WallpaperSaver.build.exe'

# Add-Type -OutputType WindowsApplication only produces a real Windows-subsystem
# (no-console) .exe under Windows PowerShell (.NET Framework). PowerShell 7 (Core)
# rejects that output type, so relaunch this script under powershell.exe there.
if ($PSVersionTable.PSEdition -eq 'Core') {
    Write-Host 'Building under Windows PowerShell (5.1) for a no-console .scr...'
    $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath
    return
}

# Compile to a .exe first (the compiler wants a known extension), then rename:
# a .scr is byte-for-byte a .exe.
Add-Type -TypeDefinition $saverSource -Language CSharp `
    -OutputAssembly $exeTmp -OutputType WindowsApplication `
    -ReferencedAssemblies 'System.Windows.Forms', 'System.Drawing', 'System.Web.Extensions'

Move-Item -LiteralPath $exeTmp -Destination $scrPath -Force

Write-Host "Built $scrPath"
Write-Host 'Register it as the active screensaver with: .\Set-Screensaver.ps1'
