using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Management;
using System.Media;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace WinMacUsbClient
{
    internal static class Native
    {
        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();

        [DllImport("user32.dll")]
        public static extern bool SetCursorPos(int x, int y);

        [DllImport("user32.dll")]
        public static extern void mouse_event(uint dwFlags, int dx, int dy, uint dwData, UIntPtr dwExtraInfo);

        public static void ClickAt(int x, int y, string action)
        {
            SetCursorPos(x, y);
            Thread.Sleep(25);
            if (action == "rightclick")
            {
                mouse_event(0x0008, 0, 0, 0, UIntPtr.Zero);
                mouse_event(0x0010, 0, 0, 0, UIntPtr.Zero);
            }
            else if (action == "dblclick")
            {
                mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
                mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
                Thread.Sleep(60);
                mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
                mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
            }
            else
            {
                mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
                mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
            }
        }
    }

    internal sealed class IpItem
    {
        public string ip;
        public string iface;
        public bool isLinkLocal;
        public int priority;
    }

    internal static class Program
    {
        private static readonly JavaScriptSerializer Json = new JavaScriptSerializer { MaxJsonLength = 67108864 };
        private static int _port = 18890;
        private static string _pin = "";
        private static bool _isAdmin = false;
        private static string _fwRuleName = "";
        private static volatile bool _stopping = false;
        private static TcpListener _listener = null;

        [STAThread]
        public static int Main(string[] args)
        {
            try
            {
                Console.InputEncoding = Encoding.UTF8;
                Console.OutputEncoding = Encoding.UTF8;
            }
            catch { }

            bool noElevate = false;
            int autoExitSec = 0;

            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i];
                if (a == "--port" && i + 1 < args.Length) { int.TryParse(args[++i], out _port); }
                else if (a == "--pin" && i + 1 < args.Length) { _pin = args[++i].Trim(); }
                else if (a == "--no-elevate") { noElevate = true; }
                else if (a == "--auto-exit" && i + 1 < args.Length) { int.TryParse(args[++i], out autoExitSec); }
            }

            using (var identity = WindowsIdentity.GetCurrent())
            {
                var principal = new WindowsPrincipal(identity);
                _isAdmin = principal.IsInRole(WindowsBuiltInRole.Administrator);
            }

            if (!_isAdmin && !noElevate && autoExitSec <= 0)
            {
                try
                {
                    var exePath = Process.GetCurrentProcess().MainModule.FileName;
                    var childArgs = new StringBuilder("--port ").Append(_port).Append(" --no-elevate");
                    if (!string.IsNullOrEmpty(_pin)) childArgs.Append(" --pin ").Append(_pin);
                    var psi = new ProcessStartInfo
                    {
                        FileName = exePath,
                        Arguments = childArgs.ToString(),
                        UseShellExecute = true,
                        Verb = "runas"
                    };
                    Process.Start(psi);
                    return 0;
                }
                catch
                {
                    Console.WriteLine("[提示] 当前以普通用户权限运行（常规远程控制与系统信息可用）。");
                }
            }

            Native.SetProcessDPIAware();

            if (string.IsNullOrEmpty(_pin))
            {
                var rng = new Random();
                _pin = rng.Next(100000, 1000000).ToString();
            }

            _fwRuleName = "WinMacUsbConnect_" + _port;
            if (_isAdmin)
            {
                RunNetsh("advfirewall firewall delete rule name=\"" + _fwRuleName + "\"");
                RunNetsh("advfirewall firewall add rule name=\"" + _fwRuleName + "\" dir=in action=allow protocol=TCP localport=" + _port);
            }

            Console.CancelKeyPress += (s, e) =>
            {
                e.Cancel = true;
                _stopping = true;
                try { if (_listener != null) _listener.Stop(); } catch { }
            };
            AppDomain.CurrentDomain.ProcessExit += (s, e) => CleanupFirewall();

            try
            {
                _listener = new TcpListener(IPAddress.Any, _port);
                _listener.Server.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
                _listener.Start();

                var ips = GetLocalIps();
                var osText = GetOsSummary();
                try { Console.Clear(); } catch { }
                Console.ForegroundColor = ConsoleColor.Cyan;
                Console.WriteLine("============================================================");
                Console.WriteLine("   WinMac 办公套件 · USB / 局域网连接端 (即用即走)");
                Console.WriteLine("============================================================");
                Console.ResetColor();
                Console.WriteLine("本机名称: " + Environment.MachineName + "  (用户: " + Environment.UserName + " | 权限: " + (_isAdmin ? "管理员" : "普通用户") + ")");
                Console.WriteLine("系统版本: " + osText);
                Console.WriteLine("监听端口: " + _port);
                Console.WriteLine();
                Console.ForegroundColor = ConsoleColor.Green;
                Console.WriteLine("一次性配对 PIN 码:  " + _pin);
                Console.ResetColor();
                Console.WriteLine();
                Console.ForegroundColor = ConsoleColor.Yellow;
                Console.WriteLine("本机可用 IP 地址:");
                Console.ResetColor();
                foreach (var item in ips)
                {
                    string tag = item.isLinkLocal ? "[USB直连推荐]" : "[局域网]";
                    Console.WriteLine("  - " + item.ip + "   " + tag + "  (" + item.iface + ")");
                }
                Console.WriteLine();
                Console.ForegroundColor = ConsoleColor.DarkGray;
                Console.WriteLine("提示: 关闭此窗口或按 Ctrl+C 将立即断开连接");
                Console.WriteLine("      并自动清理临时防火墙规则，不在系统留下常驻服务。");
                Console.ResetColor();
                Console.WriteLine("============================================================");
                Console.WriteLine("[等待连接] 请在 Mac 的 WinMacHub「USB 连接」中点击「连接」...");

                DateTime deadline = autoExitSec > 0 ? DateTime.UtcNow.AddSeconds(autoExitSec) : DateTime.MaxValue;
                while (!_stopping && DateTime.UtcNow < deadline)
                {
                    if (!_listener.Pending())
                    {
                        Thread.Sleep(50);
                        continue;
                    }
                    TcpClient client = null;
                    try
                    {
                        client = _listener.AcceptTcpClient();
                        HandleClient(client, osText);
                    }
                    catch { }
                    finally
                    {
                        try { if (client != null) client.Close(); } catch { }
                    }
                }
            }
            finally
            {
                try { if (_listener != null) _listener.Stop(); } catch { }
                CleanupFirewall();
                Console.WriteLine("\n[已断开] USB 连接通道与临时防火墙规则已清理。");
            }
            return 0;
        }

        private static void CleanupFirewall()
        {
            if (_isAdmin && !string.IsNullOrEmpty(_fwRuleName))
            {
                RunNetsh("advfirewall firewall delete rule name=\"" + _fwRuleName + "\"");
            }
        }

        private static void RunNetsh(string arguments)
        {
            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = "netsh.exe",
                    Arguments = arguments,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true
                };
                using (var p = Process.Start(psi))
                {
                    p.WaitForExit(3000);
                }
            }
            catch { }
        }

        private static void HandleClient(TcpClient client, string osText)
        {
            client.ReceiveTimeout = 8000;
            client.SendTimeout = 15000;
            NetworkStream stream = client.GetStream();
            var ms = new MemoryStream();
            var buf = new byte[4096];
            int hdrEnd = -1;
            while (true)
            {
                int n = stream.Read(buf, 0, buf.Length);
                if (n <= 0) break;
                ms.Write(buf, 0, n);
                byte[] arr = ms.ToArray();
                hdrEnd = FindHeaderEnd(arr, arr.Length);
                if (hdrEnd >= 0 || arr.Length > 65536) break;
            }
            if (hdrEnd < 0) return;

            byte[] allBytes = ms.ToArray();
            string hdrStr = Encoding.ASCII.GetString(allBytes, 0, hdrEnd);
            string[] lines = hdrStr.Split(new[] { "\r\n" }, StringSplitOptions.None);
            string[] reqParts = lines[0].Split(' ');
            string method = reqParts.Length >= 1 ? reqParts[0].ToUpperInvariant() : "GET";
            string rawTarget = reqParts.Length >= 2 ? reqParts[1] : "/";
            int qIdx = rawTarget.IndexOf('?');
            string path = qIdx >= 0 ? rawTarget.Substring(0, qIdx) : rawTarget;
            string query = qIdx >= 0 ? rawTarget.Substring(qIdx + 1) : "";

            var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            for (int i = 1; i < lines.Length; i++)
            {
                int c = lines[i].IndexOf(':');
                if (c > 0)
                {
                    headers[lines[i].Substring(0, c).Trim()] = lines[i].Substring(c + 1).Trim();
                }
            }

            int contentLen = 0;
            string clVal;
            if (headers.TryGetValue("content-length", out clVal)) int.TryParse(clVal, out contentLen);
            int bodyStart = hdrEnd + 4;
            var bodyMs = new MemoryStream();
            if (allBytes.Length > bodyStart) bodyMs.Write(allBytes, bodyStart, allBytes.Length - bodyStart);
            while (bodyMs.Length < contentLen)
            {
                int need = (int)Math.Min(4096, contentLen - bodyMs.Length);
                int n = stream.Read(buf, 0, need);
                if (n <= 0) break;
                bodyMs.Write(buf, 0, n);
            }
            string bodyText = Encoding.UTF8.GetString(bodyMs.ToArray());

            if (method == "GET" && path == "/ping")
            {
                SendJson(stream, 200, new
                {
                    ok = true,
                    app = "winmac-usb",
                    host = Environment.MachineName,
                    user = Environment.UserName,
                    os = osText,
                    isAdmin = _isAdmin,
                    port = _port,
                    ips = GetLocalIps().Select(x => x.ip).ToArray()
                });
                return;
            }

            string gotPin = null;
            if (!headers.TryGetValue("x-usb-pin", out gotPin) || string.IsNullOrEmpty(gotPin))
                headers.TryGetValue("x-rescue-pin", out gotPin);
            if (!string.Equals(gotPin, _pin, StringComparison.Ordinal))
            {
                SendJson(stream, 401, new { ok = false, error = "PIN 校验失败" });
                return;
            }

            if (method == "POST" && path == "/verify")
            {
                Console.ForegroundColor = ConsoleColor.Green;
                Console.WriteLine("[" + DateTime.Now.ToString("HH:mm:ss") + "] [已连接] Mac 端验证通过，USB 连接已建立。");
                Console.ResetColor();
                try { SystemSounds.Asterisk.Play(); } catch { }
                SendJson(stream, 200, new
                {
                    ok = true,
                    host = Environment.MachineName,
                    user = Environment.UserName,
                    os = osText,
                    isAdmin = _isAdmin,
                    port = _port
                });
            }
            else if (method == "GET" && path == "/screen")
            {
                int mw = 1440;
                int qual = 72;
                foreach (var kv in query.Split('&'))
                {
                    var parts = kv.Split('=');
                    if (parts.Length == 2)
                    {
                        if (parts[0] == "maxWidth") int.TryParse(parts[1], out mw);
                        else if (parts[0] == "quality") int.TryParse(parts[1], out qual);
                    }
                }
                SendJson(stream, 200, CaptureScreen(mw, qual));
            }
            else if (method == "GET" && path == "/sysinfo")
            {
                SendJson(stream, 200, CollectSysInfo(osText));
            }
            else if (method == "POST" && path == "/exec")
            {
                var req = Json.Deserialize<Dictionary<string, object>>(bodyText) ?? new Dictionary<string, object>();
                string cmd = req.ContainsKey("command") && req["command"] != null ? req["command"].ToString() : "";
                int tSec = 25;
                if (req.ContainsKey("timeoutSec") && req["timeoutSec"] != null) int.TryParse(req["timeoutSec"].ToString(), out tSec);
                if (string.IsNullOrWhiteSpace(cmd))
                {
                    SendJson(stream, 400, new { ok = false, error = "Empty command" });
                    return;
                }
                Console.ForegroundColor = ConsoleColor.Cyan;
                Console.WriteLine("[" + DateTime.Now.ToString("HH:mm:ss") + "] >>> [Mac 远程执行] " + cmd);
                Console.ResetColor();
                SendJson(stream, 200, RunPowerShell(cmd, tSec));
            }
            else if (method == "POST" && path == "/input")
            {
                var req = Json.Deserialize<Dictionary<string, object>>(bodyText) ?? new Dictionary<string, object>();
                string act = (req.ContainsKey("action") && req["action"] != null ? req["action"].ToString() : "click").ToLowerInvariant();
                if (act == "type")
                {
                    string txt = req.ContainsKey("text") && req["text"] != null ? req["text"].ToString() : "";
                    Console.WriteLine("[" + DateTime.Now.ToString("HH:mm:ss") + "] >>> [Mac 远程输入] 字符数=" + txt.Length);
                    SendKeys.SendWait(txt);
                    SendJson(stream, 200, new { ok = true });
                }
                else
                {
                    int cx = req.ContainsKey("x") && req["x"] != null ? Convert.ToInt32(req["x"]) : 0;
                    int cy = req.ContainsKey("y") && req["y"] != null ? Convert.ToInt32(req["y"]) : 0;
                    Console.WriteLine("[" + DateTime.Now.ToString("HH:mm:ss") + "] >>> [Mac 远程点击] " + act + " (" + cx + ", " + cy + ")");
                    Native.ClickAt(cx, cy, act);
                    SendJson(stream, 200, new { ok = true });
                }
            }
            else
            {
                SendJson(stream, 404, new { ok = false, error = "Not found" });
            }
        }

        private static int FindHeaderEnd(byte[] buf, int len)
        {
            for (int i = 0; i <= len - 4; i++)
            {
                if (buf[i] == 13 && buf[i + 1] == 10 && buf[i + 2] == 13 && buf[i + 3] == 10) return i;
            }
            return -1;
        }

        private static void SendJson(NetworkStream stream, int code, object obj)
        {
            string statusText = code == 200 ? "OK" : (code == 400 ? "Bad Request" : (code == 401 ? "Unauthorized" : (code == 404 ? "Not Found" : "Internal Server Error")));
            byte[] bodyBytes = Encoding.UTF8.GetBytes(Json.Serialize(obj));
            string hdr = "HTTP/1.1 " + code + " " + statusText + "\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: " + bodyBytes.Length + "\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n";
            byte[] hdrBytes = Encoding.ASCII.GetBytes(hdr);
            stream.Write(hdrBytes, 0, hdrBytes.Length);
            if (bodyBytes.Length > 0) stream.Write(bodyBytes, 0, bodyBytes.Length);
            stream.Flush();
        }

        private static List<IpItem> GetLocalIps()
        {
            var outList = new List<IpItem>();
            try
            {
                foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (ni.OperationalStatus != OperationalStatus.Up) continue;
                    if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                    var ipProps = ni.GetIPProperties();
                    foreach (var ua in ipProps.UnicastAddresses)
                    {
                        if (ua.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                        string ip = ua.Address.ToString();
                        if (ip == "127.0.0.1") continue;
                        bool isLink = ip.StartsWith("169.254.");
                        bool isUsbName = ni.Name.IndexOf("USB", StringComparison.OrdinalIgnoreCase) >= 0 ||
                                         ni.Description.IndexOf("USB", StringComparison.OrdinalIgnoreCase) >= 0 ||
                                         ni.Description.IndexOf("NCM", StringComparison.OrdinalIgnoreCase) >= 0;
                        outList.Add(new IpItem
                        {
                            ip = ip,
                            iface = ni.Name,
                            isLinkLocal = isLink,
                            priority = isLink ? 0 : (isUsbName ? 1 : 2)
                        });
                    }
                }
            }
            catch { }
            return outList.OrderBy(x => x.priority).ThenBy(x => x.ip, StringComparer.Ordinal).ToList();
        }

        private static string GetOsSummary()
        {
            try
            {
                using (var searcher = new ManagementObjectSearcher("SELECT Caption, BuildNumber FROM Win32_OperatingSystem"))
                {
                    foreach (ManagementObject mo in searcher.Get())
                    {
                        return (mo["Caption"] ?? "Windows") + " (" + (mo["BuildNumber"] ?? "") + ")";
                    }
                }
            }
            catch { }
            return Environment.OSVersion.VersionString;
        }

        private static object CaptureScreen(int maxWidth, int quality)
        {
            Rectangle bounds = Screen.PrimaryScreen.Bounds;
            int w = bounds.Width;
            int h = bounds.Height;
            using (var bmp = new Bitmap(w, h))
            using (var gfx = Graphics.FromImage(bmp))
            {
                gfx.CopyFromScreen(bounds.Location, Point.Empty, bounds.Size);
                Bitmap scaled = null;
                try
                {
                    Bitmap target = bmp;
                    if (maxWidth > 0 && w > maxWidth)
                    {
                        int newH = (int)Math.Round(h * (maxWidth / (double)w));
                        scaled = new Bitmap(bmp, maxWidth, newH);
                        target = scaled;
                    }
                    ImageCodecInfo codec = ImageCodecInfo.GetImageEncoders().FirstOrDefault(c => c.MimeType == "image/jpeg");
                    using (var encParams = new EncoderParameters(1))
                    using (var ms = new MemoryStream())
                    {
                        long q = Math.Max(30, Math.Min(95, quality));
                        encParams.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, q);
                        target.Save(ms, codec, encParams);
                        string b64 = Convert.ToBase64String(ms.ToArray());
                        var wins = Process.GetProcesses()
                            .Where(p => !string.IsNullOrWhiteSpace(p.MainWindowTitle))
                            .Select(p => p.MainWindowTitle.Trim())
                            .Distinct()
                            .Take(25)
                            .ToArray();
                        return new
                        {
                            ok = true,
                            screenWidth = w,
                            screenHeight = h,
                            imageBase64 = b64,
                            mimeType = "image/jpeg",
                            windows = wins
                        };
                    }
                }
                finally
                {
                    if (scaled != null) scaled.Dispose();
                }
            }
        }

        private static object CollectSysInfo(string osText)
        {
            int uptimeMin = (int)TimeSpan.FromMilliseconds(Environment.TickCount & Int32.MaxValue).TotalMinutes;
            int totalMb = 0, freeMb = 0, usedPct = 0, cpuLoad = -1;
            string cpuName = "";
            try
            {
                using (var s = new ManagementObjectSearcher("SELECT TotalVisibleMemorySize, FreePhysicalMemory FROM Win32_OperatingSystem"))
                {
                    foreach (ManagementObject mo in s.Get())
                    {
                        totalMb = (int)Math.Round(Convert.ToDouble(mo["TotalVisibleMemorySize"]) / 1024.0);
                        freeMb = (int)Math.Round(Convert.ToDouble(mo["FreePhysicalMemory"]) / 1024.0);
                        if (totalMb > 0) usedPct = (int)Math.Round(((totalMb - freeMb) / (double)totalMb) * 100.0);
                    }
                }
            }
            catch { }
            try
            {
                using (var s = new ManagementObjectSearcher("SELECT Name, LoadPercentage FROM Win32_Processor"))
                {
                    foreach (ManagementObject mo in s.Get())
                    {
                        cpuName = (mo["Name"] ?? "").ToString().Trim();
                        if (mo["LoadPercentage"] != null) cpuLoad = Convert.ToInt32(mo["LoadPercentage"]);
                        break;
                    }
                }
            }
            catch { }

            var disks = new List<object>();
            foreach (var d in DriveInfo.GetDrives())
            {
                try
                {
                    if (d.DriveType == DriveType.Fixed && d.IsReady)
                    {
                        disks.Add(new
                        {
                            drive = d.Name.TrimEnd('\\'),
                            freeGB = Math.Round(d.AvailableFreeSpace / 1073741824.0, 1),
                            sizeGB = Math.Round(d.TotalSize / 1073741824.0, 1)
                        });
                    }
                }
                catch { }
            }

            var adapters = new List<object>();
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces().Take(12))
            {
                if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                var ips = ni.GetIPProperties().UnicastAddresses
                    .Where(u => u.Address.AddressFamily == AddressFamily.InterNetwork)
                    .Select(u => u.Address.ToString())
                    .ToArray();
                adapters.Add(new
                {
                    name = ni.Name,
                    desc = ni.Description,
                    status = ni.OperationalStatus.ToString(),
                    ips = ips
                });
            }

            var topProcs = Process.GetProcesses()
                .OrderByDescending(p => { try { return p.WorkingSet64; } catch { return 0L; } })
                .Take(8)
                .Select(p =>
                {
                    double mb = 0;
                    try { mb = Math.Round(p.WorkingSet64 / 1048576.0, 1); } catch { }
                    return new { name = p.ProcessName, pid = p.Id, memMB = mb };
                })
                .ToArray();

            var errors = new List<object>();
            foreach (var logName in new[] { "System", "Application" })
            {
                try
                {
                    var evLog = new EventLog(logName);
                    int count = evLog.Entries.Count;
                    for (int i = count - 1; i >= 0 && errors.Count < 8 && (count - i) <= 150; i--)
                    {
                        var ent = evLog.Entries[i];
                        if (ent.EntryType == EventLogEntryType.Error)
                        {
                            string msg = (ent.Message ?? "").Replace("\r\n", " ").Replace("\n", " ");
                            if (msg.Length > 140) msg = msg.Substring(0, 140) + "...";
                            errors.Add(new
                            {
                                time = ent.TimeGenerated.ToString("MM-dd HH:mm:ss"),
                                log = logName,
                                source = ent.Source,
                                id = ent.InstanceId,
                                message = msg
                            });
                        }
                    }
                }
                catch { }
            }

            return new
            {
                ok = true,
                host = Environment.MachineName,
                user = Environment.UserName,
                isAdmin = _isAdmin,
                os = osText,
                uptimeMinutes = uptimeMin,
                cpuName = cpuName,
                cpuLoad = cpuLoad,
                memTotalMB = totalMb,
                memFreeMB = freeMb,
                memUsedPct = usedPct,
                disks = disks,
                adapters = adapters,
                topProcesses = topProcs,
                recentErrors = errors
            };
        }

        private static object RunPowerShell(string cmd, int timeoutSec)
        {
            string wrapped = "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; $OutputEncoding=[System.Text.Encoding]::UTF8;\n" + cmd;
            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = "-NoProfile -ExecutionPolicy Bypass -Command -",
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };
            using (var proc = new Process { StartInfo = psi })
            {
                var outSb = new StringBuilder();
                var errSb = new StringBuilder();
                using (var outDone = new ManualResetEventSlim(false))
                using (var errDone = new ManualResetEventSlim(false))
                {
                    proc.OutputDataReceived += (s, e) => { if (e.Data == null) outDone.Set(); else outSb.AppendLine(e.Data); };
                    proc.ErrorDataReceived += (s, e) => { if (e.Data == null) errDone.Set(); else errSb.AppendLine(e.Data); };
                    proc.Start();
                    using (var sw = new StreamWriter(proc.StandardInput.BaseStream, new UTF8Encoding(false)))
                    {
                        sw.Write(wrapped);
                    }
                    proc.BeginOutputReadLine();
                    proc.BeginErrorReadLine();
                    bool finished = proc.WaitForExit(Math.Max(2000, timeoutSec * 1000));
                    if (!finished)
                    {
                        try { proc.Kill(); } catch { }
                        return new
                        {
                            ok = false,
                            exitCode = -1,
                            stdout = outSb.ToString().TrimEnd(),
                            stderr = ("Command timed out after " + timeoutSec + "s\n" + errSb.ToString()).TrimEnd()
                        };
                    }
                    outDone.Wait(1500);
                    errDone.Wait(1500);
                    return new
                    {
                        ok = proc.ExitCode == 0,
                        exitCode = proc.ExitCode,
                        stdout = outSb.ToString().TrimEnd(),
                        stderr = errSb.ToString().TrimEnd()
                    };
                }
            }
        }
    }
}
