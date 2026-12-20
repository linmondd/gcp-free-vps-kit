// GcpVpsWidget - Windows system-tray traffic gauge for gcp-free-vps-kit.
// Mirrors the macOS menu-bar widget: egress used / 200 GiB quota, average
// egress speed, gross cost estimate, red-line health, warn/trip alerts.
//
// Data source: mac-widget/scripts/collect_status.py executed in WSL via
// win-widget/scripts/collect.sh (which also applies PROXY_URL).
// Compiled with the built-in .NET Framework csc.exe - no SDK required.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

namespace GcpVpsWidget
{
    internal sealed class StatusData
    {
        public string updated_at;
        public string month_utc;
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
        public string billing_source;
        public string billing_currency;
        public double? billing_gross_cost;
        public double? billing_free_tier_credit;
        public double? billing_promotion_credit;
        public double? billing_net_cost;
        public object calibration_active;
        public string calibration_cutoff_date;
        public double? calibrated_pool_used_gib;
        public double? exempt_hit_gib;
        public double? shared_extra_gib;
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

    internal sealed class AlertState
    {
        public string month = "";
        public bool warned;
        public bool tripped;
    }

    internal static class Program
    {
        [STAThread]
        private static void Main()
        {
            bool createdNew;
            using (var mutex = new Mutex(true, @"Local\GcpVpsWidget_SingleInstance", out createdNew))
            {
                if (!createdNew) return;
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new WidgetContext());
            }
        }
    }

    internal sealed class WidgetContext : ApplicationContext
    {
        private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string RunName = "GcpVpsWidget";
        private static readonly char[] ForbiddenChars = new char[] { '"', '\'', '\r', '\n', ';', '&', '|', '`', '$' };

        private readonly NotifyIcon _notify;
        private readonly ContextMenuStrip _menu;
        private readonly Control _sync;   // hidden control: thread-marshal target
        private readonly System.Windows.Forms.Timer _timer;
        private readonly System.Windows.Forms.Timer _startupTimer;
        private readonly Settings _settings;
        private readonly string _settingsPath;
        private readonly string _alertStatePath;
        private readonly string _configError;
        private AlertState _alertState;
        private volatile bool _disposing;
        private bool _polling;
        private StatusData _last;
        private string _lastError = "尚未获取数据";
        private long? _prevBytes;
        private DateTime _prevTime;
        private double? _avgRateBps;   // egress bytes/sec averaged between polls

        public WidgetContext()
        {
            var dataDir = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "GcpVpsWidget");
            _settingsPath = Path.Combine(dataDir, "settings.json");
            _alertStatePath = Path.Combine(dataDir, "alert_state.json");
            string cfgErr;
            _settings = LoadSettings(out cfgErr);
            _configError = cfgErr;
            _settings.pollSeconds = Math.Max(30, Math.Min(3600, _settings.pollSeconds));
            _alertState = LoadAlertState();

            _sync = new Control();
            var forceHandle = _sync.Handle; // created on the UI thread, so Invoke works

            _menu = BuildMenu();
            _notify = new NotifyIcon
            {
                Visible = true,
                ContextMenuStrip = _menu,
                Text = "GCP VPS 监控：正在首次拉取..."
            };
            _notify.DoubleClick += (s, e) => { Poll(true); ShowSummaryBalloon(); };
            UpdateIcon(null, State.Idle);

            _timer = new System.Windows.Forms.Timer { Interval = _settings.pollSeconds * 1000 };
            _timer.Tick += (s, e) => Poll(false);
            _timer.Start();

            // First poll shortly after startup so the tray shows data quickly.
            _startupTimer = new System.Windows.Forms.Timer { Interval = 3000 };
            _startupTimer.Tick += (s, e) => { _startupTimer.Stop(); Poll(false); };
            _startupTimer.Start();
        }

        private enum State { Ok, Warn, Tripped, Error, Idle }

        private Icon _currentIcon;

        // ------------------------------------------------------------ settings
        private Settings LoadSettings(out string error)
        {
            error = null;
            try
            {
                if (File.Exists(_settingsPath))
                {
                    var json = File.ReadAllText(_settingsPath, Encoding.UTF8);
                    var s = new JavaScriptSerializer().Deserialize<Settings>(json);
                    if (s == null)
                    {
                        error = "settings.json 解析为空";
                        return new Settings();
                    }
                    error = ValidateSettings(s);
                    return s;
                }
            }
            catch (Exception ex)
            {
                error = "settings.json 读取失败: " + ex.Message;
            }
            return new Settings();
        }

        private static string ValidateSettings(Settings s)
        {
            if (string.IsNullOrWhiteSpace(s.distro) || s.distro.IndexOfAny(ForbiddenChars) >= 0)
                return "settings.json 中的 distro 包含非法字符";
            if (string.IsNullOrWhiteSpace(s.repo) || !s.repo.StartsWith("/") || s.repo.IndexOfAny(ForbiddenChars) >= 0)
                return "settings.json 中的 repo 必须以 / 开头且不含特殊字符";
            return null;
        }

        private AlertState LoadAlertState()
        {
            try
            {
                if (File.Exists(_alertStatePath))
                {
                    var json = File.ReadAllText(_alertStatePath, Encoding.UTF8);
                    var state = new JavaScriptSerializer().Deserialize<AlertState>(json);
                    if (state != null) return state;
                }
            }
            catch { }
            return new AlertState();
        }

        private void SaveAlertState()
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(_alertStatePath));
                File.WriteAllText(_alertStatePath, new JavaScriptSerializer().Serialize(_alertState), Encoding.UTF8);
            }
            catch { }
        }

        private static string QuoteArg(string value)
        {
            if (value == null) return "\"\"";
            return "\"" + value.Replace("\\", "\\\\").Replace("\"", "\\\"") + "\"";
        }

        // ---------------------------------------------------------------- menu
        private ContextMenuStrip BuildMenu()
        {
            var menu = new ContextMenuStrip();

            var refresh = new ToolStripMenuItem("立即刷新");
            refresh.Click += (s, e) => Poll(true);

            var autostart = new ToolStripMenuItem("开机自启") { Checked = IsAutoStart() };
            autostart.Click += (s, e) =>
            {
                SetAutoStart(!autostart.Checked);
                autostart.Checked = IsAutoStart();
            };

            var openDir = new ToolStripMenuItem("打开设置目录");
            openDir.Click += (s, e) =>
            {
                var dir = Path.GetDirectoryName(_settingsPath);
                Directory.CreateDirectory(dir);
                Process.Start("explorer.exe", QuoteArg(dir));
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
                if (enable) key.SetValue(RunName, "\"" + Application.ExecutablePath + "\"");
                else key.DeleteValue(RunName, false);
            }
        }

        private void Quit()
        {
            _disposing = true;
            _startupTimer.Stop();
            _startupTimer.Dispose();
            _timer.Stop();
            _timer.Dispose();
            _notify.Visible = false;
            _notify.Dispose();
            _menu.Dispose();
            if (_currentIcon != null)
            {
                _currentIcon.Dispose();
                _currentIcon = null;
            }
            _sync.Dispose();
            Application.Exit();
        }

        // ---------------------------------------------------------------- data
        private void Poll(bool manual)
        {
            if (_disposing || _polling) return;
            _polling = true;
            Task.Run(() =>
            {
                try
                {
                    PollBody(manual);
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

        private void PollBody(bool manual)
        {
            if (_disposing) return;
            Heartbeat("start");
            StatusData data = null;
            string err = null;
            try
            {
                if (_configError != null)
                {
                    throw new Exception(_configError);
                }
                var scriptPath = _settings.repo.TrimEnd('/') + "/win-widget/scripts/collect.sh";
                var extraArgs = manual ? " --sync-billing" : "";
                var psi = new ProcessStartInfo
                {
                    FileName = "wsl.exe",
                    Arguments = string.Format("-d {0} -e bash {1} {2}{3}",
                        QuoteArg(_settings.distro), QuoteArg(scriptPath), QuoteArg(_settings.repo), extraArgs),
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
                    if (proc.ExitCode != 0)
                    {
                        string detail = string.IsNullOrWhiteSpace(stderr.Result) ? stdout.Result : stderr.Result;
                        throw new Exception("wsl/collect failed (exit " + proc.ExitCode + "): " + Truncate(detail.Trim(), 200));
                    }
                    var ser = new JavaScriptSerializer();
                    string json = FindJson(stdout.Result, ser);
                    if (json == null)
                        throw new Exception("no valid JSON object in collector output: " + stderr.Result);
                    data = ser.Deserialize<StatusData>(json);
                    if (data == null)
                        throw new Exception("collector JSON deserialized to null");
                    Heartbeat("deserialized");
                }
            }
            catch (Exception ex)
            {
                err = ex.Message;
            }

            if (_disposing || _sync.IsDisposed || !_sync.IsHandleCreated) return;
            try
            {
                _sync.BeginInvoke(new MethodInvoker(() => Synchronize(data, err)));
                Heartbeat("marshalled");
            }
            catch (Exception ex)
            {
                if (!_disposing)
                {
                    try { File.WriteAllText(Path.Combine(Path.GetDirectoryName(_settingsPath), "last_error.txt"),
                        DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "\nMARSHAL FAIL: " + ex); } catch { }
                }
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

        private static bool IsJsonObject(string text, JavaScriptSerializer ser)
        {
            try
            {
                return ser.DeserializeObject(text) is Dictionary<string, object>;
            }
            catch
            {
                return false;
            }
        }

        private static string FindJson(string stdout, JavaScriptSerializer ser)
        {
            if (string.IsNullOrEmpty(stdout)) return null;
            string trimmed = stdout.Trim();
            if (trimmed.StartsWith("{") && trimmed.EndsWith("}") && IsJsonObject(trimmed, ser))
            {
                return trimmed;
            }
            int end = trimmed.LastIndexOf('}');
            if (end <= 0) return null;
            int attempts = 0;
            int idx = end;
            while (idx >= 0 && attempts < 50)
            {
                int start = trimmed.LastIndexOf('{', idx);
                if (start < 0) break;
                string candidate = trimmed.Substring(start, end - start + 1);
                if (IsJsonObject(candidate, ser)) return candidate;
                idx = start - 1;
                attempts++;
            }
            return null;
        }

        private void Synchronize(StatusData data, string err)
        {
            if (_disposing || _sync.IsDisposed) return;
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
            if (_disposing || _sync.IsDisposed) return;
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

            double lim = data.limit_gib.GetValueOrDefault(200.0);
            if (lim <= 0) lim = 200.0;
            double? displayUsed = DisplayUsedGib(data);
            double? pct = displayUsed.HasValue ? (double?)(displayUsed.Value / lim * 100.0) : null;

            var state = State.Ok;
            bool vmRunning = string.Equals(data.vm_status, "RUNNING", StringComparison.OrdinalIgnoreCase);
            if (!vmRunning || !displayUsed.HasValue)
            {
                state = State.Error;
            }
            else if (Truthy(data.tripped) || (pct.HasValue && pct.Value >= 100.0))
            {
                state = State.Tripped;
            }
            else if (Truthy(data.warned) || (pct.HasValue && pct.Value >= 95.0) || !Truthy(data.health_ok))
            {
                state = State.Warn;
            }
            UpdateIcon(pct, state);

            string monthKey = !string.IsNullOrEmpty(data.month_utc) ? data.month_utc : DateTime.UtcNow.ToString("yyyy-MM");
            bool alertStateDirty = false;
            if (_alertState.month != monthKey)
            {
                _alertState = new AlertState { month = monthKey, warned = false, tripped = false };
                alertStateDirty = true;
            }
            if (data.tripped != null)
            {
                bool trippedNow = Truthy(data.tripped);
                if (trippedNow && !_alertState.tripped)
                {
                    Balloon("流量熔断", "已用 " + F1(data.used_gib) + " GiB 超过 " + lim.ToString("0") + " GiB，代理已自动停止，下个计费月（太平洋时间 1 号）自动恢复。");
                    _alertState.tripped = true;
                    alertStateDirty = true;
                }
                else if (!trippedNow && _alertState.tripped)
                {
                    _alertState.tripped = false;
                    alertStateDirty = true;
                }
            }
            if (data.warned != null)
            {
                bool warnedNow = Truthy(data.warned);
                bool trippedNow = data.tripped != null && Truthy(data.tripped);
                if (warnedNow && !_alertState.warned && !trippedNow)
                {
                    Balloon("流量预警", "已用 " + F1(data.used_gib) + " GiB，接近 " + F0(data.warn_gib) + " GiB 预警线。");
                    _alertState.warned = true;
                    alertStateDirty = true;
                }
                else if (!warnedNow && _alertState.warned)
                {
                    _alertState.warned = false;
                    alertStateDirty = true;
                }
            }
            if (alertStateDirty) SaveAlertState();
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
            if (_disposing || _sync.IsDisposed) return;
            if (_sync.InvokeRequired) { _sync.BeginInvoke(new MethodInvoker(() => UpdateIcon(pct, state))); return; }

            var old = _currentIcon;
            _currentIcon = BuildIcon(pct, state);
            _notify.Icon = _currentIcon;
            _notify.Text = Truncate(BuildTooltip(pct, state), 63); // NotifyIcon.Text < 64 chars
            if (old != null) old.Dispose();
        }

        private string BuildTooltip(double? pct, State state)
        {
            if (state == State.Idle) return "GCP VPS 监控：正在首次拉取...";
            var sb = new StringBuilder();
            sb.Append("☁ ");
            if (state == State.Error && !string.IsNullOrEmpty(_lastError)) { sb.Append("获取失败: ").Append(Truncate(_lastError, 30)); return sb.ToString(); }
            if (_last != null && DisplayUsedGib(_last).HasValue)
            {
                double lim = _last.limit_gib.GetValueOrDefault(200.0);
                if (lim <= 0) lim = 200.0;
                sb.Append(F1(DisplayUsedGib(_last))).Append("/").Append(lim.ToString("0")).Append("G(").Append(F1(pct)).Append("%)");
            }
            else sb.Append("暂无流量数据");
            if (_avgRateBps.HasValue) sb.Append(" 均速").Append(FmtRate(_avgRateBps.Value));
            if (_last != null && string.Equals(_last.billing_source, "bigquery", StringComparison.OrdinalIgnoreCase) && _last.billing_net_cost.HasValue)
            {
                sb.Append(" 净").Append(FmtMoney(_last.billing_net_cost.Value, _last.billing_currency));
            }
            else if (_last != null && _last.est_total_gross_usd.HasValue) sb.Append(" $").Append(_last.est_total_gross_usd.Value.ToString("0.00"));
            if (state == State.Error && _last != null && !string.Equals(_last.vm_status, "RUNNING", StringComparison.OrdinalIgnoreCase))
                sb.Append(" ").Append(string.IsNullOrEmpty(_last.vm_status) ? "异常" : _last.vm_status);
            else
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
                double? dispUsed = DisplayUsedGib(_last);
                body.Append("已用 ").Append(F1(dispUsed)).Append(" / ").Append(F0(_last.limit_gib)).Append(" GiB");
                if (Truthy(_last.calibration_active) && _last.exempt_hit_gib.HasValue)
                {
                    body.Append("（免占 ").Append(F1(_last.exempt_hit_gib)).Append(" GiB，网卡 ").Append(F1(_last.used_gib)).Append(" GiB）");
                }
                if (_last.days_until_utc_reset.HasValue) body.Append("，重置还剩 ").Append(_last.days_until_utc_reset.Value.ToString("0.0")).Append(" 天");
                if (_avgRateBps.HasValue) body.Append("\n出口均速 ").Append(FmtRate(_avgRateBps.Value));
                if (string.Equals(_last.billing_source, "bigquery", StringComparison.OrdinalIgnoreCase) && _last.billing_net_cost.HasValue)
                {
                    body.Append("\n真实账单净付 ").Append(FmtMoney(_last.billing_net_cost.Value, _last.billing_currency));
                }
                else if (_last.est_total_gross_usd.HasValue) body.Append("\n本月毛费用预估 $").Append(_last.est_total_gross_usd.Value.ToString("0.00"));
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
        private static double? DisplayUsedGib(StatusData d)
        {
            if (d == null) return null;
            if (Truthy(d.calibration_active) && d.calibrated_pool_used_gib.HasValue)
                return d.calibrated_pool_used_gib;
            return d.used_gib;
        }

        private static string FmtMoney(double amount, string currency)
        {
            string cur = string.IsNullOrEmpty(currency) ? "USD" : currency.ToUpperInvariant();
            if (cur == "JPY") return "¥" + amount.ToString("0");
            if (cur == "USD") return "$" + amount.ToString("0.00");
            return amount.ToString("0.00") + " " + cur;
        }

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
