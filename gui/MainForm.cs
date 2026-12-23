using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net.Http;
using System.Reflection;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace UnipusAuto
{
    public sealed class MainForm : Form
    {
        private static readonly Color Bg = ColorTranslator.FromHtml("#F4F6FB");
        private static readonly Color Card = Color.White;
        private static readonly Color Line = ColorTranslator.FromHtml("#E3E8F2");
        private static readonly Color Ink = ColorTranslator.FromHtml("#16213C");
        private static readonly Color Muted = ColorTranslator.FromHtml("#7A88A6");
        private static readonly Color Accent = ColorTranslator.FromHtml("#2F6BFF");
        private static readonly Color OkColor = ColorTranslator.FromHtml("#16A34A");
        private static readonly Color BadColor = ColorTranslator.FromHtml("#DC2626");
        private static readonly Color LogBg = ColorTranslator.FromHtml("#0F1826");
        private static readonly Color LogFg = ColorTranslator.FromHtml("#D7E3FF");

        private readonly RichTextBox _log = new RichTextBox();
        private readonly ProgressBar _bar = new ProgressBar();
        private readonly Label _lblStatus = new Label();
        private readonly Label _lblScript = new Label();
        private readonly NumericUpDown _numTarget = new NumericUpDown();
        private readonly NumericUpDown _numPort = new NumericUpDown();
        private readonly NumericUpDown _numMax = new NumericUpDown();
        private readonly CheckBox _cbRw1 = new CheckBox();
        private readonly CheckBox _cbVls1 = new CheckBox();
        private readonly CheckBox _cbVls2 = new CheckBox();
        private readonly Button _btnDoctor = new Button();
        private readonly Button _btnCheck = new Button();
        private readonly Button _btnRun = new Button();
        private readonly Button _btnStop = new Button();
        private readonly Button _btnChrome = new Button();
        private readonly Button _btnScript = new Button();
        private readonly Button _btnSave = new Button();
        private readonly System.Windows.Forms.Timer _timer = new System.Windows.Forms.Timer();
        private Process _proc;
        private string _scriptPath;
        private readonly Queue<string> _pending = new Queue<string>();
        private bool _running;
        private bool _busyStatus;

        public MainForm()
        {
            BuildUi();
            _scriptPath = ExtractScript();
            _lblScript.Text = "脚本：" + _scriptPath;
            AppendLog("U校园学时补足 · unipus-auto");
            AppendLog("驱动脚本：" + _scriptPath);
            AppendLog("第一步建议点「自检」，确认 9222 端口和课程页标签都在。");
            AppendLog("");
            _timer.Interval = 4000;
            _timer.Tick += async (s, e) => await RefreshStatusAsync();
            _timer.Start();
            Shown += async (s, e) => await RefreshStatusAsync();
        }

        // ---------------- UI ----------------

        private void BuildUi()
        {
            Text = "U校园学时补足";
            MinimumSize = new Size(940, 620);
            Size = new Size(1010, 690);
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Bg;
            Font = new Font("Microsoft YaHei UI", 9F);
            AutoScaleMode = AutoScaleMode.Dpi;

            // 顶栏
            var header = new Panel { Dock = DockStyle.Top, Height = 78, BackColor = Card };
            var title = new Label
            {
                Text = "U校园学时补足",
                Font = new Font("Microsoft YaHei UI", 15F, FontStyle.Bold),
                ForeColor = Ink,
                AutoSize = true,
                Location = new Point(24, 14)
            };
            var sub = new Label
            {
                Text = "1× 播放 · 不改课程内容 · 不提交答案 · 每个 required 单元补到目标秒数",
                Font = new Font("Microsoft YaHei UI", 8.5F),
                ForeColor = Muted,
                AutoSize = true,
                Location = new Point(26, 46)
            };
            var statusWrap = new Panel { Dock = DockStyle.Right, Width = 330, Padding = new Padding(0, 0, 20, 0) };
            _lblStatus.Dock = DockStyle.Fill;
            _lblStatus.TextAlign = ContentAlignment.MiddleRight;
            _lblStatus.Font = new Font("Microsoft YaHei UI", 9F, FontStyle.Bold);
            _lblStatus.ForeColor = Muted;
            _lblStatus.Text = "检查中…";
            statusWrap.Controls.Add(_lblStatus);
            header.Controls.Add(statusWrap);
            header.Controls.Add(title);
            header.Controls.Add(sub);
            header.Controls.Add(new Panel { Dock = DockStyle.Bottom, Height = 1, BackColor = Line });

            // 左栏
            var left = new Panel { Dock = DockStyle.Left, Width = 272, BackColor = Card, Padding = new Padding(20, 16, 20, 16) };
            int y = 16;
            left.Controls.Add(Caption("课程", ref y));
            AddCheck(_cbRw1, "读写 1", "rw1", left, ref y, true);
            AddCheck(_cbVls1, "视听说 1", "vls1", left, ref y, true);
            AddCheck(_cbVls2, "视听说 2", "vls2", left, ref y, true);

            y += 8;
            left.Controls.Add(Caption("目标秒数", ref y));
            _numTarget.Minimum = 60; _numTarget.Maximum = 5000; _numTarget.Value = 1220;
            _numTarget.Increment = 60;
            AddInput(_numTarget, left, ref y);

            left.Controls.Add(Caption("调试端口", ref y));
            _numPort.Minimum = 1024; _numPort.Maximum = 65535; _numPort.Value = 9222;
            AddInput(_numPort, left, ref y);

            left.Controls.Add(Caption("最长运行（分钟）", ref y));
            _numMax.Minimum = 10; _numMax.Maximum = 1440; _numMax.Value = 180;
            _numMax.Increment = 30;
            AddInput(_numMax, left, ref y);

            y += 10;
            Style(_btnChrome, "启动 Chrome（防节流参数）", false);
            _btnChrome.SetBounds(20, y, 232, 34);
            _btnChrome.Click += (s, e) => LaunchChrome();
            left.Controls.Add(_btnChrome);
            y += 42;

            Style(_btnScript, "选择运行脚本…", false);
            _btnScript.SetBounds(20, y, 232, 32);
            _btnScript.Click += (s, e) => PickScript();
            left.Controls.Add(_btnScript);
            y += 38;

            _lblScript.SetBounds(20, y, 232, 60);
            _lblScript.Font = new Font("Microsoft YaHei UI", 7.5F);
            _lblScript.ForeColor = Muted;
            _lblScript.Text = "脚本：";
            left.Controls.Add(_lblScript);
            left.Controls.Add(new Panel { Dock = DockStyle.Right, Width = 1, BackColor = Line });

            // 底部操作条
            var bottom = new Panel { Dock = DockStyle.Bottom, Height = 84, BackColor = Card, Padding = new Padding(24, 14, 24, 14) };
            bottom.Controls.Add(new Panel { Dock = DockStyle.Top, Height = 1, BackColor = Line });

            Style(_btnDoctor, "自检", false);
            Style(_btnCheck, "查缺口", false);
            Style(_btnRun, "开始补时长", true);
            Style(_btnStop, "停止", false);
            Style(_btnSave, "保存日志", false);
            _btnStop.Enabled = false;

            var bar = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill,
                FlowDirection = FlowDirection.LeftToRight,
                WrapContents = false,
                Padding = new Padding(0, 12, 0, 0)
            };
            _btnDoctor.Size = new Size(92, 36);
            _btnCheck.Size = new Size(96, 36);
            _btnRun.Size = new Size(132, 36);
            _btnStop.Size = new Size(76, 36);
            _btnSave.Size = new Size(96, 36);
            bar.Controls.AddRange(new Control[] { _btnDoctor, _btnCheck, _btnRun, _btnStop, _btnSave });

            var hint = new Label
            {
                Text = "自检 → 查缺口 → 开始补时长",
                ForeColor = Muted,
                AutoSize = true,
                Margin = new Padding(16, 12, 0, 0)
            };
            bar.Controls.Add(hint);
            bottom.Controls.Add(bar);

            _btnDoctor.Click += (s, e) => RunScript("doctor");
            _btnCheck.Click += (s, e) => RunCheck();
            _btnRun.Click += (s, e) => RunStart();
            _btnStop.Click += (s, e) => StopScript();
            _btnSave.Click += (s, e) => SaveLog();

            // 日志区
            var logWrap = new Panel { Dock = DockStyle.Fill, Padding = new Padding(20, 16, 20, 16), BackColor = Bg };
            _log.Dock = DockStyle.Fill;
            _log.BackColor = LogBg;
            _log.ForeColor = LogFg;
            _log.BorderStyle = BorderStyle.None;
            _log.Font = new Font("Consolas", 9.5F);
            _log.ReadOnly = true;
            _log.WordWrap = false;
            _log.DetectUrls = false;
            _log.HideSelection = false;
            _log.ScrollBars = RichTextBoxScrollBars.Vertical;

            var logCard = new Panel { Dock = DockStyle.Fill, BackColor = LogBg, Padding = new Padding(14) };
            logCard.Controls.Add(_log);

            _bar.Dock = DockStyle.Bottom;
            _bar.Height = 4;
            _bar.Style = ProgressBarStyle.Marquee;
            _bar.MarqueeAnimationSpeed = 26;
            _bar.Visible = false;

            logWrap.Controls.Add(logCard);
            logWrap.Controls.Add(_bar);

            Controls.Add(logWrap);
            Controls.Add(left);
            Controls.Add(bottom);
            Controls.Add(header);
        }

        private Label Caption(string text, ref int y)
        {
            var l = new Label
            {
                Text = text,
                ForeColor = Muted,
                Font = new Font("Microsoft YaHei UI", 8.5F, FontStyle.Bold),
                AutoSize = true,
                Location = new Point(20, y)
            };
            y += 22;
            return l;
        }

        private void AddInput(NumericUpDown box, Control parent, ref int y)
        {
            box.SetBounds(20, y, 232, 30);
            box.Font = new Font("Microsoft YaHei UI", 10F);
            box.BorderStyle = BorderStyle.FixedSingle;
            box.TextAlign = HorizontalAlignment.Left;
            parent.Controls.Add(box);
            y += 40;
        }

        private void AddCheck(CheckBox cb, string text, string tag, Control parent, ref int y, bool @checked)
        {
            cb.Text = "  " + text;
            cb.Tag = tag;
            cb.Checked = @checked;
            cb.AutoSize = true;
            cb.ForeColor = Ink;
            cb.Font = new Font("Microsoft YaHei UI", 10F);
            cb.Location = new Point(22, y);
            cb.CheckedChanged += (s, e) => { if (!AnyCourse()) cb.Checked = true; };
            parent.Controls.Add(cb);
            y += 30;
        }

        private bool AnyCourse() => _cbRw1.Checked || _cbVls1.Checked || _cbVls2.Checked;

        private static void Style(Button b, string text, bool primary)
        {
            b.Text = text;
            b.FlatStyle = FlatStyle.Flat;
            b.FlatAppearance.BorderSize = 1;
            b.FlatAppearance.BorderColor = primary ? Accent : Line;
            b.BackColor = primary ? Accent : Color.White;
            b.ForeColor = primary ? Color.White : Ink;
            b.Font = new Font("Microsoft YaHei UI", 9.5F, primary ? FontStyle.Bold : FontStyle.Regular);
            b.Cursor = Cursors.Hand;
            b.UseVisualStyleBackColor = false;
        }

        // ---------------- 脚本 ----------------

        private static string ExtractScript()
        {
            string dir = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "unipus-auto");
            Directory.CreateDirectory(dir);
            string path = Path.Combine(dir, "unipus-auto.ps1");
            try
            {
                using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("unipus-auto.ps1"))
                {
                    if (s != null)
                    {
                        var buf = new byte[s.Length];
                        int read = 0;
                        while (read < buf.Length)
                        {
                            int n = s.Read(buf, read, buf.Length - read);
                            if (n <= 0) break;
                            read += n;
                        }
                        if (!File.Exists(path) || new FileInfo(path).Length != buf.Length)
                        {
                            File.WriteAllBytes(path, buf);
                        }
                    }
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show("释放内置脚本失败：" + ex.Message, "unipus-auto");
            }
            return path;
        }

        private void PickScript()
        {
            using (var dlg = new OpenFileDialog())
            {
                dlg.Filter = "PowerShell 脚本|*.ps1|所有文件|*.*";
                dlg.InitialDirectory = Path.GetDirectoryName(_scriptPath);
                if (dlg.ShowDialog(this) == DialogResult.OK)
                {
                    _scriptPath = dlg.FileName;
                    _lblScript.Text = "脚本：" + _scriptPath;
                    AppendLog("已切换脚本：" + _scriptPath);
                }
            }
        }

        // ---------------- 运行 ----------------

        private void RunCheck()
        {
            RunScript("check");
        }

        private void RunStart()
        {
            var courses = new List<string>();
            if (_cbRw1.Checked) courses.Add("rw1");
            if (_cbVls1.Checked) courses.Add("vls1");
            if (_cbVls2.Checked) courses.Add("vls2");
            if (courses.Count == 0) return;

            _pending.Clear();
            if (courses.Count == 3)
            {
                _pending.Enqueue(BuildArgs("run"));
            }
            else
            {
                foreach (var c in courses) _pending.Enqueue(BuildArgs("run", c));
            }
            Pump();
        }

        private void RunScript(string action)
        {
            _pending.Clear();
            _pending.Enqueue(BuildArgs(action));
            Pump();
        }

        private string BuildArgs(string action, string course = null)
        {
            var sb = new StringBuilder();
            sb.Append(action);
            sb.Append(" -Port ").Append((int)_numPort.Value);
            if (action == "check" || action == "run")
                sb.Append(" -Target ").Append((int)_numTarget.Value);
            if (action == "run")
                sb.Append(" -MaxMinutes ").Append((int)_numMax.Value);
            if (!string.IsNullOrEmpty(course))
                sb.Append(" -Course ").Append(course);
            return sb.ToString();
        }

        private void Pump()
        {
            if (_running) return;
            if (_pending.Count == 0)
            {
                SetBusy(false);
                return;
            }
            string args = _pending.Dequeue();
            StartProcess(args);
        }

        private void StartProcess(string psArgs)
        {
            string script = _scriptPath.Replace("'", "''");
            string command =
                "-NoProfile -ExecutionPolicy Bypass -Command \"& { " +
                "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; " +
                "& '" + script + "' " + psArgs + " }\"";

            var psi = new ProcessStartInfo("powershell.exe", command)
            {
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8,
                WorkingDirectory = Path.GetDirectoryName(_scriptPath)
            };

            AppendLog("› " + psArgs);
            try
            {
                _proc = new Process { StartInfo = psi, EnableRaisingEvents = true };
                _proc.OutputDataReceived += (s, e) => { if (e.Data != null) AppendLog(e.Data); };
                _proc.ErrorDataReceived += (s, e) => { if (e.Data != null) AppendLog(e.Data); };
                _proc.Exited += (s, e) => BeginInvoke(new Action(() =>
                {
                    AppendLog("— 结束（退出码 " + _proc.ExitCode + "）");
                    AppendLog("");
                    _running = false;
                    if (_pending.Count > 0) Pump();
                    else SetBusy(false);
                }));
                _proc.Start();
                _proc.BeginOutputReadLine();
                _proc.BeginErrorReadLine();
                _running = true;
                SetBusy(true);
            }
            catch (Exception ex)
            {
                AppendLog("启动失败：" + ex.Message);
                _running = false;
                SetBusy(false);
            }
        }

        private void StopScript()
        {
            _pending.Clear();
            try
            {
                if (_proc != null && !_proc.HasExited)
                {
                    _proc.Kill(true);
                    AppendLog("已停止。");
                }
            }
            catch (Exception ex)
            {
                AppendLog("停止失败：" + ex.Message);
            }
            _running = false;
            SetBusy(false);
        }

        private void SetBusy(bool busy)
        {
            _bar.Visible = busy;
            _btnRun.Enabled = !busy;
            _btnCheck.Enabled = !busy;
            _btnDoctor.Enabled = !busy;
            _btnStop.Enabled = busy;
            _btnChrome.Enabled = !busy;
            _btnScript.Enabled = !busy;
            Cursor = busy ? Cursors.AppStarting : Cursors.Default;
        }

        // ---------------- Chrome ----------------

        private void LaunchChrome()
        {
            string exe = FindChrome();
            if (exe == null)
            {
                MessageBox.Show("找不到 chrome.exe，请手动用带调试参数的快捷方式启动浏览器。", "unipus-auto");
                return;
            }
            int port = (int)_numPort.Value;
            string args =
                "--user-data-dir=\"C:\\u5auto\" " +
                "--remote-debugging-port=" + port + " " +
                "--autoplay-policy=no-user-gesture-required " +
                "--disable-background-timer-throttling " +
                "--disable-backgrounding-occluded-windows " +
                "--disable-renderer-backgrounding " +
                "--disable-background-media-suspend " +
                "--disable-features=CalculateNativeWinOcclusion,IntensiveWakeUpThrottling " +
                "--no-first-run --no-default-browser-check";
            try
            {
                Process.Start(new ProcessStartInfo(exe, args) { UseShellExecute = false });
                AppendLog("已启动 Chrome，调试端口 " + port + "。");
                AppendLog("首次需要在这个窗口里登录 U校园，之后程序自己接管。");
            }
            catch (Exception ex)
            {
                AppendLog("启动 Chrome 失败：" + ex.Message);
            }
        }

        private static string FindChrome()
        {
            var candidates = new List<string>
            {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                             @"Google\Chrome\Application\chrome.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),
                             @"Google\Chrome\Application\chrome.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                             @"Google\Chrome\Application\chrome.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                             @"Microsoft\Edge\Application\msedge.exe")
            };
            foreach (var c in candidates)
                if (File.Exists(c)) return c;
            return null;
        }

        // ---------------- 状态 ----------------

        private async Task RefreshStatusAsync()
        {
            if (_busyStatus || IsDisposed) return;
            _busyStatus = true;
            int port = (int)_numPort.Value;
            string text;
            Color color;
            try
            {
                using (var http = new HttpClient { Timeout = TimeSpan.FromSeconds(2.5) })
                {
                    string json = await http.GetStringAsync("http://127.0.0.1:" + port + "/json/list");
                    int pages = 0, idx = 0;
                    while ((idx = json.IndexOf("\"type\":\"page\"", idx, StringComparison.Ordinal)) >= 0)
                    {
                        pages++;
                        idx += 10;
                    }
                    text = "端口 " + port + " 已连接 · 页面 " + pages + " 个";
                    color = OkColor;
                }
            }
            catch
            {
                text = "端口 " + port + " 未连接";
                color = BadColor;
            }
            if (!IsDisposed)
            {
                _lblStatus.Text = text;
                _lblStatus.ForeColor = color;
            }
            _busyStatus = false;
        }

        // ---------------- 日志 ----------------

        private void AppendLog(string line)
        {
            if (_log.IsDisposed) return;
            if (_log.InvokeRequired)
            {
                _log.BeginInvoke(new Action<string>(AppendLog), line);
                return;
            }
            _log.AppendText(line + Environment.NewLine);
            _log.SelectionStart = _log.TextLength;
            _log.ScrollToCaret();
        }

        private void SaveLog()
        {
            using (var dlg = new SaveFileDialog())
            {
                dlg.Filter = "文本文件|*.log;*.txt";
                dlg.FileName = "unipus-" + DateTime.Now.ToString("MMdd-HHmm") + ".log";
                if (dlg.ShowDialog(this) == DialogResult.OK)
                {
                    File.WriteAllText(dlg.FileName, _log.Text, Encoding.UTF8);
                    AppendLog("日志已保存：" + dlg.FileName);
                }
            }
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            _timer.Stop();
            if (_proc != null && !_proc.HasExited)
            {
                try { _proc.Kill(true); } catch { }
            }
            base.OnFormClosing(e);
        }
    }
}
