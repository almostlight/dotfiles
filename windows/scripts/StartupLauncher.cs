// windows-startup-launcher - the first stage of the logon startup.
//
// Compiled by windows\setup.ps1 into %USERPROFILE%\scripts\windows-startup-launcher.exe
// and executed by the "Graphical Environment Startup" scheduled task.
//
// It exists because powershell.exe is the slowest possible first stage at
// logon: it costs seconds while the disk is busy, and Start-Process cannot set
// a priority class at creation, so the process runs at normal priority until a
// later cmdlet raises it. This launcher links against nothing, resolves its
// paths from the same locations windows-startup.ps1 uses, and creates every
// process with HIGH_PRIORITY_CLASS, so each target is already high priority
// before it executes its first instruction.
//
// Usage: windows-startup-launcher.exe [target ...]
//        targets: komorebi whkd powertoys bar autohotkey remainder
//        (no arguments runs all of them)
//
// See README.md, "### Desktop sessions".

using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

internal static class StartupLauncher
{
    private const string LogFileName = "windows-startup-launcher.log";

    private const int SwHide = 0;
    private const uint CreateNoWindow = 0x08000000;
    private const uint StartfUseShowWindow = 0x00000001;
    private const uint HighPriorityClass = 0x00000080;
    private const uint NormalPriorityClass = 0x00000020;
    private const uint Th32CsSnapProcess = 0x00000002;
    private const uint ProcessSetInformation = 0x0200;
    private const int ProcessPowerThrottling = 4;
    private const uint PowerThrottlingVersion = 1;
    private const uint PowerThrottlingExecutionSpeed = 1;

    private static readonly IntPtr InvalidHandleValue = new IntPtr(-1);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct StartupInfo
    {
        public int cb;
        [MarshalAs(UnmanagedType.LPWStr)] public string lpReserved;
        [MarshalAs(UnmanagedType.LPWStr)] public string lpDesktop;
        [MarshalAs(UnmanagedType.LPWStr)] public string lpTitle;
        public int dwX;
        public int dwY;
        public int dwXSize;
        public int dwYSize;
        public int dwXCountChars;
        public int dwYCountChars;
        public int dwFillAttribute;
        public int dwFlags;
        public short wShowWindow;
        public short cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput;
        public IntPtr hStdOutput;
        public IntPtr hStdError;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct ProcessEntry
    {
        public int dwSize;
        public int cntUsage;
        public int th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public int th32ModuleID;
        public int cntThreads;
        public int th32ParentProcessID;
        public int pcPriClassBase;
        public int dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExeFile;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInformation
    {
        public IntPtr hProcess;
        public IntPtr hThread;
        public int dwProcessId;
        public int dwThreadId;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PowerThrottlingState
    {
        public uint Version;
        public uint ControlMask;
        public uint StateMask;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcess(
        string lpApplicationName,
        StringBuilder lpCommandLine,
        IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes,
        bool bInheritHandles,
        uint dwCreationFlags,
        IntPtr lpEnvironment,
        string lpCurrentDirectory,
        ref StartupInfo lpStartupInfo,
        out ProcessInformation lpProcessInformation);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetPriorityClass(IntPtr hProcess, uint dwPriorityClass);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetProcessInformation(IntPtr hProcess, int processInformationClass, ref PowerThrottlingState processInformation, int processInformationLength);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool Process32First(IntPtr hSnapshot, ref ProcessEntry lppe);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool Process32Next(IntPtr hSnapshot, ref ProcessEntry lppe);

    private static int Main(string[] args)
    {
        List<string> targets = new List<string>();
        if (args.Length == 0)
        {
            targets.AddRange(new string[] { "komorebi", "whkd", "powertoys", "bar", "autohotkey", "remainder" });
        }
        else
        {
            foreach (string argument in args)
            {
                string target = argument.Trim().ToLowerInvariant();
                if (target.Length > 0)
                {
                    targets.Add(target);
                }
            }
        }

        StringBuilder log = new StringBuilder();
        log.AppendLine("--- targets: " + string.Join(",", targets.ToArray()));
        bool succeeded = true;
        foreach (string target in targets)
        {
            try
            {
                if (!RunTarget(target, log))
                {
                    succeeded = false;
                }
            }
            catch (Exception exception)
            {
                Log(log, "! " + target + " threw " + exception.GetType().Name + ": " + exception.Message);
                succeeded = false;
            }
        }

        WriteLog(log);
        return succeeded ? 0 : 1;
    }

    private static bool RunTarget(string target, StringBuilder log)
    {
        string basePath = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);

        if (target == "komorebi")
        {
            return StartIfAbsent(
                log,
                "komorebi",
                new string[] { "komorebi.exe" },
                FirstExisting(Path.Combine(KomorebiBin(), "komorebi.exe")),
                string.Empty,
                basePath,
                true);
        }

        if (target == "whkd")
        {
            // komorebi starts whkd itself when told to with --whkd; the launcher
            // owns it instead so it can be created at high priority and in
            // parallel with komorebi rather than seconds behind it.
            return StartIfAbsent(
                log,
                "whkd",
                new string[] { "whkd.exe" },
                FirstExisting(
                    Path.Combine(ProgramFiles(), "whkd", "bin", "whkd.exe"),
                    Path.Combine(KomorebiBin(), "whkd.exe"),
                    FindOnPath("whkd.exe")),
                string.Empty,
                basePath,
                true);
        }

        if (target == "powertoys")
        {
            string powerToys = Path.Combine(LocalAppData(), "PowerToys", "PowerToys.exe");
            return StartIfAbsent(
                log,
                "powertoys",
                new string[] { "PowerToys.exe" },
                FirstExisting(powerToys),
                string.Empty,
                Path.GetDirectoryName(powerToys),
                true);
        }

        if (target == "bar")
        {
            // The watchdog still owns the bar count and the duplicated-display
            // case; the launcher only gets the first bar up early.
            string barConfig = Path.Combine(basePath, "komorebi.bar.json");
            if (!File.Exists(barConfig))
            {
                Log(log, "! bar: configuration not found at " + barConfig);
                return false;
            }

            return StartIfAbsent(
                log,
                "bar",
                new string[] { "komorebi-bar.exe" },
                FirstExisting(Path.Combine(KomorebiBin(), "komorebi-bar.exe")),
                Quote(barConfig),
                basePath,
                true);
        }

        if (target == "autohotkey")
        {
            string masterScript = Path.Combine(basePath, "scripts", "autohotkey", "master.ahk");
            if (!File.Exists(masterScript))
            {
                Log(log, "! autohotkey: script not found at " + masterScript);
                return false;
            }

            return StartIfAbsent(
                log,
                "autohotkey",
                new string[] { "AutoHotkey.exe", "AutoHotkey64.exe", "AutoHotkey32.exe", "AutoHotkeyU64.exe" },
                FirstExisting(
                    Path.Combine(ProgramFiles(), "AutoHotkey", "v2", "AutoHotkey.exe"),
                    Path.Combine(ProgramFiles(), "AutoHotkey", "AutoHotkey.exe")),
                Quote(masterScript),
                Path.GetDirectoryName(masterScript),
                true);
        }

        if (target == "remainder")
        {
            // Everything the hot path does not need: the idempotent re-checks in
            // windows-startup.ps1 and the workspace applications it spawns.
            string startupScript = Path.Combine(basePath, "scripts", "windows-startup.ps1");
            if (!File.Exists(startupScript))
            {
                Log(log, "! remainder: script not found at " + startupScript);
                return false;
            }

            return StartProcess(
                log,
                "remainder",
                FirstExisting(Path.Combine(WindowsFolder(), "System32", "WindowsPowerShell", "v1.0", "powershell.exe")),
                "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " + Quote(startupScript),
                basePath,
                false) != 0;
        }

        Log(log, "! unknown target: " + target);
        return false;
    }

    private static bool StartIfAbsent(StringBuilder log, string label, string[] imageNames, string executable, string arguments, string workingDirectory, bool highPriority)
    {
        List<int> running = FindProcesses(imageNames);
        if (running.Count > 0)
        {
            Log(log, label + ": already running (pid " + string.Join(", ", running.ConvertAll(pid => pid.ToString()).ToArray()) + "), skipped");
            return true;
        }

        return StartProcess(log, label, executable, arguments, workingDirectory, highPriority) != 0;
    }

    private static int StartProcess(StringBuilder log, string label, string executable, string arguments, string workingDirectory, bool highPriority)
    {
        if (string.IsNullOrEmpty(executable) || !File.Exists(executable))
        {
            Log(log, "! " + label + ": executable not found (" + (string.IsNullOrEmpty(executable) ? "unresolved" : executable) + ")");
            return 0;
        }

        // A logon-time process cannot depend on the current directory or the
        // console it would otherwise inherit.
        if (!string.IsNullOrEmpty(workingDirectory) && !Directory.Exists(workingDirectory))
        {
            workingDirectory = null;
        }

        StartupInfo startupInfo = new StartupInfo();
        startupInfo.cb = Marshal.SizeOf(typeof(StartupInfo));
        startupInfo.dwFlags = (int)StartfUseShowWindow;
        startupInfo.wShowWindow = SwHide;

        StringBuilder commandLine = new StringBuilder(Quote(executable) + (string.IsNullOrEmpty(arguments) ? string.Empty : " " + arguments));
        uint creationFlags = CreateNoWindow | (highPriority ? HighPriorityClass : NormalPriorityClass);
        ProcessInformation processInformation;
        long started = Environment.TickCount;

        bool created = CreateProcess(
            null,
            commandLine,
            IntPtr.Zero,
            IntPtr.Zero,
            false,
            creationFlags,
            IntPtr.Zero,
            workingDirectory,
            ref startupInfo,
            out processInformation);

        if (!created)
        {
            int error = Marshal.GetLastWin32Error();
            Log(log, "! " + label + ": CreateProcess failed (" + error + ": " + new System.ComponentModel.Win32Exception(error).Message + ")");
            return 0;
        }

        try
        {
            string applied = highPriority ? Boost(processInformation.hProcess) : "normal";
            Log(log, label + ": started pid " + processInformation.dwProcessId + " in " + (Environment.TickCount - started) + " ms (" + applied + ")");
        }
        finally
        {
            CloseHandle(processInformation.hThread);
            CloseHandle(processInformation.hProcess);
        }

        return processInformation.dwProcessId;
    }

    private static string Boost(IntPtr processHandle)
    {
        // The priority class is already HIGH from CreateProcess; this only keeps
        // the startup burst from being parked on the efficiency cores while the
        // rest of the logon is busy.
        List<string> applied = new List<string>();

        if (SetPriorityClass(processHandle, HighPriorityClass))
        {
            applied.Add("high priority");
        }

        PowerThrottlingState throttling = new PowerThrottlingState();
        throttling.Version = PowerThrottlingVersion;
        throttling.ControlMask = PowerThrottlingExecutionSpeed;
        throttling.StateMask = 0;
        if (SetProcessInformation(processHandle, ProcessPowerThrottling, ref throttling, Marshal.SizeOf(typeof(PowerThrottlingState))))
        {
            applied.Add("no ecoqos");
        }

        return applied.Count == 0 ? "priority unchanged" : string.Join(", ", applied.ToArray());
    }

    private static List<int> FindProcesses(string[] imageNames)
    {
        List<int> pids = new List<int>();
        IntPtr snapshot = CreateToolhelp32Snapshot(Th32CsSnapProcess, 0);
        if (snapshot == InvalidHandleValue)
        {
            return pids;
        }

        try
        {
            ProcessEntry entry = new ProcessEntry();
            entry.dwSize = Marshal.SizeOf(typeof(ProcessEntry));
            if (!Process32First(snapshot, ref entry))
            {
                return pids;
            }

            do
            {
                if (string.IsNullOrEmpty(entry.szExeFile))
                {
                    continue;
                }

                foreach (string imageName in imageNames)
                {
                    if (string.Equals(entry.szExeFile, imageName, StringComparison.OrdinalIgnoreCase))
                    {
                        pids.Add(entry.th32ProcessID);
                        break;
                    }
                }
            }
            while (Process32Next(snapshot, ref entry));
        }
        finally
        {
            CloseHandle(snapshot);
        }

        return pids;
    }

    private static string FirstExisting(params string[] candidates)
    {
        foreach (string candidate in candidates)
        {
            if (!string.IsNullOrEmpty(candidate) && File.Exists(candidate))
            {
                return candidate;
            }
        }

        return candidates.Length == 0 ? null : candidates[0];
    }

    private static string FindOnPath(string fileName)
    {
        string path = Environment.GetEnvironmentVariable("PATH");
        if (string.IsNullOrEmpty(path))
        {
            return null;
        }

        foreach (string directory in path.Split(Path.PathSeparator))
        {
            if (directory.Trim().Length == 0)
            {
                continue;
            }

            try
            {
                string candidate = Path.Combine(directory.Trim(), fileName);
                if (File.Exists(candidate))
                {
                    return candidate;
                }
            }
            catch (ArgumentException)
            {
                // A malformed PATH entry is not worth failing the logon over.
            }
        }

        return null;
    }

    private static string ProgramFiles()
    {
        // ProgramW6432 is C:\Program Files even when this launcher ends up
        // running as a 32-bit process.
        string programFiles = Environment.GetEnvironmentVariable("ProgramW6432");
        return string.IsNullOrEmpty(programFiles)
            ? Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles)
            : programFiles;
    }

    private static string KomorebiBin()
    {
        return Path.Combine(ProgramFiles(), "komorebi", "bin");
    }

    private static string LocalAppData()
    {
        return Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
    }

    private static string WindowsFolder()
    {
        return Environment.GetFolderPath(Environment.SpecialFolder.Windows);
    }

    private static string Quote(string value)
    {
        return "\"" + value + "\"";
    }

    private static void Log(StringBuilder log, string message)
    {
        log.AppendLine(DateTime.Now.ToString("HH:mm:ss.fff") + "  " + message);
    }

    private static void WriteLog(StringBuilder log)
    {
        try
        {
            string path = Path.Combine(Path.GetTempPath(), LogFileName);
            FileInfo existing = new FileInfo(path);
            if (existing.Exists && existing.Length > 128 * 1024)
            {
                existing.Delete();
            }

            File.AppendAllText(path, log.ToString(), new UTF8Encoding(false));
        }
        catch (IOException)
        {
            // Losing the log must never fail the startup.
        }
        catch (UnauthorizedAccessException)
        {
        }
    }
}
