// BlackBox.cs v0.2
//
// Guam SDA Clinic - BlackBox: a small "flight recorder" for Windows PCs.
//
// It runs as a Windows service (as SYSTEM) and every few seconds writes one line to a local daily log:
// CPU, DPC and interrupt time, free memory, commit, kernel pool, handles, disk latency and queue, the time the
// last log flush took, gateway ping and DNS time, the busiest process names, and the signed-in user name.
// It also copies every Critical/Error/Warning event from the System log (and error events from the
// Application log) into the same log, plus all WHEA hardware events.
//
// If the PC restarts unexpectedly, the next start of the service sees that the previous run did not end with a
// CLEAN-STOP line, and writes an UNCLEAN-RESTART line with the time of the last heartbeat. A few minutes after
// boot it asks Windows for Event 41 / 6008 / 1001 / 161, lists any new dump files, and uploads an incident
// file (and small dump files) to the upload share.
//
// "Last words": every LastWordsSeconds the service overwrites one small file on the upload share with the
// newest log lines, taken from MEMORY (not from the disk). If the PC's own disk is the part that stalls, the
// local log stops but the copy on the share keeps going until the PC dies. Every TailMinutes it also replaces a
// larger file with the last TailHours of log lines.
//
// Privacy: window titles, command lines, URLs, file names and typed text are never recorded. Process names
// (image names only) and the signed-in user name are.
//
// Modes:  BlackBox.exe /install     copy to C:\Program Files\BlackBox, create the service, start it
//         BlackBox.exe /uninstall   stop and delete the service (logs are kept)
//         BlackBox.exe /status      show the state of the service and its log
//         BlackBox.exe /selftest    test the upload share with this account (run it as SYSTEM for the real test)
//         BlackBox.exe /console     run in the foreground (testing)
//         BlackBox.exe /version
//         BlackBox.exe /service     (used by the service manager only)
//
// Build: Build-BlackBox.cmd  (uses the C# 5 compiler that ships with Windows; no SDK needed)

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Diagnostics.Eventing.Reader;
using System.Globalization;
using System.IO;
using System.Management;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.ServiceProcess;
using System.Text;
using System.Threading;
using Microsoft.Win32;

[assembly: AssemblyTitle("BlackBox")]
[assembly: AssemblyProduct("BlackBox flight recorder")]
[assembly: AssemblyCompany("Guam SDA Clinic")]
[assembly: AssemblyDescription("Records what a PC was doing just before it restarted unexpectedly.")]
[assembly: AssemblyVersion("0.2.0.0")]
[assembly: AssemblyFileVersion("0.2.0.0")]

namespace BlackBoxRecorder
{
    internal static class Ver
    {
        public const string Text = "0.2";
    }

    internal static class Paths
    {
        public static string Exe { get { return Assembly.GetExecutingAssembly().Location; } }
        public static string AppDir { get { return Path.GetDirectoryName(Exe); } }
        public static string Ini { get { return Path.Combine(AppDir, "BlackBox.ini"); } }
        public static string Data { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "BlackBox"); } }
        public static string Logs { get { return Path.Combine(Data, "Logs"); } }
    }

    internal static class Util
    {
        private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

        public static string Pc { get { return Environment.MachineName.ToUpperInvariant(); } }

        public static string Stamp(DateTime t)
        {
            return t.ToString("yyyy-MM-dd HH:mm:ss", Inv);
        }

        public static string Fmt(double v, int dec)
        {
            return v.ToString("F" + dec.ToString(Inv), Inv);
        }

        public static string Clean(string s, int max)
        {
            if (s == null) return "";
            StringBuilder sb = new StringBuilder(Math.Min(s.Length, max));
            bool lastSpace = false;
            foreach (char ch in s)
            {
                char c = ch;
                if (c < 32 || c > 126) c = ' ';
                if (c == ' ')
                {
                    if (lastSpace) continue;
                    lastSpace = true;
                }
                else
                {
                    lastSpace = false;
                }
                sb.Append(c);
                if (sb.Length >= max) break;
            }
            return sb.ToString().Trim();
        }

        public static bool TryStamp(string line, out DateTime t)
        {
            t = DateTime.MinValue;
            if (line == null || line.Length < 19) return false;
            return DateTime.TryParseExact(line.Substring(0, 19), "yyyy-MM-dd HH:mm:ss", Inv, DateTimeStyles.None, out t);
        }

        public static bool IsAdmin()
        {
            try
            {
                WindowsPrincipal p = new WindowsPrincipal(WindowsIdentity.GetCurrent());
                return p.IsInRole(WindowsBuiltInRole.Administrator);
            }
            catch (Exception)
            {
                return false;
            }
        }

        public static List<string> ReadTail(string path, int maxBytes)
        {
            List<string> res = new List<string>();
            try
            {
                using (FileStream f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                {
                    long len = f.Length;
                    long start = 0;
                    bool partial = false;
                    if (len > maxBytes)
                    {
                        start = len - maxBytes;
                        partial = true;
                    }
                    f.Seek(start, SeekOrigin.Begin);
                    byte[] buf = new byte[(int)(len - start)];
                    int got = 0;
                    while (got < buf.Length)
                    {
                        int n = f.Read(buf, got, buf.Length - got);
                        if (n <= 0) break;
                        got += n;
                    }
                    string text = Encoding.ASCII.GetString(buf, 0, got);
                    string[] parts = text.Split('\n');
                    for (int i = 0; i < parts.Length; i++)
                    {
                        if (i == 0 && partial) continue;
                        string l = parts[i].TrimEnd('\r');
                        if (l.Length > 0) res.Add(l);
                    }
                }
            }
            catch (Exception)
            {
            }
            return res;
        }

        // Opens a file for writing. A blind upload share may allow only "write data", so if the normal
        // request (GENERIC_WRITE) is refused, ask for exactly WriteData + AppendData.
        public static FileStream OpenForWrite(string path, FileMode mode, FileShare share, FileOptions opt, out string how)
        {
            try
            {
                how = "GENERIC_WRITE";
                return new FileStream(path, mode, FileAccess.Write, share, 8, opt);
            }
            catch (UnauthorizedAccessException)
            {
            }
            how = "WriteData+AppendData";
            return new FileStream(path, mode, FileSystemRights.WriteData | FileSystemRights.AppendData, share, 8, opt);
        }

        public static void SafeFlush(FileStream f)
        {
            try
            {
                f.Flush(true);
            }
            catch (UnauthorizedAccessException)
            {
                f.Flush();
            }
        }

        public static string RegText(string key, string name)
        {
            try
            {
                object o = Registry.GetValue(key, name, null);
                if (o == null) return "";
                return Clean(Convert.ToString(o, Inv), 80);
            }
            catch (Exception)
            {
                return "";
            }
        }
    }

    internal static class Native
    {
        [StructLayout(LayoutKind.Sequential)]
        internal struct FILETIME
        {
            public uint Low;
            public uint High;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct MEMORYSTATUSEX
        {
            public uint dwLength;
            public uint dwMemoryLoad;
            public ulong ullTotalPhys;
            public ulong ullAvailPhys;
            public ulong ullTotalPageFile;
            public ulong ullAvailPageFile;
            public ulong ullTotalVirtual;
            public ulong ullAvailVirtual;
            public ulong ullAvailExtendedVirtual;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct PERFORMANCE_INFORMATION
        {
            public uint cb;
            public UIntPtr CommitTotal;
            public UIntPtr CommitLimit;
            public UIntPtr CommitPeak;
            public UIntPtr PhysicalTotal;
            public UIntPtr PhysicalAvailable;
            public UIntPtr SystemCache;
            public UIntPtr KernelTotal;
            public UIntPtr KernelPaged;
            public UIntPtr KernelNonpaged;
            public UIntPtr PageSize;
            public uint HandleCount;
            public uint ProcessCount;
            public uint ThreadCount;
        }

        [DllImport("kernel32.dll")]
        internal static extern ulong GetTickCount64();

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool GetSystemTimes(out FILETIME idle, out FILETIME kernel, out FILETIME user);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX lpBuffer);

        [DllImport("psapi.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool GetPerformanceInfo(out PERFORMANCE_INFORMATION pPerformanceInformation, uint cb);

        [DllImport("kernel32.dll")]
        internal static extern uint WTSGetActiveConsoleSessionId();

        [DllImport("wtsapi32.dll", EntryPoint = "WTSQuerySessionInformationW", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        internal static extern bool WTSQuerySessionInformationW(IntPtr hServer, uint sessionId, int infoClass, out IntPtr buffer, out uint bytes);

        [DllImport("wtsapi32.dll")]
        internal static extern void WTSFreeMemory(IntPtr memory);

        public static ulong Ft(FILETIME f)
        {
            return ((ulong)f.High << 32) | f.Low;
        }
    }

    internal sealed class Config
    {
        public int IntervalSeconds = 15;
        public int LastWordsSeconds = 15;
        public int TailMinutes = 5;
        public int TailHours = 2;
        public int RetentionDays = 30;
        public int MinFreeGB = 10;
        public int NetProbeSeconds = 30;
        public int HealthMinutes = 60;
        public int MaxDumpUploadMB = 64;
        public bool UploadEnabled = true;
        public bool LastWordsEnabled = true;
        public bool UploadDumps = true;
        public string UploadPath = @"\\pcs-file-sv1\uploads";
        public string UploadPrefix = "Black-Box_";
        public string DnsProbeName = "";

        private static int ToInt(string v, int d)
        {
            int r;
            if (int.TryParse(v, NumberStyles.Integer, CultureInfo.InvariantCulture, out r)) return r;
            return d;
        }

        private static bool ToBool(string v, bool d)
        {
            string s = v.Trim().ToLowerInvariant();
            if (s == "1" || s == "true" || s == "yes" || s == "on") return true;
            if (s == "0" || s == "false" || s == "no" || s == "off") return false;
            return d;
        }

        private static int Clamp(int v, int lo, int hi)
        {
            if (v < lo) return lo;
            if (v > hi) return hi;
            return v;
        }

        private void SetValue(string k, string v)
        {
            switch (k)
            {
                case "intervalseconds": IntervalSeconds = ToInt(v, IntervalSeconds); break;
                case "lastwordsseconds": LastWordsSeconds = ToInt(v, LastWordsSeconds); break;
                case "tailminutes": TailMinutes = ToInt(v, TailMinutes); break;
                case "tailhours": TailHours = ToInt(v, TailHours); break;
                case "retentiondays": RetentionDays = ToInt(v, RetentionDays); break;
                case "minfreegb": MinFreeGB = ToInt(v, MinFreeGB); break;
                case "netprobeseconds": NetProbeSeconds = ToInt(v, NetProbeSeconds); break;
                case "healthminutes": HealthMinutes = ToInt(v, HealthMinutes); break;
                case "maxdumpuploadmb": MaxDumpUploadMB = ToInt(v, MaxDumpUploadMB); break;
                case "uploadenabled": UploadEnabled = ToBool(v, UploadEnabled); break;
                case "lastwordsenabled": LastWordsEnabled = ToBool(v, LastWordsEnabled); break;
                case "uploaddumps": UploadDumps = ToBool(v, UploadDumps); break;
                case "uploadpath": if (v.Length > 0) UploadPath = v; break;
                case "uploadprefix": if (v.Length > 0) UploadPrefix = v; break;
                case "dnsprobename": DnsProbeName = v; break;
            }
        }

        public static Config Load(string path)
        {
            Config c = new Config();
            try
            {
                if (File.Exists(path))
                {
                    foreach (string raw in File.ReadAllLines(path))
                    {
                        string line = raw.Trim();
                        if (line.Length == 0 || line[0] == ';' || line[0] == '#') continue;
                        int eq = line.IndexOf('=');
                        if (eq <= 0) continue;
                        c.SetValue(line.Substring(0, eq).Trim().ToLowerInvariant(), line.Substring(eq + 1).Trim());
                    }
                }
            }
            catch (Exception)
            {
            }
            c.IntervalSeconds = Clamp(c.IntervalSeconds, 5, 300);
            c.LastWordsSeconds = Clamp(c.LastWordsSeconds, 5, 300);
            c.TailMinutes = Clamp(c.TailMinutes, 1, 60);
            c.TailHours = Clamp(c.TailHours, 1, 12);
            c.RetentionDays = Clamp(c.RetentionDays, 1, 365);
            c.MinFreeGB = Clamp(c.MinFreeGB, 1, 500);
            c.NetProbeSeconds = Clamp(c.NetProbeSeconds, 10, 600);
            c.HealthMinutes = Clamp(c.HealthMinutes, 10, 1440);
            c.MaxDumpUploadMB = Clamp(c.MaxDumpUploadMB, 1, 2048);
            return c;
        }

        public static void WriteDefault(string path)
        {
            string[] lines = new string[]
            {
                "; BlackBox.ini - read once when the service starts. Lines starting with ; are comments.",
                "; Change a value, then restart the service:  C:\\Windows\\System32\\sc.exe stop BlackBox  then  sc.exe start BlackBox",
                "",
                "; seconds between samples (5 to 300)",
                "IntervalSeconds=15",
                "; days of local logs kept in C:\\ProgramData\\BlackBox\\Logs",
                "RetentionDays=30",
                "; stop writing the local log if C: has less free space than this (GB)",
                "MinFreeGB=10",
                "",
                "; the upload share: blind (write-only) share on the file server",
                "UploadEnabled=1",
                "UploadPath=\\\\pcs-file-sv1\\uploads",
                "UploadPrefix=Black-Box_",
                "; the 'last words' file: newest log lines, from memory, rewritten this often (seconds)",
                "LastWordsEnabled=1",
                "LastWordsSeconds=15",
                "; the tail file: the last TailHours hours of log lines, rewritten this often (minutes)",
                "TailMinutes=5",
                "TailHours=2",
                "; after an unexpected restart, upload dump files up to this size (MB)",
                "UploadDumps=1",
                "MaxDumpUploadMB=64",
                "",
                "; network probe every N seconds: ping the default gateway, and look up a random name under this domain",
                "; (empty = use the PC's own domain name). A random name is an uncached lookup that returns 'does not exist'.",
                "NetProbeSeconds=30",
                "DnsProbeName=",
                "",
                "; NVMe health and other slow checks, every N minutes",
                "HealthMinutes=60"
            };
            File.WriteAllLines(path, lines, Encoding.ASCII);
        }
    }

    // The newest log lines are kept in memory (the ring) and written to disk by a separate thread, so a stalled
    // disk can never stop the sampler or the upload of the last words.
    internal sealed class LogStore
    {
        private readonly Config cfg;
        private readonly object ringLock = new object();
        private readonly List<string> ring = new List<string>();
        private readonly int ringMax;
        private readonly object pendLock = new object();
        private readonly Queue<string> pending = new Queue<string>();
        private readonly AutoResetEvent wake = new AutoResetEvent(false);
        private Thread writer;
        private volatile bool stopping;
        private FileStream fs;
        private string fsDay = "";
        private List<string> carry = new List<string>();
        private DateTime nextSpace = DateTime.MinValue;
        private DateTime nextClean = DateTime.MinValue;
        public volatile int LastFlushMs;
        public volatile bool Paused;

        public LogStore(Config c)
        {
            cfg = c;
            ringMax = Math.Max(400, (c.TailHours * 3600) / Math.Max(1, c.IntervalSeconds) + 600);
        }

        public void Start()
        {
            writer = new Thread(WriterLoop);
            writer.Name = "BlackBox-writer";
            writer.IsBackground = true;
            writer.Start();
        }

        public void Add(string line)
        {
            lock (ringLock)
            {
                ring.Add(line);
                if (ring.Count > ringMax) ring.RemoveRange(0, ring.Count - ringMax);
            }
            if (Paused) return;
            lock (pendLock)
            {
                pending.Enqueue(line);
                while (pending.Count > 20000) pending.Dequeue();
            }
            wake.Set();
        }

        public string[] Last(int n)
        {
            lock (ringLock)
            {
                int take = Math.Min(n, ring.Count);
                string[] r = new string[take];
                ring.CopyTo(ring.Count - take, r, 0, take);
                return r;
            }
        }

        public string[] SnapshotSince(DateTime since)
        {
            List<string> r = new List<string>();
            lock (ringLock)
            {
                foreach (string s in ring)
                {
                    DateTime t;
                    if (Util.TryStamp(s, out t) && t >= since) r.Add(s);
                }
            }
            return r.ToArray();
        }

        public void Stop(int waitMs)
        {
            stopping = true;
            wake.Set();
            try
            {
                if (writer != null) writer.Join(waitMs);
            }
            catch (Exception)
            {
            }
        }

        private void WriterLoop()
        {
            while (true)
            {
                wake.WaitOne(2000);
                try
                {
                    PeriodicChecks();
                    List<string> batch = new List<string>(carry);
                    carry = new List<string>();
                    lock (pendLock)
                    {
                        while (pending.Count > 0) batch.Add(pending.Dequeue());
                    }
                    if (batch.Count > 0)
                    {
                        try
                        {
                            WriteBatch(batch);
                        }
                        catch (Exception)
                        {
                            CloseFile();
                            if (batch.Count > 5000) batch.RemoveRange(0, batch.Count - 5000);
                            carry = batch;
                        }
                    }
                }
                catch (Exception)
                {
                }
                if (stopping)
                {
                    bool empty;
                    lock (pendLock)
                    {
                        empty = pending.Count == 0;
                    }
                    if (empty) break;
                }
            }
            CloseFile();
        }

        private void PeriodicChecks()
        {
            DateTime now = DateTime.Now;
            if (now >= nextSpace)
            {
                nextSpace = now.AddSeconds(60);
                try
                {
                    DriveInfo di = new DriveInfo(Path.GetPathRoot(Paths.Data));
                    bool low = di.AvailableFreeSpace < (long)cfg.MinFreeGB * 1073741824L;
                    if (low && !Paused)
                    {
                        lock (pendLock)
                        {
                            pending.Enqueue(Util.Stamp(now) + " N LOGGING-PAUSED free disk space is below " + cfg.MinFreeGB + " GB; samples are still sent off the PC");
                        }
                        Paused = true;
                    }
                    else if (!low && Paused)
                    {
                        Paused = false;
                        Add(Util.Stamp(now) + " N LOGGING-RESUMED");
                    }
                }
                catch (Exception)
                {
                }
            }
            if (now >= nextClean)
            {
                nextClean = now.AddHours(6);
                CleanOld();
            }
        }

        private void CleanOld()
        {
            try
            {
                if (!Directory.Exists(Paths.Logs)) return;
                DateTime limit = DateTime.Now.Date.AddDays(-cfg.RetentionDays);
                foreach (string f in Directory.GetFiles(Paths.Logs, "BlackBox_*.log"))
                {
                    string name = Path.GetFileNameWithoutExtension(f);
                    if (name.Length < 17) continue;
                    DateTime d;
                    if (DateTime.TryParseExact(name.Substring(9, 8), "yyyyMMdd", CultureInfo.InvariantCulture, DateTimeStyles.None, out d) && d < limit)
                    {
                        try
                        {
                            File.Delete(f);
                        }
                        catch (Exception)
                        {
                        }
                    }
                }
            }
            catch (Exception)
            {
            }
        }

        private void WriteBatch(List<string> batch)
        {
            string day = DateTime.Now.ToString("yyyyMMdd", CultureInfo.InvariantCulture);
            if (fs == null || fsDay != day)
            {
                CloseFile();
                Directory.CreateDirectory(Paths.Logs);
                string p = Path.Combine(Paths.Logs, "BlackBox_" + day + ".log");
                fs = new FileStream(p, FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete, 4096, FileOptions.WriteThrough);
                fsDay = day;
            }
            StringBuilder sb = new StringBuilder();
            foreach (string s in batch) sb.Append(s).Append("\r\n");
            byte[] bytes = Encoding.ASCII.GetBytes(sb.ToString());
            Stopwatch sw = Stopwatch.StartNew();
            fs.Write(bytes, 0, bytes.Length);
            fs.Flush(true);
            sw.Stop();
            LastFlushMs = (int)Math.Min(sw.ElapsedMilliseconds, 2000000000L);
            if (sw.ElapsedMilliseconds >= 3000)
            {
                lock (pendLock)
                {
                    pending.Enqueue(Util.Stamp(DateTime.Now) + " N DISKSTALL a log write plus flush took " + sw.ElapsedMilliseconds + " ms");
                }
            }
        }

        private void CloseFile()
        {
            try
            {
                if (fs != null) fs.Dispose();
            }
            catch (Exception)
            {
            }
            fs = null;
            fsDay = "";
        }
    }

    internal sealed class NetProbe
    {
        private readonly Config cfg;
        private readonly LogStore store;
        private readonly ManualResetEvent stop;
        private readonly Random rnd = new Random();
        private Thread th;
        private string gw = "?";
        public volatile int GwMs = -2;
        public volatile int DnsMs = -2;

        public NetProbe(Config c, LogStore s, ManualResetEvent stopEvent)
        {
            cfg = c;
            store = s;
            stop = stopEvent;
        }

        public void Start()
        {
            th = new Thread(Run);
            th.Name = "BlackBox-net";
            th.IsBackground = true;
            th.Start();
        }

        private void Run()
        {
            while (true)
            {
                try
                {
                    Probe();
                }
                catch (Exception)
                {
                }
                if (stop.WaitOne(cfg.NetProbeSeconds * 1000)) return;
            }
        }

        private static string FindGateway()
        {
            try
            {
                foreach (NetworkInterface n in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (n.OperationalStatus != OperationalStatus.Up) continue;
                    if (n.NetworkInterfaceType == NetworkInterfaceType.Loopback || n.NetworkInterfaceType == NetworkInterfaceType.Tunnel) continue;
                    foreach (GatewayIPAddressInformation g in n.GetIPProperties().GatewayAddresses)
                    {
                        if (g.Address.AddressFamily == AddressFamily.InterNetwork && !g.Address.Equals(IPAddress.Any)) return g.Address.ToString();
                    }
                }
            }
            catch (Exception)
            {
            }
            return "";
        }

        private void Probe()
        {
            string g = FindGateway();
            if (g != gw)
            {
                gw = g;
                store.Add(Util.Stamp(DateTime.Now) + " N NET gateway=" + (g.Length == 0 ? "none" : g));
            }
            if (g.Length == 0)
            {
                GwMs = -1;
            }
            else
            {
                try
                {
                    using (Ping p = new Ping())
                    {
                        PingReply r = p.Send(g, 1000);
                        GwMs = (r.Status == IPStatus.Success) ? (int)r.RoundtripTime : -1;
                    }
                }
                catch (Exception)
                {
                    GwMs = -1;
                }
            }
            string dom = cfg.DnsProbeName;
            if (string.IsNullOrEmpty(dom))
            {
                try
                {
                    dom = IPGlobalProperties.GetIPGlobalProperties().DomainName;
                }
                catch (Exception)
                {
                    dom = "";
                }
            }
            if (string.IsNullOrEmpty(dom))
            {
                DnsMs = -2;
                return;
            }
            string name = "bb" + rnd.Next(100000, 999999).ToString(CultureInfo.InvariantCulture) + "." + dom;
            Stopwatch sw = Stopwatch.StartNew();
            bool ok;
            try
            {
                Dns.GetHostAddresses(name);
                ok = true;
            }
            catch (SocketException ex)
            {
                ok = (ex.SocketErrorCode == SocketError.HostNotFound || ex.SocketErrorCode == SocketError.NoData);
            }
            catch (Exception)
            {
                ok = false;
            }
            sw.Stop();
            DnsMs = ok ? (int)sw.ElapsedMilliseconds : -1;
        }
    }

    internal sealed class Sampler
    {
        private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;
        private PerformanceCounter cDpc, cInt, cPgIn, cDskR, cDskW, cDskQ, cDskIdle;
        private int tries;
        private bool havePrev;
        private ulong pIdle, pKernel, pUser;
        private readonly Dictionary<int, double> prevProc = new Dictionary<int, double>();
        private readonly Stopwatch clock = Stopwatch.StartNew();
        private double prevProcAt = -1;
        private string user = "";
        private DateTime userAt = DateTime.MinValue;

        private static PerformanceCounter Mk(string cat, string name, string inst)
        {
            try
            {
                PerformanceCounter c = new PerformanceCounter(cat, name, inst, true);
                try
                {
                    c.NextValue();
                }
                catch (Exception)
                {
                }
                return c;
            }
            catch (Exception)
            {
                return null;
            }
        }

        private static double Rd(PerformanceCounter c)
        {
            if (c == null) return -1;
            try
            {
                return c.NextValue();
            }
            catch (Exception)
            {
                return -1;
            }
        }

        private void EnsureCounters()
        {
            if (cDpc != null && cInt != null && cPgIn != null && cDskR != null && cDskW != null && cDskQ != null && cDskIdle != null) return;
            if (tries > 0 && (tries % 10) != 0)
            {
                tries++;
                return;
            }
            tries++;
            if (cDpc == null) cDpc = Mk("Processor", "% DPC Time", "_Total");
            if (cInt == null) cInt = Mk("Processor", "% Interrupt Time", "_Total");
            if (cPgIn == null) cPgIn = Mk("Memory", "Pages Input/sec", "");
            if (cDskR == null) cDskR = Mk("PhysicalDisk", "Avg. Disk sec/Read", "_Total");
            if (cDskW == null) cDskW = Mk("PhysicalDisk", "Avg. Disk sec/Write", "_Total");
            if (cDskQ == null) cDskQ = Mk("PhysicalDisk", "Current Disk Queue Length", "_Total");
            if (cDskIdle == null) cDskIdle = Mk("PhysicalDisk", "% Idle Time", "_Total");
        }

        private static string Num(double v, int dec)
        {
            if (v < 0) return "na";
            return Util.Fmt(v, dec);
        }

        private static void Kv(StringBuilder sb, string k, string v)
        {
            sb.Append(' ').Append(k).Append('=').Append(v);
        }

        private string CurrentUser()
        {
            if ((DateTime.Now - userAt).TotalSeconds < 60) return user;
            userAt = DateTime.Now;
            string u = "";
            try
            {
                uint sid = Native.WTSGetActiveConsoleSessionId();
                if (sid != 0xFFFFFFFF)
                {
                    IntPtr buf;
                    uint n;
                    if (Native.WTSQuerySessionInformationW(IntPtr.Zero, sid, 5, out buf, out n))
                    {
                        u = Marshal.PtrToStringUni(buf);
                        Native.WTSFreeMemory(buf);
                    }
                }
            }
            catch (Exception)
            {
            }
            user = string.IsNullOrEmpty(u) ? "none" : Util.Clean(u, 40);
            return user;
        }

        private static void AddTo(Dictionary<string, double> d, string key, double v)
        {
            double cur;
            if (d.TryGetValue(key, out cur)) d[key] = cur + v;
            else d[key] = v;
        }

        private static string TopList(Dictionary<string, double> d, int n, double min, int dec)
        {
            List<KeyValuePair<string, double>> l = new List<KeyValuePair<string, double>>(d);
            l.Sort(delegate(KeyValuePair<string, double> a, KeyValuePair<string, double> b) { return b.Value.CompareTo(a.Value); });
            StringBuilder sb = new StringBuilder();
            int taken = 0;
            foreach (KeyValuePair<string, double> kv in l)
            {
                if (kv.Value < min) break;
                if (taken > 0) sb.Append(',');
                sb.Append(Util.Clean(kv.Key, 24).Replace(' ', '_')).Append(':').Append(Util.Fmt(kv.Value, dec));
                taken++;
                if (taken >= n) break;
            }
            return sb.ToString();
        }

        private void TopProcs(out string cpuTop, out string memTop)
        {
            cpuTop = "";
            memTop = "";
            double now = clock.Elapsed.TotalSeconds;
            double dt = (prevProcAt < 0) ? 0 : (now - prevProcAt);
            Dictionary<string, double> cpuBy = new Dictionary<string, double>();
            Dictionary<string, double> memBy = new Dictionary<string, double>();
            Dictionary<int, double> cur = new Dictionary<int, double>();
            Process[] all;
            try
            {
                all = Process.GetProcesses();
            }
            catch (Exception)
            {
                return;
            }
            foreach (Process p in all)
            {
                try
                {
                    string name = p.ProcessName;
                    if (name == "Idle") continue;
                    int id = p.Id;
                    double cpuSec = -1;
                    try
                    {
                        cpuSec = p.TotalProcessorTime.TotalSeconds;
                    }
                    catch (Exception)
                    {
                    }
                    if (cpuSec >= 0)
                    {
                        cur[id] = cpuSec;
                        double prev;
                        if (dt > 0 && prevProc.TryGetValue(id, out prev))
                        {
                            double pct = (cpuSec - prev) / dt / Environment.ProcessorCount * 100.0;
                            if (pct > 0) AddTo(cpuBy, name, pct);
                        }
                    }
                    double mb = 0;
                    try
                    {
                        mb = p.WorkingSet64 / 1048576.0;
                    }
                    catch (Exception)
                    {
                    }
                    if (mb > 0) AddTo(memBy, name, mb);
                }
                catch (Exception)
                {
                }
                finally
                {
                    p.Dispose();
                }
            }
            prevProc.Clear();
            foreach (KeyValuePair<int, double> kv in cur) prevProc[kv.Key] = kv.Value;
            prevProcAt = now;
            cpuTop = TopList(cpuBy, 3, 1.0, 1);
            memTop = TopList(memBy, 2, 100.0, 0);
        }

        public string Build(long seq, LogStore store, NetProbe net, Uploader up)
        {
            EnsureCounters();
            StringBuilder sb = new StringBuilder(340);
            sb.Append(Util.Stamp(DateTime.Now)).Append(" S");
            Kv(sb, "hb", seq.ToString(Inv));
            Kv(sb, "up", ((long)(Native.GetTickCount64() / 1000UL)).ToString(Inv));

            double cpu = -1;
            Native.FILETIME fi, fk, fu;
            if (Native.GetSystemTimes(out fi, out fk, out fu))
            {
                ulong i = Native.Ft(fi);
                ulong k = Native.Ft(fk);
                ulong u = Native.Ft(fu);
                if (havePrev)
                {
                    ulong di = i - pIdle;
                    ulong dk = k - pKernel;
                    ulong du = u - pUser;
                    ulong tot = dk + du;
                    if (tot > 0 && di <= tot) cpu = 100.0 * (double)(tot - di) / (double)tot;
                }
                pIdle = i;
                pKernel = k;
                pUser = u;
                havePrev = true;
            }
            Kv(sb, "cpu", Num(cpu, 1));
            Kv(sb, "dpc", Num(Rd(cDpc), 1));
            Kv(sb, "int", Num(Rd(cInt), 1));

            long memfree = -1;
            Native.MEMORYSTATUSEX ms = new Native.MEMORYSTATUSEX();
            ms.dwLength = (uint)Marshal.SizeOf(typeof(Native.MEMORYSTATUSEX));
            if (Native.GlobalMemoryStatusEx(ref ms)) memfree = (long)(ms.ullAvailPhys / 1048576UL);
            Kv(sb, "memfree", memfree < 0 ? "na" : memfree.ToString(Inv));

            Native.PERFORMANCE_INFORMATION pi;
            uint cb = (uint)Marshal.SizeOf(typeof(Native.PERFORMANCE_INFORMATION));
            if (Native.GetPerformanceInfo(out pi, cb))
            {
                ulong page = pi.PageSize.ToUInt64();
                ulong limit = pi.CommitLimit.ToUInt64();
                double commit = limit > 0 ? 100.0 * (double)pi.CommitTotal.ToUInt64() / (double)limit : -1;
                Kv(sb, "commit", Num(commit, 0));
                Kv(sb, "npool", ((long)(pi.KernelNonpaged.ToUInt64() * page / 1048576UL)).ToString(Inv));
                Kv(sb, "ppool", ((long)(pi.KernelPaged.ToUInt64() * page / 1048576UL)).ToString(Inv));
                Kv(sb, "procs", pi.ProcessCount.ToString(Inv));
                Kv(sb, "thr", pi.ThreadCount.ToString(Inv));
                Kv(sb, "hnd", pi.HandleCount.ToString(Inv));
            }
            else
            {
                Kv(sb, "commit", "na");
            }
            Kv(sb, "pgin", Num(Rd(cPgIn), 0));

            double dr = Rd(cDskR);
            double dw = Rd(cDskW);
            double idle = Rd(cDskIdle);
            Kv(sb, "dskr", dr < 0 ? "na" : Util.Fmt(dr * 1000.0, 1));
            Kv(sb, "dskw", dw < 0 ? "na" : Util.Fmt(dw * 1000.0, 1));
            Kv(sb, "dskq", Num(Rd(cDskQ), 0));
            Kv(sb, "dskbusy", idle < 0 ? "na" : Util.Fmt(Math.Max(0, 100.0 - idle), 0));
            Kv(sb, "flush", store.LastFlushMs.ToString(Inv));

            int g = net.GwMs;
            int d = net.DnsMs;
            Kv(sb, "gw", g == -2 ? "na" : (g < 0 ? "fail" : g.ToString(Inv)));
            Kv(sb, "dns", d == -2 ? "na" : (d < 0 ? "fail" : d.ToString(Inv)));
            if (up != null) Kv(sb, "ul", up.Ok.ToString(Inv) + "/" + up.Fail.ToString(Inv));

            string cpuTop, memTop;
            TopProcs(out cpuTop, out memTop);
            Kv(sb, "top", cpuTop.Length == 0 ? "-" : cpuTop);
            Kv(sb, "mem", memTop.Length == 0 ? "-" : memTop);
            Kv(sb, "user", CurrentUser());
            return sb.ToString();
        }
    }

    internal sealed class EventTap : IDisposable
    {
        private readonly LogStore store;
        private readonly List<EventLogWatcher> watchers = new List<EventLogWatcher>();

        public EventTap(LogStore s)
        {
            store = s;
        }

        public void Start()
        {
            AddWatcher("System", "*[System[(Level=1 or Level=2 or Level=3)]]", true);
            AddWatcher("System", "*[System[Provider[@Name='Microsoft-Windows-WHEA-Logger'] and (Level=4 or Level=0)]]", true);
            AddWatcher("System", "*[System[Provider[@Name='Microsoft-Windows-Kernel-Power'] and (EventID=42 or EventID=107 or EventID=506 or EventID=507)]]", true);
            AddWatcher("Application", "*[System[(Level=1 or Level=2)]]", false);
        }

        private void AddWatcher(string log, string xpath, bool describe)
        {
            try
            {
                EventLogQuery q = new EventLogQuery(log, PathType.LogName, xpath);
                EventLogWatcher w = new EventLogWatcher(q);
                string logName = log;
                bool desc = describe;
                w.EventRecordWritten += delegate(object sender, EventRecordWrittenEventArgs e)
                {
                    Handle(logName, desc, e);
                };
                w.Enabled = true;
                watchers.Add(w);
            }
            catch (Exception ex)
            {
                store.Add(Util.Stamp(DateTime.Now) + " N EVENTTAP-FAIL log=" + log + " " + Util.Clean(ex.GetType().Name + " " + ex.Message, 160));
            }
        }

        private static string LevelName(int lvl)
        {
            if (lvl == 1) return "CRIT";
            if (lvl == 2) return "ERROR";
            if (lvl == 3) return "WARN";
            return "INFO";
        }

        private void Handle(string log, bool describe, EventRecordWrittenEventArgs e)
        {
            try
            {
                EventRecord r = e.EventRecord;
                if (r == null) return;
                using (r)
                {
                    string desc = "";
                    if (describe)
                    {
                        try
                        {
                            desc = r.FormatDescription();
                        }
                        catch (Exception)
                        {
                        }
                    }
                    int lvl = r.Level.HasValue ? (int)r.Level.Value : 4;
                    DateTime t = r.TimeCreated.HasValue ? r.TimeCreated.Value : DateTime.Now;
                    string line = Util.Stamp(t) + " E " + log + "|" + Util.Clean(r.ProviderName, 60).Replace(' ', '_') + "|id=" + r.Id.ToString(CultureInfo.InvariantCulture) + "|" + LevelName(lvl) + "|" + Util.Clean(desc, 170);
                    store.Add(line);
                }
            }
            catch (Exception)
            {
            }
        }

        public void Dispose()
        {
            foreach (EventLogWatcher w in watchers)
            {
                try
                {
                    w.Enabled = false;
                    w.Dispose();
                }
                catch (Exception)
                {
                }
            }
            watchers.Clear();
        }
    }

    // Sends the "last words", the tail and incident files to the upload share. Everything here is wrapped in
    // try/catch and counted, so a share that does not work shows up in the log as UPLOAD-FAIL lines.
    internal sealed class Uploader
    {
        private sealed class Job
        {
            public string Name;
            public string Text;
            public string Src;
        }

        private readonly Config cfg;
        private readonly LogStore store;
        private readonly ManualResetEvent stop;
        private readonly Queue<Job> jobs = new Queue<Job>();
        private readonly object jobLock = new object();
        private readonly object handleLock = new object();
        private readonly Random rnd = new Random();
        private FileStream lastFs;
        private Thread th;
        private long lastSeq;
        private DateTime nextFailNote = DateTime.MinValue;
        private bool firstLastOk;
        private bool firstTailOk;
        public int Ok;
        public int Fail;
        public volatile int LastMs = -1;

        public Uploader(Config c, LogStore s, ManualResetEvent stopEvent)
        {
            cfg = c;
            store = s;
            stop = stopEvent;
        }

        public void Start()
        {
            th = new Thread(Run);
            th.Name = "BlackBox-upload";
            th.IsBackground = true;
            th.Start();
        }

        private string Target(string suffix)
        {
            return Path.Combine(cfg.UploadPath, cfg.UploadPrefix + Util.Pc + suffix);
        }

        public void QueueText(string name, string text)
        {
            Job j = new Job();
            j.Name = name;
            j.Text = text;
            lock (jobLock)
            {
                jobs.Enqueue(j);
            }
        }

        public void QueueFile(string name, string src)
        {
            Job j = new Job();
            j.Name = name;
            j.Src = src;
            lock (jobLock)
            {
                jobs.Enqueue(j);
            }
        }

        private void Failed(string what, Exception ex)
        {
            Interlocked.Increment(ref Fail);
            DateTime now = DateTime.Now;
            if (now >= nextFailNote)
            {
                nextFailNote = now.AddMinutes(10);
                string msg = (ex == null) ? "" : (ex.GetType().Name + ": " + ex.Message);
                store.Add(Util.Stamp(now) + " N UPLOAD-FAIL " + what + " path=" + cfg.UploadPath + " " + Util.Clean(msg, 200));
            }
        }

        private void Run()
        {
            DateTime now = DateTime.Now;
            DateTime nextLast = now.AddSeconds(rnd.Next(1, Math.Max(2, cfg.LastWordsSeconds)));
            DateTime nextTail = now.AddSeconds(30 + rnd.Next(0, 60));
            while (!stop.WaitOne(1000))
            {
                now = DateTime.Now;
                try
                {
                    Job j = null;
                    lock (jobLock)
                    {
                        if (jobs.Count > 0) j = jobs.Dequeue();
                    }
                    if (j != null) DoJob(j);
                    if (cfg.LastWordsEnabled && now >= nextLast)
                    {
                        bool ok = DoLast();
                        nextLast = DateTime.Now.AddSeconds(ok ? cfg.LastWordsSeconds : Math.Max(cfg.LastWordsSeconds, 60));
                    }
                    if (now >= nextTail)
                    {
                        bool ok2 = DoTail();
                        nextTail = DateTime.Now.AddMinutes(ok2 ? cfg.TailMinutes : 2);
                    }
                }
                catch (Exception ex)
                {
                    Failed("upload loop", ex);
                }
            }
        }

        private bool OpenLast()
        {
            string[] suffixes = new string[] { "_last.txt", "_last-2.txt", "_last-3.txt" };
            Exception first = null;
            foreach (string suf in suffixes)
            {
                try
                {
                    string how;
                    lastFs = Util.OpenForWrite(Target(suf), FileMode.OpenOrCreate, FileShare.ReadWrite, FileOptions.WriteThrough, out how);
                    store.Add(Util.Stamp(DateTime.Now) + " N UPLOAD-OPEN file=" + cfg.UploadPrefix + Util.Pc + suf + " access=" + how);
                    return true;
                }
                catch (UnauthorizedAccessException ex)
                {
                    if (first == null) first = ex;
                }
                catch (Exception ex)
                {
                    Failed("open " + suf, ex);
                    return false;
                }
            }
            Failed("open (access denied on every name)", first);
            return false;
        }

        private void CloseLast()
        {
            try
            {
                if (lastFs != null) lastFs.Dispose();
            }
            catch (Exception)
            {
            }
            lastFs = null;
        }

        private byte[] BuildLast()
        {
            const int size = 8192;
            string head = "BLACKBOX-LAST v" + Ver.Text + " computer=" + Util.Pc + " written=" + Util.Stamp(DateTime.Now)
                + " uptime_s=" + ((long)(Native.GetTickCount64() / 1000UL)).ToString(CultureInfo.InvariantCulture)
                + " seq=" + (++lastSeq).ToString(CultureInfo.InvariantCulture) + "\r\n";
            string[] tail = store.Last(40);
            int budget = size - head.Length - 2;
            List<string> keep = new List<string>();
            int used = 0;
            for (int i = tail.Length - 1; i >= 0; i--)
            {
                int l = tail[i].Length + 2;
                if (used + l > budget) break;
                keep.Insert(0, tail[i]);
                used += l;
            }
            StringBuilder sb = new StringBuilder();
            sb.Append(head);
            foreach (string s in keep) sb.Append(s).Append("\r\n");
            byte[] text = Encoding.ASCII.GetBytes(sb.ToString());
            byte[] buf = new byte[size];
            for (int i = 0; i < size; i++) buf[i] = (byte)' ';
            Array.Copy(text, buf, Math.Min(text.Length, size - 2));
            buf[size - 2] = (byte)'\r';
            buf[size - 1] = (byte)'\n';
            return buf;
        }

        private bool DoLast()
        {
            byte[] data = BuildLast();
            Stopwatch sw = Stopwatch.StartNew();
            try
            {
                lock (handleLock)
                {
                    if (lastFs == null)
                    {
                        if (!OpenLast()) return false;
                    }
                    lastFs.Position = 0;
                    lastFs.Write(data, 0, data.Length);
                    Util.SafeFlush(lastFs);
                }
                sw.Stop();
                LastMs = (int)Math.Min(sw.ElapsedMilliseconds, 2000000000L);
                Interlocked.Increment(ref Ok);
                if (!firstLastOk)
                {
                    firstLastOk = true;
                    store.Add(Util.Stamp(DateTime.Now) + " N UPLOAD-OK last-words file written, " + LastMs + " ms");
                }
                return true;
            }
            catch (Exception ex)
            {
                lock (handleLock)
                {
                    CloseLast();
                }
                Failed("last-words write", ex);
                return false;
            }
        }

        private bool DoTail()
        {
            try
            {
                string[] lines = store.SnapshotSince(DateTime.Now.AddHours(-cfg.TailHours));
                const int maxBytes = 512 * 1024;
                int used = 0;
                int startIdx = lines.Length;
                for (int i = lines.Length - 1; i >= 0; i--)
                {
                    int l = lines[i].Length + 2;
                    if (used + l > maxBytes) break;
                    used += l;
                    startIdx = i;
                }
                StringBuilder sb = new StringBuilder();
                sb.Append("BLACKBOX-TAIL v").Append(Ver.Text).Append(" computer=").Append(Util.Pc).Append(" written=").Append(Util.Stamp(DateTime.Now));
                sb.Append(" lines=").Append((lines.Length - startIdx).ToString(CultureInfo.InvariantCulture)).Append("\r\n");
                for (int i = startIdx; i < lines.Length; i++) sb.Append(lines[i]).Append("\r\n");
                byte[] data = Encoding.ASCII.GetBytes(sb.ToString());
                Stopwatch sw = Stopwatch.StartNew();
                string how;
                using (FileStream f = Util.OpenForWrite(Target(".txt"), FileMode.OpenOrCreate, FileShare.Read, FileOptions.WriteThrough, out how))
                {
                    f.Write(data, 0, data.Length);
                    f.SetLength(data.Length);
                    Util.SafeFlush(f);
                }
                sw.Stop();
                Interlocked.Increment(ref Ok);
                if (!firstTailOk)
                {
                    firstTailOk = true;
                    store.Add(Util.Stamp(DateTime.Now) + " N UPLOAD-OK tail file written, " + data.Length + " bytes, " + sw.ElapsedMilliseconds + " ms, access=" + how);
                }
                return true;
            }
            catch (Exception ex)
            {
                Failed("tail write", ex);
                return false;
            }
        }

        private static void CopyInto(string src, FileStream dst)
        {
            using (FileStream s = new FileStream(src, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                byte[] buf = new byte[65536];
                int n;
                while ((n = s.Read(buf, 0, buf.Length)) > 0) dst.Write(buf, 0, n);
            }
        }

        private void DoJob(Job j)
        {
            string stem = Path.GetFileNameWithoutExtension(j.Name);
            string ext = Path.GetExtension(j.Name);
            for (int i = 0; i < 6; i++)
            {
                string nm = (i == 0) ? j.Name : (stem + "-" + (i + 1).ToString(CultureInfo.InvariantCulture) + ext);
                try
                {
                    string how;
                    using (FileStream f = Util.OpenForWrite(Path.Combine(cfg.UploadPath, nm), FileMode.CreateNew, FileShare.None, FileOptions.WriteThrough, out how))
                    {
                        if (j.Text != null)
                        {
                            byte[] b = Encoding.ASCII.GetBytes(j.Text);
                            f.Write(b, 0, b.Length);
                        }
                        else
                        {
                            CopyInto(j.Src, f);
                        }
                        Util.SafeFlush(f);
                    }
                    Interlocked.Increment(ref Ok);
                    store.Add(Util.Stamp(DateTime.Now) + " N UPLOAD-OK file=" + nm);
                    return;
                }
                catch (IOException ex)
                {
                    int code = Marshal.GetHRForException(ex) & 0xFFFF;
                    if (code == 80 || code == 183) continue;
                    Failed("send " + nm, ex);
                    return;
                }
                catch (Exception ex)
                {
                    Failed("send " + nm, ex);
                    return;
                }
            }
            Failed("send " + j.Name + " (name already taken 6 times)", null);
        }

        // Called while the service is stopping (after the local log is flushed): one more last-words write and tail, bounded to 2 seconds.
        public void FinalWrite()
        {
            if (!cfg.UploadEnabled) return;
            Thread t = new Thread(delegate()
            {
                try
                {
                    if (cfg.LastWordsEnabled) DoLast();
                    DoTail();
                }
                catch (Exception)
                {
                }
            });
            t.IsBackground = true;
            t.Start();
            t.Join(2000);
        }

        public void Close()
        {
            lock (handleLock)
            {
                CloseLast();
            }
        }
    }

    internal sealed class PrevRun
    {
        public string Kind = "first";
        public DateTime LastAlive = DateTime.MinValue;
        public string LastLine = "";
        public List<string> Window = new List<string>();
    }

    internal sealed class Recorder
    {
        private Config cfg;
        private LogStore store;
        private Sampler sampler;
        private NetProbe net;
        private Uploader up;
        private EventTap tap;
        private PrevRun prev;
        private readonly ManualResetEvent stop = new ManualResetEvent(false);
        private readonly object stopLock = new object();
        private readonly HashSet<string> sentDumps = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private bool stopped;
        private DateTime startedAt;

        public void Start()
        {
            cfg = Config.Load(Paths.Ini);
            try
            {
                Directory.CreateDirectory(Paths.Logs);
            }
            catch (Exception)
            {
            }
            store = new LogStore(cfg);
            prev = DetectPrevious();
            store.Start();
            startedAt = DateTime.Now;
            store.Add(Util.Stamp(startedAt) + " N START v" + Ver.Text + " pc=" + Util.Pc + " " + SystemFacts() + " interval=" + cfg.IntervalSeconds + "s upload=" + (cfg.UploadEnabled ? cfg.UploadPath : "off") + " lastwords=" + (cfg.LastWordsEnabled ? cfg.LastWordsSeconds + "s" : "off"));
            if (prev.Kind == "unclean")
            {
                double gap = (startedAt - prev.LastAlive).TotalSeconds;
                store.Add(Util.Stamp(startedAt) + " N UNCLEAN-RESTART the previous run did not end with a clean stop; last_heartbeat=" + Util.Stamp(prev.LastAlive) + " gap_s=" + Util.Fmt(gap, 0) + " (includes the time the PC was off or starting)");
            }
            else if (prev.Kind == "clean")
            {
                store.Add(Util.Stamp(startedAt) + " N PREVIOUS-RUN ended cleanly at " + Util.Stamp(prev.LastAlive));
            }
            else
            {
                store.Add(Util.Stamp(startedAt) + " N FIRST-RUN no earlier log found");
            }

            sampler = new Sampler();
            net = new NetProbe(cfg, store, stop);
            net.Start();
            if (cfg.UploadEnabled)
            {
                up = new Uploader(cfg, store, stop);
                up.Start();
            }
            tap = new EventTap(store);
            tap.Start();

            Thread st = new Thread(SampleLoop);
            st.Name = "BlackBox-sampler";
            st.IsBackground = true;
            st.Start();

            Thread ht = new Thread(HealthLoop);
            ht.Name = "BlackBox-health";
            ht.IsBackground = true;
            ht.Start();

            if (prev.Kind == "unclean")
            {
                Thread pt = new Thread(PostBootLoop);
                pt.Name = "BlackBox-postboot";
                pt.IsBackground = true;
                pt.Start();
            }
        }

        public void Note(string text)
        {
            if (store != null) store.Add(Util.Stamp(DateTime.Now) + " N " + Util.Clean(text, 300));
        }

        public void Stop(bool clean, string reason)
        {
            lock (stopLock)
            {
                if (stopped) return;
                stopped = true;
            }
            try
            {
                stop.Set();
                if (clean && store != null) store.Add(Util.Stamp(DateTime.Now) + " N CLEAN-STOP reason=" + reason);
                if (tap != null) tap.Dispose();
                if (store != null) store.Stop(2500);
                if (up != null) up.FinalWrite();
            }
            catch (Exception)
            {
            }
            if (up != null) up.Close();
        }

        private static string SystemFacts()
        {
            string nt = @"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion";
            string build = Util.RegText(nt, "CurrentBuildNumber") + "." + Util.RegText(nt, "UBR");
            string bios = Util.RegText(@"HKEY_LOCAL_MACHINE\HARDWARE\DESCRIPTION\System\BIOS", "BIOSVersion");
            string model = Util.RegText(@"HKEY_LOCAL_MACHINE\HARDWARE\DESCRIPTION\System\BIOS", "SystemProductName");
            string sac = Util.RegText(@"HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\CI\Policy", "VerifiedAndReputablePolicyState");
            string cc = @"HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\CrashControl";
            string dump = Util.RegText(cc, "CrashDumpEnabled");
            string auto = Util.RegText(cc, "AutoReboot");
            string free = "";
            try
            {
                DriveInfo di = new DriveInfo(Path.GetPathRoot(Paths.Data));
                free = Util.Fmt(di.AvailableFreeSpace / 1073741824.0, 1);
            }
            catch (Exception)
            {
            }
            return "build=" + build + " model=" + model.Replace(' ', '_') + " bios=" + bios.Replace(' ', '_') + " sac=" + (sac.Length == 0 ? "na" : sac) + " dumpmode=" + dump + " autoreboot=" + auto + " cfree_gb=" + free;
        }

        private PrevRun DetectPrevious()
        {
            PrevRun p = new PrevRun();
            try
            {
                if (!Directory.Exists(Paths.Logs)) return p;
                string[] files = Directory.GetFiles(Paths.Logs, "BlackBox_*.log");
                if (files.Length == 0) return p;
                Array.Sort(files, StringComparer.OrdinalIgnoreCase);
                List<string> all = new List<string>();
                for (int i = Math.Max(0, files.Length - 3); i < files.Length; i++) all.AddRange(Util.ReadTail(files[i], 400 * 1024));
                string lastLine = null;
                DateTime lastT = DateTime.MinValue;
                for (int i = all.Count - 1; i >= 0; i--)
                {
                    DateTime t;
                    if (Util.TryStamp(all[i], out t))
                    {
                        lastLine = all[i];
                        lastT = t;
                        break;
                    }
                }
                if (lastLine == null) return p;
                p.LastAlive = lastT;
                p.LastLine = lastLine;
                int idxStart = -1;
                int idxClean = -1;
                for (int i = 0; i < all.Count; i++)
                {
                    if (all[i].Contains(" N START v")) idxStart = i;
                    if (all[i].Contains(" N CLEAN-STOP")) idxClean = i;
                }
                // clean = the newest CLEAN-STOP line is newer than the newest START line (samples may follow it)
                p.Kind = (idxClean > idxStart) ? "clean" : "unclean";
                DateTime windowStart = lastT.AddMinutes(-40);
                foreach (string l in all)
                {
                    DateTime t2;
                    if (Util.TryStamp(l, out t2) && t2 >= windowStart) p.Window.Add(l);
                }
            }
            catch (Exception)
            {
            }
            return p;
        }

        private void SampleLoop()
        {
            sampler = sampler ?? new Sampler();
            Stopwatch sw = Stopwatch.StartNew();
            long n = 0;
            while (true)
            {
                try
                {
                    n++;
                    store.Add(sampler.Build(n, store, net, up));
                }
                catch (Exception ex)
                {
                    store.Add(Util.Stamp(DateTime.Now) + " N SAMPLE-ERROR " + Util.Clean(ex.GetType().Name + " " + ex.Message, 160));
                }
                long interval = (long)cfg.IntervalSeconds * 1000L;
                long wait = n * interval - sw.ElapsedMilliseconds;
                if (wait < -interval)
                {
                    sw.Reset();
                    sw.Start();
                    n = 0;
                    wait = interval;
                }
                if (wait < 50) wait = 50;
                if (stop.WaitOne((int)wait)) return;
            }
        }

        private static string Prop(ManagementBaseObject o, string name)
        {
            try
            {
                object v = o[name];
                if (v == null) return "na";
                return Util.Clean(Convert.ToString(v, CultureInfo.InvariantCulture), 40).Replace(' ', '_');
            }
            catch (Exception)
            {
                return "na";
            }
        }

        private void DoHealth()
        {
            try
            {
                ManagementScope scope = new ManagementScope(@"\\.\root\Microsoft\Windows\Storage");
                scope.Connect();
                using (ManagementObjectSearcher s = new ManagementObjectSearcher(scope, new ObjectQuery("SELECT * FROM MSFT_StorageReliabilityCounter")))
                {
                    s.Options.Timeout = TimeSpan.FromSeconds(30);
                    foreach (ManagementBaseObject o in s.Get())
                    {
                        store.Add(Util.Stamp(DateTime.Now) + " N HEALTH disk=" + Prop(o, "DeviceId") + " temp=" + Prop(o, "Temperature") + " tempmax=" + Prop(o, "TemperatureMax")
                            + " wear=" + Prop(o, "Wear") + " hours=" + Prop(o, "PowerOnHours") + " rderr_unc=" + Prop(o, "ReadErrorsUncorrected") + " wrerr_unc=" + Prop(o, "WriteErrorsUncorrected")
                            + " lat_rd_max_ms=" + Prop(o, "ReadLatencyMax") + " lat_wr_max_ms=" + Prop(o, "WriteLatencyMax") + " lat_fl_max_ms=" + Prop(o, "FlushLatencyMax"));
                    }
                }
                using (ManagementObjectSearcher s2 = new ManagementObjectSearcher(scope, new ObjectQuery("SELECT * FROM MSFT_PhysicalDisk")))
                {
                    s2.Options.Timeout = TimeSpan.FromSeconds(30);
                    foreach (ManagementBaseObject o2 in s2.Get())
                    {
                        store.Add(Util.Stamp(DateTime.Now) + " N HEALTH disk=" + Prop(o2, "DeviceId") + " model=" + Prop(o2, "FriendlyName") + " firmware=" + Prop(o2, "FirmwareVersion") + " healthstatus=" + Prop(o2, "HealthStatus") + " opstatus=" + Prop(o2, "OperationalStatus"));
                    }
                }
            }
            catch (Exception ex)
            {
                store.Add(Util.Stamp(DateTime.Now) + " N HEALTH-FAIL " + Util.Clean(ex.GetType().Name + " " + ex.Message, 160));
            }
        }

        private void HealthLoop()
        {
            if (stop.WaitOne(60000)) return;
            while (true)
            {
                DoHealth();
                if (stop.WaitOne(cfg.HealthMinutes * 60000)) return;
            }
        }

        private void PostBootLoop()
        {
            if (stop.WaitOne(180000)) return;
            try
            {
                PostBootCheck(1);
            }
            catch (Exception ex)
            {
                Note("POSTBOOT-FAIL " + ex.Message);
            }
            if (stop.WaitOne(420000)) return;
            try
            {
                PostBootCheck(2);
            }
            catch (Exception ex)
            {
                Note("POSTBOOT-FAIL " + ex.Message);
            }
        }

        private void PostBootCheck(int pass)
        {
            DateTime since = prev.LastAlive.AddMinutes(-2);
            List<string> evidence = new List<string>();
            bool confirmed = false;
            try
            {
                string xp = "*[System[(EventID=41 or EventID=1001 or EventID=161 or EventID=6008) and TimeCreated[@SystemTime>='" + since.ToUniversalTime().ToString("o", CultureInfo.InvariantCulture) + "']]]";
                EventLogQuery q = new EventLogQuery("System", PathType.LogName, xp);
                using (EventLogReader rd = new EventLogReader(q))
                {
                    EventRecord r;
                    while ((r = rd.ReadEvent()) != null)
                    {
                        using (r)
                        {
                            string prov = r.ProviderName ?? "";
                            if ((prov == "Microsoft-Windows-Kernel-Power" && r.Id == 41) || (prov == "EventLog" && r.Id == 6008)) confirmed = true;
                            string desc = "";
                            if (r.Id == 1001 || r.Id == 161)
                            {
                                try
                                {
                                    desc = r.FormatDescription();
                                }
                                catch (Exception)
                                {
                                }
                            }
                            DateTime t = r.TimeCreated.HasValue ? r.TimeCreated.Value : DateTime.Now;
                            evidence.Add(Util.Stamp(t) + " " + prov + " " + r.Id + " " + Util.Clean(desc, 220));
                        }
                    }
                }
            }
            catch (Exception ex)
            {
                evidence.Add("evidence query failed: " + Util.Clean(ex.GetType().Name + " " + ex.Message, 160));
            }

            List<string> dumps = new List<string>();
            List<string> toSend = new List<string>();
            try
            {
                List<string> cand = new List<string>();
                string mini = @"C:\Windows\Minidump";
                if (Directory.Exists(mini)) cand.AddRange(Directory.GetFiles(mini, "*.dmp"));
                if (File.Exists(@"C:\Windows\MEMORY.DMP")) cand.Add(@"C:\Windows\MEMORY.DMP");
                foreach (string f in cand)
                {
                    FileInfo fi = new FileInfo(f);
                    if (fi.LastWriteTime < since) continue;
                    double mb = fi.Length / 1048576.0;
                    dumps.Add(fi.FullName + " " + Util.Stamp(fi.LastWriteTime) + " " + Util.Fmt(mb, 1) + " MB");
                    if (cfg.UploadEnabled && cfg.UploadDumps && mb <= cfg.MaxDumpUploadMB && !sentDumps.Contains(fi.FullName + "|" + fi.LastWriteTimeUtc.Ticks.ToString(CultureInfo.InvariantCulture)))
                    {
                        sentDumps.Add(fi.FullName + "|" + fi.LastWriteTimeUtc.Ticks.ToString(CultureInfo.InvariantCulture));
                        toSend.Add(fi.FullName);
                    }
                }
            }
            catch (Exception ex)
            {
                dumps.Add("dump search failed: " + Util.Clean(ex.GetType().Name + " " + ex.Message, 160));
            }

            string verdict = confirmed ? "CONFIRMED by Windows (Kernel-Power 41 or EventLog 6008 was logged)" : "NOT CONFIRMED (no Event 41 or 6008 after the last heartbeat; the PC was probably powered off or the service was killed without a clean stop)";
            Note("POSTBOOT pass=" + pass + " unclean restart " + verdict + "; windows events=" + evidence.Count + "; dump files=" + dumps.Count);
            foreach (string e in evidence) store.Add(Util.Stamp(DateTime.Now) + " N BOOT-EVIDENCE " + Util.Clean(e, 300));
            foreach (string d in dumps) store.Add(Util.Stamp(DateTime.Now) + " N DUMP-FILE " + Util.Clean(d, 300));

            if (up != null && pass == 1)
            {
                StringBuilder sb = new StringBuilder();
                sb.Append("BLACKBOX-INCIDENT v").Append(Ver.Text).Append(" computer=").Append(Util.Pc).Append("\r\n");
                sb.Append("last_heartbeat=").Append(Util.Stamp(prev.LastAlive)).Append("  service_started=").Append(Util.Stamp(startedAt)).Append("\r\n");
                sb.Append("verdict=").Append(verdict).Append("\r\n");
                sb.Append("--- Windows events since the last heartbeat ---\r\n");
                foreach (string e in evidence) sb.Append(Util.Clean(e, 300)).Append("\r\n");
                sb.Append("--- dump files ---\r\n");
                foreach (string d in dumps) sb.Append(Util.Clean(d, 300)).Append("\r\n");
                sb.Append("--- the 40 minutes of log before the last heartbeat (from the local log) ---\r\n");
                foreach (string l in prev.Window) sb.Append(l).Append("\r\n");
                up.QueueText(cfg.UploadPrefix + Util.Pc + "_incident_" + prev.LastAlive.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture) + ".txt", sb.ToString());
            }
            if (up != null)
            {
                foreach (string f in toSend) up.QueueFile(cfg.UploadPrefix + Util.Pc + "_" + Path.GetFileName(f), f);
            }
        }
    }

    internal sealed class BlackBoxService : ServiceBase
    {
        private Recorder rec;

        public BlackBoxService()
        {
            ServiceName = "BlackBox";
            CanStop = true;
            CanShutdown = true;
            CanHandleSessionChangeEvent = true;
            CanHandlePowerEvent = true;
            AutoLog = false;
        }

        protected override void OnStart(string[] args)
        {
            rec = new Recorder();
            rec.Start();
        }

        protected override void OnStop()
        {
            if (rec != null) rec.Stop(true, "service-stop");
        }

        protected override void OnShutdown()
        {
            if (rec != null) rec.Stop(true, "shutdown");
        }

        protected override void OnSessionChange(SessionChangeDescription d)
        {
            if (rec != null) rec.Note("SESSION " + d.Reason + " id=" + d.SessionId.ToString(CultureInfo.InvariantCulture));
        }

        protected override bool OnPowerEvent(PowerBroadcastStatus powerStatus)
        {
            if (rec != null) rec.Note("POWER " + powerStatus);
            return true;
        }
    }

    internal static class Program
    {
        private const string ServiceName = "BlackBox";
        private const string Sc = @"C:\Windows\System32\sc.exe";

        private static int Main(string[] args)
        {
            AppDomain.CurrentDomain.UnhandledException += delegate(object s, UnhandledExceptionEventArgs e)
            {
                try
                {
                    Directory.CreateDirectory(Paths.Data);
                    File.AppendAllText(Path.Combine(Paths.Data, "crash.txt"), Util.Stamp(DateTime.Now) + " unhandled exception: " + Convert.ToString(e.ExceptionObject) + "\r\n");
                }
                catch (Exception)
                {
                }
            };
            string mode = (args.Length > 0) ? args[0].ToLowerInvariant().TrimStart('/', '-') : "help";
            switch (mode)
            {
                case "service":
                    ServiceBase.Run(new BlackBoxService());
                    return 0;
                case "console":
                    return RunConsole();
                case "install":
                    return Install();
                case "uninstall":
                    return Uninstall();
                case "selftest":
                    return SelfTest();
                case "status":
                    return Status();
                case "version":
                    Console.WriteLine("BlackBox v" + Ver.Text);
                    return 0;
                default:
                    Help();
                    return 0;
            }
        }

        private static void Help()
        {
            Console.WriteLine("BlackBox v" + Ver.Text + " - flight recorder for Windows PCs (Guam SDA Clinic)");
            Console.WriteLine();
            Console.WriteLine("  BlackBox.exe /install     copy to C:\\Program Files\\BlackBox, create the service, start it (run as administrator)");
            Console.WriteLine("  BlackBox.exe /uninstall   stop and delete the service (logs are kept)");
            Console.WriteLine("  BlackBox.exe /status      show the service state and the newest log lines");
            Console.WriteLine("  BlackBox.exe /selftest    test the upload share with the account running this command");
            Console.WriteLine("  BlackBox.exe /console     run in the foreground (testing; Enter or Ctrl+C stops it)");
            Console.WriteLine("  BlackBox.exe /version");
        }

        private static int Run(string exe, string args, out string output)
        {
            ProcessStartInfo psi = new ProcessStartInfo(exe, args);
            psi.UseShellExecute = false;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = true;
            psi.CreateNoWindow = true;
            using (Process p = Process.Start(psi))
            {
                string o = p.StandardOutput.ReadToEnd();
                string e = p.StandardError.ReadToEnd();
                p.WaitForExit();
                output = (o + e).Trim();
                return p.ExitCode;
            }
        }

        private static bool ServiceExists()
        {
            try
            {
                foreach (ServiceController sc in ServiceController.GetServices())
                {
                    string n = sc.ServiceName;
                    sc.Dispose();
                    if (string.Equals(n, ServiceName, StringComparison.OrdinalIgnoreCase)) return true;
                }
            }
            catch (Exception)
            {
            }
            return false;
        }

        private static string ServiceState()
        {
            try
            {
                using (ServiceController c = new ServiceController(ServiceName))
                {
                    return c.Status.ToString();
                }
            }
            catch (Exception)
            {
                return "not installed";
            }
        }

        private static void StopService()
        {
            string o;
            Run(Sc, "stop " + ServiceName, out o);
            for (int i = 0; i < 30; i++)
            {
                if (ServiceState() == "Stopped" || ServiceState() == "not installed") return;
                Thread.Sleep(1000);
            }
        }

        private static int Install()
        {
            if (!Util.IsAdmin())
            {
                Console.WriteLine("Run this as administrator.");
                return 5;
            }
            try
            {
                string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "BlackBox");
                string target = Path.Combine(dir, "BlackBox.exe");
                Directory.CreateDirectory(dir);
                bool exists = ServiceExists();
                if (exists) StopService();
                if (!string.Equals(Path.GetFullPath(Paths.Exe), Path.GetFullPath(target), StringComparison.OrdinalIgnoreCase)) File.Copy(Paths.Exe, target, true);
                string ini = Path.Combine(dir, "BlackBox.ini");
                if (!File.Exists(ini)) Config.WriteDefault(ini);
                string o;
                string bin = "\\\"" + target + "\\\" /service";
                int rc;
                if (!exists) rc = Run(Sc, "create " + ServiceName + " binPath= \"" + bin + "\" start= auto DisplayName= \"BlackBox flight recorder\"", out o);
                else rc = Run(Sc, "config " + ServiceName + " binPath= \"" + bin + "\" start= auto", out o);
                Console.WriteLine("sc " + (exists ? "config" : "create") + ": " + o);
                if (rc != 0) return rc;
                Run(Sc, "description " + ServiceName + " \"Records what this PC was doing just before an unexpected restart (Guam SDA Clinic IT).\"", out o);
                Run(Sc, "failure " + ServiceName + " reset= 86400 actions= restart/60000/restart/60000/restart/60000", out o);
                rc = Run(Sc, "start " + ServiceName, out o);
                Console.WriteLine("sc start: " + o);
                Thread.Sleep(3000);
                Console.WriteLine("BlackBox v" + Ver.Text + " installed. Service state: " + ServiceState());
                return rc == 0 ? 0 : rc;
            }
            catch (Exception ex)
            {
                Console.WriteLine("Install failed: " + ex.Message);
                return 1;
            }
        }

        private static int Uninstall()
        {
            if (!Util.IsAdmin())
            {
                Console.WriteLine("Run this as administrator.");
                return 5;
            }
            try
            {
                if (ServiceExists())
                {
                    StopService();
                    string o;
                    int rc = Run(Sc, "delete " + ServiceName, out o);
                    Console.WriteLine("sc delete: " + o);
                    return rc;
                }
                Console.WriteLine("The BlackBox service is not installed.");
                return 0;
            }
            catch (Exception ex)
            {
                Console.WriteLine("Uninstall failed: " + ex.Message);
                return 1;
            }
        }

        private static int RunConsole()
        {
            if (ServiceState() == "Running") Console.WriteLine("WARNING: the BlackBox service is running too; both will write to the same log.");
            Recorder r = new Recorder();
            r.Start();
            Console.WriteLine("BlackBox v" + Ver.Text + " is recording in the foreground. Press Enter or Ctrl+C to stop.");
            ManualResetEvent done = new ManualResetEvent(false);
            Console.CancelKeyPress += delegate(object s, ConsoleCancelEventArgs e)
            {
                e.Cancel = true;
                done.Set();
            };
            Thread t = new Thread(delegate()
            {
                try
                {
                    Console.ReadLine();
                }
                catch (Exception)
                {
                }
                done.Set();
            });
            t.IsBackground = true;
            t.Start();
            done.WaitOne();
            r.Stop(true, "console");
            return 0;
        }

        private static int Status()
        {
            Config cfg = Config.Load(Paths.Ini);
            Console.WriteLine("BlackBox v" + Ver.Text + " on " + Util.Pc);
            Console.WriteLine("Service: " + ServiceState());
            Console.WriteLine("Settings file: " + Paths.Ini + (File.Exists(Paths.Ini) ? "" : "  (not found; defaults in use)"));
            Console.WriteLine("Upload path: " + (cfg.UploadEnabled ? cfg.UploadPath : "off"));
            Console.WriteLine("Smart App Control (0 off, 1 or 2 on/evaluation): " + Util.RegText(@"HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\CI\Policy", "VerifiedAndReputablePolicyState"));
            try
            {
                if (Directory.Exists(Paths.Logs))
                {
                    string[] files = Directory.GetFiles(Paths.Logs, "BlackBox_*.log");
                    Array.Sort(files, StringComparer.OrdinalIgnoreCase);
                    long total = 0;
                    foreach (string f in files) total += new FileInfo(f).Length;
                    Console.WriteLine("Log files: " + files.Length + ", " + Util.Fmt(total / 1048576.0, 1) + " MB in " + Paths.Logs);
                    int unclean = 0;
                    List<string> uploads = new List<string>();
                    string newestLine = "";
                    for (int i = Math.Max(0, files.Length - 7); i < files.Length; i++)
                    {
                        foreach (string l in Util.ReadTail(files[i], 2 * 1024 * 1024))
                        {
                            if (l.Contains(" N UNCLEAN-RESTART")) unclean++;
                            if (l.Contains(" N UPLOAD")) uploads.Add(l);
                            newestLine = l;
                        }
                    }
                    Console.WriteLine("Unclean restarts recorded in the last 7 log files: " + unclean);
                    Console.WriteLine("Newest log line: " + newestLine);
                    int firstShown = Math.Max(0, uploads.Count - 4);
                    for (int i = firstShown; i < uploads.Count; i++) Console.WriteLine("Upload note: " + uploads[i]);
                    if (uploads.Count == 0) Console.WriteLine("Upload note: none recorded yet");
                }
                else
                {
                    Console.WriteLine("No log folder yet.");
                }
            }
            catch (Exception ex)
            {
                Console.WriteLine("Could not read the logs: " + ex.Message);
            }
            return 0;
        }

        private static bool Step(List<string> o, string name, bool required, Func<string> action, ref int fails)
        {
            string line;
            bool ok;
            try
            {
                string r = action();
                line = (required ? "[ OK ] " : "[info] ") + name + ": " + r;
                ok = true;
            }
            catch (Exception ex)
            {
                line = (required ? "[FAIL] " : "[info] ") + name + ": " + ex.GetType().Name + ": " + Util.Clean(ex.Message, 200);
                ok = false;
                if (required) fails++;
            }
            Console.WriteLine(line);
            o.Add(line);
            return ok;
        }

        private static int SelfTest()
        {
            Config cfg = Config.Load(Paths.Ini);
            List<string> o = new List<string>();
            WindowsIdentity me = WindowsIdentity.GetCurrent();
            o.Add("BlackBox self-test v" + Ver.Text + "  " + Util.Stamp(DateTime.Now));
            o.Add("Computer: " + Util.Pc);
            o.Add("Running as: " + me.Name + (me.IsSystem ? "  (SYSTEM: this is the account the service uses; it reaches the share as the computer account)" : "  (NOT SYSTEM: the service will reach the share as the computer account, so run this under SYSTEM for the real test)"));
            o.Add("Upload path: " + cfg.UploadPath);
            foreach (string l in o) Console.WriteLine(l);
            int fails = 0;
            string baseName = cfg.UploadPrefix + Util.Pc + "_selftest";
            string p1 = Path.Combine(cfg.UploadPath, baseName + ".txt");
            string how = "";

            Step(o, "create or open the self-test file", true, delegate()
            {
                using (FileStream f = Util.OpenForWrite(p1, FileMode.OpenOrCreate, FileShare.Read, FileOptions.WriteThrough, out how))
                {
                    byte[] b = Encoding.ASCII.GetBytes("self-test 1 written " + Util.Stamp(DateTime.Now) + " as " + me.Name + " ................................\r\n");
                    f.Write(b, 0, b.Length);
                    f.SetLength(b.Length);
                    Util.SafeFlush(f);
                }
                return "written (access requested: " + how + ")";
            }, ref fails);

            Step(o, "overwrite it with a SHORTER text (truncate)", true, delegate()
            {
                using (FileStream f = Util.OpenForWrite(p1, FileMode.OpenOrCreate, FileShare.Read, FileOptions.WriteThrough, out how))
                {
                    byte[] b = Encoding.ASCII.GetBytes("short\r\n");
                    f.Write(b, 0, b.Length);
                    f.SetLength(b.Length);
                    Util.SafeFlush(f);
                }
                return "overwritten";
            }, ref fails);

            Step(o, "overwrite it with a LONGER text", true, delegate()
            {
                using (FileStream f = Util.OpenForWrite(p1, FileMode.OpenOrCreate, FileShare.Read, FileOptions.WriteThrough, out how))
                {
                    byte[] b = Encoding.ASCII.GetBytes(new string('x', 4000) + "\r\n");
                    f.Write(b, 0, b.Length);
                    f.SetLength(b.Length);
                    Util.SafeFlush(f);
                }
                return "overwritten";
            }, ref fails);

            Step(o, "keep one handle open and write 3 times (the 'last words' method)", true, delegate()
            {
                string p2 = Path.Combine(cfg.UploadPath, baseName + "_last.txt");
                Stopwatch sw = Stopwatch.StartNew();
                using (FileStream f = Util.OpenForWrite(p2, FileMode.OpenOrCreate, FileShare.ReadWrite, FileOptions.WriteThrough, out how))
                {
                    for (int i = 1; i <= 3; i++)
                    {
                        f.Position = 0;
                        byte[] b = Encoding.ASCII.GetBytes("last-words test write " + i + " at " + Util.Stamp(DateTime.Now) + "\r\n");
                        f.Write(b, 0, b.Length);
                        Util.SafeFlush(f);
                        if (i < 3) Thread.Sleep(1000);
                    }
                }
                sw.Stop();
                return "3 writes in " + sw.ElapsedMilliseconds + " ms (access requested: " + how + ")";
            }, ref fails);

            string uniq = Path.Combine(cfg.UploadPath, baseName + "_" + DateTime.Now.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture) + ".txt");
            Step(o, "create a brand-new uniquely named file (the incident-file method)", true, delegate()
            {
                using (FileStream f = Util.OpenForWrite(uniq, FileMode.CreateNew, FileShare.None, FileOptions.WriteThrough, out how))
                {
                    byte[] b = Encoding.ASCII.GetBytes("incident-style test file\r\n");
                    f.Write(b, 0, b.Length);
                    Util.SafeFlush(f);
                }
                return "created";
            }, ref fails);

            Step(o, "read the file back (a blind share should DENY this)", false, delegate()
            {
                string t = File.ReadAllText(p1);
                return "reading is ALLOWED for this account (" + t.Length + " characters): the share is not blind for it";
            }, ref fails);

            Step(o, "list the share folder (a blind share should DENY this)", false, delegate()
            {
                string[] names = Directory.GetFiles(cfg.UploadPath);
                return "listing is ALLOWED for this account (" + names.Length + " files)";
            }, ref fails);

            Step(o, "delete the unique file (either answer is fine)", false, delegate()
            {
                File.Delete(uniq);
                return "delete worked";
            }, ref fails);

            o.Add("");
            o.Add(fails == 0 ? "RESULT: PASS - the recorder can upload to this share with this account." : "RESULT: FAIL - " + fails + " required step(s) failed. Fix the share permissions (computer accounts need create + write on the folder), then run this again.");
            Console.WriteLine(o[o.Count - 1]);
            try
            {
                Directory.CreateDirectory(Paths.Data);
                File.WriteAllLines(Path.Combine(Paths.Data, "selftest.txt"), o.ToArray(), Encoding.ASCII);
            }
            catch (Exception)
            {
            }
            return fails == 0 ? 0 : 1;
        }
    }
}
