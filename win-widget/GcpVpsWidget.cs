// GcpVpsWidget - Windows system-tray traffic gauge for gcp-free-vps-kit.
// Mirrors the macOS menu-bar widget: egress used / 200 GiB quota, average
// egress speed, gross cost estimate, red-line health, warn/trip alerts.
//
// Data source: mac-widget/scripts/collect_status.py executed in WSL via
// win-widget/scripts/collect.sh (which also applies PROXY_URL).
// Compiled with the built-in .NET Framework csc.exe - no SDK required.

using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

namespace GcpVpsWidget
{
    internal sealed class StatusData
    {
        public string updated_at;
        public string project_id;
        public string zone;
        public string instance_name;
        public string vm_status;
        public object health_ok;   // JSON bool or 0/1 depending on collector path
        public object[] alerts;
        public object[] errors;
        public double? used_gib;
        public long? used_bytes;
        public double? warn_gib;
        public double? limit_gib;
        public double? free_pool_gib;
        public double? days_until_utc_reset;
        public double? est_total_gross_usd;
        public object warned;
        public object tripped;
        public object guard_active;
        public object xui_active;
    }

    internal sealed class Settings
    {
        public string distro = "Ubuntu-22.04";
        public string repo = "/root/gcp-free-vps-kit";
        public int pollSeconds = 120;
    }

    internal static class Program
    {
        [STAThread]
        private static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new WidgetContext());
        }
    }

    internal sealed class WidgetContext : ApplicationContext
    {
        private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string RunName = "GcpVpsWidget";

        private readonly NotifyIcon _notify;
        private readonly Control _sync;   // hidden control: thread-marshal target
        private readonly System.Windows.Forms.Timer _timer;
        private readonly Settings _settings;
        private readonly string _settingsPath;
        private bool _polling;
        private StatusData _last;
        private string _lastError = "尚未获取数据";
        private long? _prevBytes;
        private DateTime _prevTime;
        private double? _avgRateBps;   // egress bytes/sec averaged between polls
        private bool _wasWarned;
        private bool _wasTripped;

        public WidgetContext()
        {
            _settingsPath = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "GcpVpsWidget", "settings.json");
            _settings = LoadSettings();

            _sync = new Control();
            var forceHandle = _sync.Handle; // created on the UI thread, so Invoke works

            _notify = new NotifyIcon
            {
                Visible = true,
                ContextMenuStrip = BuildMenu(),
                Text = "GCP VPS: 正在获取数据..."
            };
            _notify.DoubleClick += (s, e) => { Poll(); ShowSummaryBalloon(); };
            UpdateIcon(null, State.Idle);

            _timer = new System.Windows.Forms.Timer { Interval = Math.Max(30, _settings.pollSeconds) * 1000 };
            _timer.Tick += (s, e) => Poll();
            _timer.Start();

            // First poll shortly after startup so the tray shows data quickly.
            var startup = new System.Windows.Forms.Timer { Interval = 3000 };
            startup.Tick += (s, e) => { startup.Stop(); Poll(); };
            startup.Start();
        }

        private enum State { Ok, Warn, Tripped, Error, Idle }

        private Icon _currentIcon;

        // ------------------------------------------------------------ settings
        private Settings LoadSettings()
        {
            try
            {
                if (File.Exists(_settingsPath))
                {
                    var json = File.ReadAllText(_settingsPath);
                    var s = new JavaScriptSerializer().Deserialize<Settings>(json);
                    if (s != null && !string.IsNullOrWhiteSpace(s.repo)) return s;
                }
            }
            catch { }
            return new Settings();
        }

        private void SaveSettings()
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(_settingsPath));
                File.WriteAllText(_settingsPath, new JavaScriptSerializer().Serialize(_settings));
            }
            catch { }
        }

        // ---------------------------------------------------------------- menu
        private ContextMenuStrip BuildMenu()
        {
            var menu = new ContextMenuStrip();

            var refresh = new ToolStripMenuItem("立即刷新");
            refresh.Click += (s, e) => Poll();

            var autostart = new ToolStripMenuItem("开机自启") { Checked = IsAutoStart() };
            autostart.Click += (s, e) =>
            {
                SetAutoStart(!autostart.Checked);
                autostart.Checked = IsAutoStart();
            };

            var openDir = new ToolStripMenuItem("打开设置目录");
            openDir.Click += (s, e) =>
            {
                Directory.CreateDirectory(Path.GetDirectoryName(_settingsPath));
                Process.Start("explorer.exe", Path.GetDirectoryName(_settingsPath));
            };

            var about = new ToolStripMenuItem("关于");
            about.Click += (s, e) => ShowSummaryBalloon();

            var exitItem = new ToolStripMenuItem("退出");
            exitItem.Click += (s, e) => Quit();

            menu.Items.Add(refresh);
            menu.Items.Add(autostart);
            menu.Items.Add(openDir);
            menu.Items.Add(about);
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add(exitItem);
            return menu;
        }

        private static bool IsAutoStart()
        {
            using (var key = Registry.CurrentUser.OpenSubKey(RunKey, false))
            {
                return key != null && key.GetValue(RunName) != null;
            }
        }

        private static void SetAutoStart(bool enable)
        {
            using (var key = Registry.CurrentUser.OpenSubKey(RunKey, true))
            {
                if (key == null) return;
                if (enable) key.SetValue(RunName, Application.ExecutablePath);
                else key.DeleteValue(RunName, false);
            }
        }

        private void Quit()
        {
            _timer.Stop();
            _notify.Visible = false;
            _notify.Dispose();
            _sync.Dispose();
            Application.Exit();
        }

        // ---------------------------------------------------------------- data
        private void Poll()
        {
            if (_polling) return;
            _polling = true;
            Task.Run(() =>
            {
                try
                {
                    PollBody();
                }
                catch (Exception ex)
                {
                    // Never swallow: surface every failure into last_error.txt.
                    try { File.WriteAllText(Path.Combine(Path.GetDirectoryName(_settingsPath), "last_error.txt"),
                        DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "\nUNHANDLED: " + ex); } catch { }
                }
                finally
                {
                    _polling = false;
                }
            });
        }

        private void PollBody()
        {
            Heartbeat("start");
            StatusData data = null;
            string err = null;
            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = "wsl.exe",
                    Arguments = string.Format("-d {0} -e bash \"{1}/win-widget/scripts/collect.sh\" \"{1}\"",
                        _settings.distro, _settings.repo),
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    StandardOutputEncoding = Encoding.UTF8,
                    StandardErrorEncoding = Encoding.UTF8
                };
                Heartbeat("process-starting");
                using (var proc = Process.Start(psi))
                {
                    Heartbeat("process-started");
                    var stdout = Task.Run(() => proc.StandardOutput.ReadToEnd());
                    var stderr = Task.Run(() => proc.StandardError.ReadToEnd());
                    if (!Task.WaitAll(new Task[] { stdout, stderr }, TimeSpan.FromSeconds(90)))
                    {
                        try { proc.Kill(); } catch { }
                        throw new TimeoutException("collect.sh timed out after 90s");
                    }
                    Heartbeat("streams-done");
                    proc.WaitForExit();
                    string json = FindJson(stdout.Result);
                    if (json == null)
                        throw new Exception("no JSON in collector output: " + stderr.Result);
                    data = new JavaScriptSerializer().Deserialize<StatusData>(json);
                    Heartbeat("deserialized");
                }
            }
            catch (Exception ex)
            {
                err = ex.Message;
            }

            try
            {
                _sync.BeginInvoke(new MethodInvoker(() => Synchronize(data, err)));
                Heartbeat("marshalled");
            }
            catch (Exception ex)
            {
                try { File.WriteAllText(Path.Combine(Path.GetDirectoryName(_settingsPath), "last_error.txt"),
                    DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "\nMARSHAL FAIL: " + ex); } catch { }
            }
        }

        private void Heartbeat(string step)
        {
            try
            {
                var dir = Path.GetDirectoryName(_settingsPath);
                Directory.CreateDirectory(dir);
                File.WriteAllText(Path.Combine(dir, "poll_trace.txt"),
                    DateTime.Now.ToString("HH:mm:ss.fff") + " " + step);
            }
            catch { }
        }

        private static string FindJson(string stdout)
        {
            if (string.IsNullOrEmpty(stdout)) return null;
            int start = stdout.IndexOf('{');
            int end = stdout.LastIndexOf('}');
            if (start < 0 || end <= start) return null;
            return stdout.Substring(start, end - start + 1);
        }

        private void Synchronize(StatusData data, string err)
        {
            Heartbeat("sync-enter");
            try
            {
                SynchronizeBody(data, err);
            }
            catch (Exception ex)
            {
                try { File.WriteAllText(Path.Combine(Path.GetDirectoryName(_settingsPath), "last_error.txt"),
                    DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "\nUI THREAD: " + ex); } catch { }
            }
        }

        private void SynchronizeBody(StatusData data, string err)
        {
            if (_sync.InvokeRequired) { _sync.BeginInvoke(new MethodInvoker(() => Synchronize(data, err))); return; }

            if (err != null)
            {
                _lastError = err;
                UpdateIcon(null, State.Error);
                WriteStateFile(null, err);
                return;
            }

            var now = DateTime.Now;
            if (data.used_bytes.HasValue)
            {
                if (_prevBytes.HasValue && _prevBytes.Value >= 0 && now > _prevTime)
                {
                    double dt = (now - _prevTime).TotalSeconds;
                    double db = data.used_bytes.Value - _prevBytes.Value;
                    if (dt > 0 && db >= 0) _avgRateBps = db / dt;
                }
                _prevBytes = data.used_bytes.Value;
                _prevTime = now;
            }

            _last = data;
            _lastError = null;

            double? pct = (data.used_gib.HasValue && data.limit_gib.GetValueOrDefault(200) > 0)
                ? data.used_gib.Value / data.limit_gib.Value * 100.0
                : (double?)null;

            var state = State.Ok;
            if (Truthy(data.tripped)) state = State.Tripped;
            else if (Truthy(data.warned) || (pct ?? 0) >= 95.0) state = State.Warn;
            if (data.errors != null && data.errors.Length > 0 && data.used_gib == null) state = State.Error;
            UpdateIcon(pct, state);

            if (Truthy(data.warned) && !_wasWarned && !Truthy(data.tripped))
                Balloon("流量预警", "已用 " + F1(data.used_gib) + " GiB，接近 " + F0(data.warn_gib) + " GiB 预警线。");
            if (Truthy(data.tripped) && !_wasTripped)
                Balloon("流量熔断", "已用 " + F1(data.used_gib) + " GiB 超过 " + F0(data.limit_gib) + " GiB，代理已自动停止，下个计费月（太平洋时间 1 号）自动恢复。");
            _wasWarned = Truthy(data.warned);
            _wasTripped = Truthy(data.tripped);
            WriteStateFile(data, null);
        }

        // JSON mixes real booleans (health_ok) with 0/1 ints (warned/tripped).
        private static bool Truthy(object o)
        {
            if (o == null) return false;
            if (o is bool) return (bool)o;
            try { return Convert.ToInt32(o) != 0; } catch { return false; }
        }

        // Debug/inspection aid: mirror the latest state next to settings.json.
        private void WriteStateFile(StatusData data, string err)
        {
            try
            {
                var dir = Path.GetDirectoryName(_settingsPath);
                Directory.CreateDirectory(dir);
                if (err != null)
                {
                    File.WriteAllText(Path.Combine(dir, "last_error.txt"),
                        DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "\n" + err);
                    return;
                }
                File.Delete(Path.Combine(dir, "last_error.txt"));
                var ser = new JavaScriptSerializer();
                File.WriteAllText(Path.Combine(dir, "last.json"), ser.Serialize(data));
            }
            catch { }
        }


        // ---------------------------------------------------------------- view
        private void UpdateIcon(double? pct, State state)
        {
            if (_sync.InvokeRequired) { _sync.BeginInvoke(new MethodInvoker(() => UpdateIcon(pct, state))); return; }

            var old = _currentIcon;
            _currentIcon = BuildIcon(pct, state);
            _notify.Icon = _currentIcon;
            _notify.Text = Truncate(BuildTooltip(pct, state), 63); // NotifyIcon.Text < 64 chars
            if (old != null) old.Dispose();
        }

        private string BuildTooltip(double? pct, State state)
        {
            var sb = new StringBuilder();
            sb.Append("☁ ");
            if (state == State.Error) { sb.Append("获取失败: ").Append(Truncate(_lastError, 30)); return sb.ToString(); }
            if (_last != null && _last.used_gib.HasValue)
            {
                sb.Append(F1(_last.used_gib)).Append("/").Append(F0(_last.limit_gib)).Append("G(").Append(F1(pct)).Append("%)");
            }
            else sb.Append("暂无流量数据");
            if (_avgRateBps.HasValue) sb.Append(" 均速").Append(FmtRate(_avgRateBps.Value));
            if (_last != null && _last.est_total_gross_usd.HasValue) sb.Append(" $").Append(_last.est_total_gross_usd.Value.ToString("0.00"));
            sb.Append((_last != null && Truthy(_last.health_ok)) ? " OK" : " 告警");
            if (_last != null && Truthy(_last.tripped)) sb.Append(" 熔断");
            sb.Append(" ").Append(DateTime.Now.ToString("HH:mm"));
            return Truncate(sb.ToString(), 63);
        }

        private void ShowSummaryBalloon()
        {
            var title = "GCP VPS 状态";
            var body = new StringBuilder();
            if (_last == null && _lastError != null)
            {
                body.Append("数据获取失败：").Append(_lastError);
            }
            else if (_last != null)
            {
                body.Append("已用 ").Append(F1(_last.used_gib)).Append(" / ").Append(F0(_last.limit_gib)).Append(" GiB");
                if (_last.days_until_utc_reset.HasValue) body.Append("，重置还剩 ").Append(_last.days_until_utc_reset.Value.ToString("0.0")).Append(" 天");
                if (_avgRateBps.HasValue) body.Append("\n出口均速 ").Append(FmtRate(_avgRateBps.Value));
                if (_last.est_total_gross_usd.HasValue) body.Append("\n本月毛费用预估 $").Append(_last.est_total_gross_usd.Value.ToString("0.00"));
                body.Append("\n红线体检：").Append(Truthy(_last.health_ok) ? "通过" : "有告警");
                if (_last.alerts != null && _last.alerts.Length > 0)
                    body.Append("\n").Append(string.Join("\n", Array.ConvertAll(_last.alerts, o => "· " + o)));
                if (_last.errors != null && _last.errors.Length > 0)
                    body.Append("\n错误：").Append(Array.ConvertAll(_last.errors, o => o.ToString())[0]);
                body.Append("\n更新于 ").Append(_last.updated_at);
            }
            else body.Append("正在获取数据...");
            Balloon(title, body.ToString());
        }

        private void Balloon(string title, string body)
        {
            _notify.BalloonTipTitle = Truncate(title, 60);
            _notify.BalloonTipText = Truncate(body, 240);
            _notify.ShowBalloonTip(8000);
        }

        // ---------------------------------------------------------------- icon
        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool DestroyIcon(IntPtr handle);

        private Icon BuildIcon(double? pct, State state)
        {
            int size = SystemInformation.SmallIconSize.Width;
            if (size < 16) size = 16;
            using (var bmp = new Bitmap(size, size))
            using (var g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.Clear(Color.FromArgb(24, 27, 34));

                Color fill;
                switch (state)
                {
                    case State.Warn: fill = Color.FromArgb(230, 145, 56); break;
                    case State.Tripped: fill = Color.FromArgb(214, 69, 65); break;
                    case State.Error: fill = Color.FromArgb(110, 118, 129); break;
                    default: fill = Color.FromArgb(46, 160, 103); break;
                }

                if (pct.HasValue && state != State.Error && state != State.Idle)
                {
                    double p = Math.Max(0, Math.Min(100, pct.Value)) / 100.0;
                    int barH = (int)Math.Round((size - 4) * p);
                    using (var brush = new SolidBrush(fill))
                        g.FillRectangle(brush, 2, size - 2 - barH, size - 4, barH);
                    // percent digits above the bar
                    using (var font = new Font("Segoe UI", size >= 24 ? 9f : 6.5f, FontStyle.Bold))
                    using (var brush = new SolidBrush(Color.White))
                    {
                        var text = ((int)Math.Round(p * 100)).ToString();
                        var sz = g.MeasureString(text, font);
                        g.DrawString(text, font, brush, (size - sz.Width) / 2, Math.Max(0, size - 4 - barH - sz.Height + 2));
                    }
                }
                else
                {
                    using (var font = new Font("Segoe UI", size >= 24 ? 14f : 10f, FontStyle.Bold))
                    using (var brush = new SolidBrush(fill))
                    {
                        var mark = state == State.Error ? "!" : (state == State.Idle ? "-" : "?");
                        var sz = g.MeasureString(mark, font);
                        g.DrawString(mark, font, brush, (size - sz.Width) / 2, (size - sz.Height) / 2);
                    }
                }

                IntPtr hIcon = bmp.GetHicon();
                // FromHandle does not copy: clone first, then free the raw handle.
                Icon icon = (Icon)Icon.FromHandle(hIcon).Clone();
                DestroyIcon(hIcon);
                return icon;
            }
        }

        // ------------------------------------------------------------- helpers
        private static string F1(double? v) { return v.HasValue ? v.Value.ToString("0.0") : "--"; }
        private static string F0(double? v) { return v.HasValue ? v.Value.ToString("0") : "--"; }

        private static string FmtRate(double bps)
        {
            if (bps >= 1048576) return (bps / 1048576).ToString("0.0") + " MB/s";
            if (bps >= 1024) return (bps / 1024).ToString("0.0") + " KB/s";
            return ((int)bps) + " B/s";
        }

        private static string Truncate(string s, int max)
        {
            if (string.IsNullOrEmpty(s)) return s;
            return s.Length <= max ? s : s.Substring(0, max - 1) + "…";
        }
    }
}
