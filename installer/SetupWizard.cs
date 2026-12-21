using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Net.Sockets;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("WacOS-WSM Bridge Setup")]
[assembly: AssemblyDescription("Setup Wizard for the WacOS <-> WSM Compatibility Layer")]
[assembly: AssemblyProduct("WacOS <-> WSM Compatibility Layer")]
[assembly: AssemblyVersion("3.0.0.0")]
[assembly: AssemblyFileVersion("3.0.0.0")]

namespace WacOSWsmBridgeSetup
{
    internal static class Program
    {
        [DllImport("user32.dll")]
        private static extern bool SetProcessDPIAware();

        [STAThread]
        private static int Main(string[] args)
        {
            try { SetProcessDPIAware(); } catch { }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            bool silent = false;
            bool uninstall = false;
            bool noLaunch = false;
            string customDir = null;

            foreach (string raw in args)
            {
                if (string.IsNullOrWhiteSpace(raw)) continue;
                string a = raw.Trim();
                if (a.Equals("/S", StringComparison.OrdinalIgnoreCase) || a.Equals("--silent", StringComparison.OrdinalIgnoreCase))
                    silent = true;
                else if (a.Equals("/UNINSTALL", StringComparison.OrdinalIgnoreCase) || a.Equals("--uninstall", StringComparison.OrdinalIgnoreCase))
                    uninstall = true;
                else if (a.Equals("/NO-LAUNCH", StringComparison.OrdinalIgnoreCase))
                    noLaunch = true;
                else if (a.StartsWith("/DIR=", StringComparison.OrdinalIgnoreCase))
                    customDir = a.Substring(5).Trim('"');
                else if (a.StartsWith("--dir=", StringComparison.OrdinalIgnoreCase))
                    customDir = a.Substring(6).Trim('"');
            }

            string defaultDir = string.IsNullOrWhiteSpace(customDir)
                ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "WSM")
                : customDir;

            if (uninstall)
            {
                return RunUninstall(defaultDir, silent);
            }

            if (silent)
            {
                var opts = new InstallOptions
                {
                    InstallDir = defaultDir,
                    InstallWsmBinaries = true,
                    ConfigureBridge = true,
                    AutoInstallPrereqs = true,
                    MountHomeDrive = true,
                    DriveLetter = "W:",
                    SshPort = 52222,
                    GuestUser = "wsm",
                    DeployMacGuest = false,
                    CreateShortcuts = true
                };
                try
                {
                    InstallerEngine.ExecuteInstall(opts, null, null);
                    if (!noLaunch)
                    {
                        string mgr = Path.Combine(opts.InstallDir, "bin", "WsmManager.exe");
                        if (File.Exists(mgr)) Process.Start(new ProcessStartInfo(mgr) { UseShellExecute = true });
                    }
                    return 0;
                }
                catch
                {
                    return 1;
                }
            }

            using (var form = new WizardForm(defaultDir))
            {
                Application.Run(form);
                return form.ExitCode;
            }
        }

        private static int RunUninstall(string installDir, bool silent)
        {
            if (!silent)
            {
                var res = MessageBox.Show(
                    "Remove WacOS <-> WSM Bridge scheduled tasks, bridge runtime scripts, and Start Menu shortcuts?\n\n" +
                    "Your WSM macOS virtual machine, apps, and WacOS installation will NOT be deleted.",
                    "Uninstall WacOS <-> WSM Bridge",
                    MessageBoxButtons.YesNo,
                    MessageBoxIcon.Question);
                if (res != DialogResult.Yes) return 0;
            }

            try
            {
                InstallerEngine.ExecuteUninstall(installDir);
                if (!silent)
                {
                    MessageBox.Show(
                        "WacOS <-> WSM Bridge has been uninstalled.",
                        "Uninstall Complete",
                        MessageBoxButtons.OK,
                        MessageBoxIcon.Information);
                }
                return 0;
            }
            catch (Exception ex)
            {
                if (!silent)
                {
                    MessageBox.Show("Uninstall failed:\n" + ex.Message, "Uninstall Error", MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
                return 1;
            }
        }
    }

    internal sealed class InstallOptions
    {
        public string InstallDir;
        public bool InstallWsmBinaries;
        public bool ConfigureBridge;
        public bool AutoInstallPrereqs;
        public bool MountHomeDrive;
        public string DriveLetter;
        public int SshPort;
        public string GuestUser;
        public bool DeployMacGuest;
        public bool CreateShortcuts;
    }

    internal sealed class InstallResult
    {
        public bool Success;
        public List<string> Warnings = new List<string>();
        public string ErrorMessage;
    }

    internal static class InstallerEngine
    {
        private const string UninstallRegKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\WacOS-WSM-Bridge";
        private const string PayloadResourceName = "WacOSWsmBridge.payload.zip";

        public static bool HasOpenSsh()
        {
            return File.Exists(@"C:\Windows\System32\OpenSSH\ssh.exe");
        }

        public static bool HasWinFsp()
        {
            return File.Exists(@"C:\Program Files (x86)\WinFsp\bin\winfsp-x64.dll") ||
                   File.Exists(@"C:\Program Files\WinFsp\bin\winfsp-x64.dll");
        }

        public static bool HasSshfsWin()
        {
            return File.Exists(@"C:\Program Files\SSHFS-Win\bin\sshfs-win.exe") ||
                   File.Exists(@"C:\Program Files (x86)\SSHFS-Win\bin\sshfs-win.exe");
        }

        public static List<string> GetMissingPrereqs(bool includeHomeDrive)
        {
            var missing = new List<string>();
            if (!HasOpenSsh()) missing.Add("OpenSSH");
            if (includeHomeDrive)
            {
                if (!HasWinFsp()) missing.Add("WinFsp");
                if (!HasSshfsWin()) missing.Add("SSHFS-Win");
            }
            return missing;
        }

        public static bool IsPortOpen(string host, int port, int timeoutMs)
        {
            try
            {
                using (var client = new TcpClient())
                {
                    var ar = client.BeginConnect(host, port, null, null);
                    if (!ar.AsyncWaitHandle.WaitOne(timeoutMs)) return false;
                    client.EndConnect(ar);
                    return true;
                }
            }
            catch
            {
                return false;
            }
        }

        public static InstallResult ExecuteInstall(InstallOptions opts, Action<int, string> progress, Action<string> log)
        {
            var result = new InstallResult();
            Action<int, string> report = (pct, msg) =>
            {
                if (progress != null) progress(pct, msg);
                if (log != null) log(msg);
            };

            try
            {
                string installDir = Path.GetFullPath(opts.InstallDir);
                Directory.CreateDirectory(installDir);

                if (opts.InstallWsmBinaries)
                {
                    report(8, "Stopping running WSM processes in target folder...");
                    StopWsmProcesses(installDir, log);
                    Thread.Sleep(500);
                }

                report(18, "Extracting embedded WacOS <-> WSM v3.0.0 package...");
                string bridgeDir = Path.Combine(installDir, "bridge");
                Directory.CreateDirectory(bridgeDir);

                using (Stream resStream = Assembly.GetExecutingAssembly().GetManifestResourceStream(PayloadResourceName))
                {
                    if (resStream == null)
                        throw new InvalidOperationException("Embedded payload resource not found: " + PayloadResourceName);

                    using (var archive = new ZipArchive(resStream, ZipArchiveMode.Read))
                    {
                        int total = Math.Max(1, archive.Entries.Count);
                        int idx = 0;

                        // Backup existing bin\ once if updating binaries
                        string binDir = Path.Combine(installDir, "bin");
                        if (opts.InstallWsmBinaries && Directory.Exists(binDir) && File.Exists(Path.Combine(binDir, "wsmd.exe")))
                        {
                            string backupDir = Path.Combine(installDir, "backup-pre-v3.0.0");
                            if (!Directory.Exists(backupDir))
                            {
                                report(22, "Backing up existing WSM binaries to " + backupDir + "...");
                                CopyDirectory(binDir, Path.Combine(backupDir, "bin"));
                            }
                        }

                        foreach (ZipArchiveEntry entry in archive.Entries)
                        {
                            idx++;
                            string rel = entry.FullName.Replace('/', Path.DirectorySeparatorChar);
                            if (string.IsNullOrEmpty(rel) || rel.EndsWith(Path.DirectorySeparatorChar.ToString()))
                                continue;

                            bool isWsmCore = rel.StartsWith("bin" + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ||
                                             rel.StartsWith("ui" + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase);

                            string destPath;
                            if (isWsmCore)
                            {
                                if (!opts.InstallWsmBinaries) continue;
                                destPath = Path.Combine(installDir, rel);
                            }
                            else
                            {
                                destPath = Path.Combine(bridgeDir, rel);
                            }

                            string parent = Path.GetDirectoryName(destPath);
                            if (!string.IsNullOrEmpty(parent)) Directory.CreateDirectory(parent);

                            ExtractEntryWithRetry(entry, destPath);

                            int pct = 25 + (int)(35.0 * idx / total);
                            if (idx == 1 || idx == total || idx % 6 == 0)
                            {
                                if (progress != null) progress(pct, "Extracting " + rel);
                            }
                        }
                    }
                }
                if (log != null) log("[OK] Extracted files to " + installDir);

                if (opts.AutoInstallPrereqs)
                {
                    var missing = GetMissingPrereqs(opts.ConfigureBridge && opts.MountHomeDrive);
                    if (missing.Count == 0)
                    {
                        if (log != null) log("[OK] All Windows prerequisites already installed.");
                    }
                    else
                    {
                        report(62, "Installing missing prerequisites (" + string.Join(", ", missing.ToArray()) + ")...");
                        string prereqScript = Path.Combine(bridgeDir, "windows", "Install-Prerequisites.ps1");
                        string prereqArgs = "-NoProfile -ExecutionPolicy Bypass -File \"" + prereqScript + "\"";
                        if (!(opts.ConfigureBridge && opts.MountHomeDrive))
                            prereqArgs += " -IncludeHomeDriveDeps:$false";
                        int pCode = RunPowerShellElevated(prereqArgs, log);
                        if (pCode != 0)
                        {
                            string warn = "Prerequisite installer exited with code " + pCode + " (UAC cancelled or offline). You can install WinFsp/SSHFS-Win later.";
                            result.Warnings.Add(warn);
                            if (log != null) log("[WARN] " + warn);
                        }
                        else
                        {
                            if (log != null) log("[OK] Prerequisites installed.");
                        }
                    }
                }

                if (opts.ConfigureBridge)
                {
                    report(65, "Configuring WacOS <-> WSM bridge & logon tasks...");
                    string keyPath = Path.Combine(installDir, "runtime", "config", "guest", "id_ed25519");
                    if (!File.Exists(keyPath))
                    {
                        string warn = "WSM macOS guest SSH key not found yet (" + keyPath + "). " +
                                      "Launch WSM Manager once to initialize macOS, then run 'WacOS-WSM Bridge Setup' again to finish bridge task registration.";
                        result.Warnings.Add(warn);
                        if (log != null) log("[WARN] " + warn);
                    }
                    else
                    {
                        string psScript = Path.Combine(bridgeDir, "windows", "Install-WacOS-WSM-Bridge.ps1");
                        var psArgs = new StringBuilder();
                        psArgs.Append("-NoProfile -ExecutionPolicy Bypass -File \"").Append(psScript).Append("\"");
                        psArgs.Append(" -WsmRoot \"").Append(installDir).Append("\"");
                        psArgs.Append(" -SshPort ").Append(opts.SshPort);
                        psArgs.Append(" -GuestUser \"").Append(opts.GuestUser).Append("\"");
                        psArgs.Append(" -DriveLetter \"").Append(opts.DriveLetter).Append("\"");
                        if (!opts.MountHomeDrive) psArgs.Append(" -SkipHomeDrive");
                        if (opts.DeployMacGuest) psArgs.Append(" -InstallGuest");

                        int code = RunPowerShell(psArgs.ToString(), log);
                        if (code != 0)
                        {
                            string warn = "Bridge configuration script exited with code " + code + ". Check log above for details.";
                            result.Warnings.Add(warn);
                            if (log != null) log("[WARN] " + warn);
                        }
                        else
                        {
                            if (log != null) log("[OK] Bridge tasks and scripts configured.");
                        }
                    }
                }

                // Copy self as uninstaller
                report(86, "Registering uninstaller...");
                string uninstallerExe = Path.Combine(bridgeDir, "WacOS-WSM-Bridge-Uninstaller.exe");
                string selfExe = Assembly.GetExecutingAssembly().Location;
                if (!string.Equals(Path.GetFullPath(selfExe), Path.GetFullPath(uninstallerExe), StringComparison.OrdinalIgnoreCase))
                {
                    File.Copy(selfExe, uninstallerExe, true);
                }

                if (opts.CreateShortcuts)
                {
                    report(92, "Creating Start Menu shortcuts & Add/Remove Programs entry...");
                    CreateStartMenuShortcuts(installDir, bridgeDir, uninstallerExe);
                    RegisterUninstallEntry(installDir, uninstallerExe);
                    if (log != null) log("[OK] Start Menu shortcuts and Windows Uninstall entry registered.");
                }

                report(100, "Installation complete!");
                result.Success = true;
                return result;
            }
            catch (Exception ex)
            {
                result.Success = false;
                result.ErrorMessage = ex.Message;
                if (log != null) log("[ERROR] " + ex.Message);
                return result;
            }
        }

        public static void ExecuteUninstall(string installDir)
        {
            string bridgeDir = Path.Combine(installDir, "bridge");
            string psUninstall = Path.Combine(bridgeDir, "windows", "Uninstall-WacOS-WSM-Bridge.ps1");
            if (File.Exists(psUninstall))
            {
                RunPowerShell("-NoProfile -ExecutionPolicy Bypass -File \"" + psUninstall + "\" -WsmRoot \"" + installDir + "\"", null);
            }

            string startFolder = GetStartMenuFolder();
            if (Directory.Exists(startFolder))
            {
                try { Directory.Delete(startFolder, true); } catch { }
            }

            try { Registry.CurrentUser.DeleteSubKeyTree(UninstallRegKey, false); } catch { }
        }

        private static void StopWsmProcesses(string installDir, Action<string> log)
        {
            string normDir = Path.GetFullPath(installDir).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
            string[] names = { "WsmManager", "wsmd", "wsm", "wsmlaunch" };
            foreach (string name in names)
            {
                try
                {
                    foreach (Process p in Process.GetProcessesByName(name))
                    {
                        try
                        {
                            string procPath = null;
                            try { procPath = p.MainModule != null ? p.MainModule.FileName : null; } catch { }
                            if (!string.IsNullOrEmpty(procPath) &&
                                !procPath.StartsWith(normDir, StringComparison.OrdinalIgnoreCase))
                            {
                                continue;
                            }
                            if (log != null) log("Stopping " + p.ProcessName + " (PID " + p.Id + ")...");
                            p.Kill();
                            p.WaitForExit(3000);
                        }
                        catch { }
                        finally { p.Dispose(); }
                    }
                }
                catch { }
            }
        }

        private static void ExtractEntryWithRetry(ZipArchiveEntry entry, string destPath)
        {
            for (int attempt = 0; attempt < 5; attempt++)
            {
                try
                {
                    entry.ExtractToFile(destPath, true);
                    return;
                }
                catch (IOException)
                {
                    if (attempt >= 4) throw;
                    Thread.Sleep(350);
                }
            }
        }

        private static int RunPowerShellElevated(string arguments, Action<string> log)
        {
            string psExe = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
            var psi = new ProcessStartInfo
            {
                FileName = psExe,
                Arguments = arguments,
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Normal
            };
            try
            {
                using (var proc = Process.Start(psi))
                {
                    if (proc == null) return 1;
                    proc.WaitForExit();
                    return proc.ExitCode;
                }
            }
            catch (Exception ex)
            {
                if (log != null) log("[WARN] Could not launch elevated prerequisite installer: " + ex.Message);
                return 1;
            }
        }

        private static int RunPowerShell(string arguments, Action<string> log)
        {
            string psExe = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
            var psi = new ProcessStartInfo
            {
                FileName = psExe,
                Arguments = arguments,
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true
            };
            using (var proc = new Process { StartInfo = psi })
            {
                proc.OutputDataReceived += (s, e) => { if (!string.IsNullOrEmpty(e.Data) && log != null) log(e.Data); };
                proc.ErrorDataReceived += (s, e) => { if (!string.IsNullOrEmpty(e.Data) && log != null) log("[PS] " + e.Data); };
                proc.Start();
                proc.BeginOutputReadLine();
                proc.BeginErrorReadLine();
                proc.WaitForExit();
                return proc.ExitCode;
            }
        }

        private static void CopyDirectory(string sourceDir, string destDir)
        {
            Directory.CreateDirectory(destDir);
            foreach (string file in Directory.GetFiles(sourceDir))
            {
                File.Copy(file, Path.Combine(destDir, Path.GetFileName(file)), true);
            }
            foreach (string dir in Directory.GetDirectories(sourceDir))
            {
                CopyDirectory(dir, Path.Combine(destDir, Path.GetFileName(dir)));
            }
        }

        private static string GetStartMenuFolder()
        {
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), "WacOS-WSM Bridge");
        }

        private static void CreateStartMenuShortcuts(string installDir, string bridgeDir, string uninstallerExe)
        {
            string folder = GetStartMenuFolder();
            Directory.CreateDirectory(folder);

            string mgrExe = Path.Combine(installDir, "bin", "WsmManager.exe");
            if (File.Exists(mgrExe))
            {
                CreateShortcut(Path.Combine(folder, "WSM Manager.lnk"), mgrExe, "", Path.GetDirectoryName(mgrExe), "Launch Windows Subsystem for macOS Manager", mgrExe);
            }

            string psExe = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
            string testScript = Path.Combine(bridgeDir, "windows", "Test-WacOS-WSM-Bridge.ps1");
            if (File.Exists(testScript))
            {
                CreateShortcut(
                    Path.Combine(folder, "WacOS-WSM Bridge Health Check.lnk"),
                    psExe,
                    "-NoExit -ExecutionPolicy Bypass -File \"" + testScript + "\" -WsmRoot \"" + installDir + "\"",
                    bridgeDir,
                    "Verify WacOS <-> WSM bridge health",
                    uninstallerExe);
            }

            CreateShortcut(
                Path.Combine(folder, "Uninstall WacOS-WSM Bridge.lnk"),
                uninstallerExe,
                "/UNINSTALL /DIR=\"" + installDir + "\"",
                bridgeDir,
                "Uninstall WacOS <-> WSM Bridge",
                uninstallerExe);
        }

        private static void CreateShortcut(string lnkPath, string targetPath, string args, string workDir, string desc, string iconPath)
        {
            Type t = Type.GetTypeFromProgID("WScript.Shell");
            if (t == null) return;
            object shell = Activator.CreateInstance(t);
            try
            {
                object sc = t.InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, shell, new object[] { lnkPath });
                Type st = sc.GetType();
                st.InvokeMember("TargetPath", BindingFlags.SetProperty, null, sc, new object[] { targetPath });
                st.InvokeMember("Arguments", BindingFlags.SetProperty, null, sc, new object[] { args ?? "" });
                st.InvokeMember("WorkingDirectory", BindingFlags.SetProperty, null, sc, new object[] { workDir ?? "" });
                st.InvokeMember("Description", BindingFlags.SetProperty, null, sc, new object[] { desc ?? "" });
                if (!string.IsNullOrEmpty(iconPath) && File.Exists(iconPath))
                    st.InvokeMember("IconLocation", BindingFlags.SetProperty, null, sc, new object[] { iconPath + ",0" });
                st.InvokeMember("Save", BindingFlags.InvokeMethod, null, sc, null);
                Marshal.FinalReleaseComObject(sc);
            }
            finally
            {
                Marshal.FinalReleaseComObject(shell);
            }
        }

        private static void RegisterUninstallEntry(string installDir, string uninstallerExe)
        {
            using (RegistryKey key = Registry.CurrentUser.CreateSubKey(UninstallRegKey))
            {
                if (key == null) return;
                key.SetValue("DisplayName", "WacOS <-> WSM Compatibility Layer");
                key.SetValue("DisplayVersion", "3.0.0");
                key.SetValue("Publisher", "aihamawd");
                key.SetValue("InstallLocation", installDir);
                key.SetValue("DisplayIcon", uninstallerExe + ",0");
                key.SetValue("UninstallString", "\"" + uninstallerExe + "\" /UNINSTALL /DIR=\"" + installDir + "\"");
                key.SetValue("QuietUninstallString", "\"" + uninstallerExe + "\" /S /UNINSTALL /DIR=\"" + installDir + "\"");
                key.SetValue("URLInfoAbout", "https://github.com/aihamawd/wacos-wsm-bridge");
                key.SetValue("NoModify", 1, RegistryValueKind.DWord);
                key.SetValue("NoRepair", 1, RegistryValueKind.DWord);
            }
        }
    }

    internal sealed class WizardForm : Form
    {
        public int ExitCode { get; private set; }

        private int _page = 0; // 0=Welcome, 1=Options, 2=Installing, 3=Finish
        private readonly Panel _headerPanel;
        private readonly Label _lblHeaderTitle;
        private readonly Label _lblHeaderSub;
        private readonly Panel _contentHost;
        private readonly Panel _footerPanel;
        private readonly Button _btnBack;
        private readonly Button _btnNext;
        private readonly Button _btnCancel;

        // Page panels
        private readonly Panel _pWelcome;
        private readonly Panel _pOptions;
        private readonly Panel _pInstalling;
        private readonly Panel _pFinish;

        // Options controls
        private readonly TextBox _txtDir;
        private readonly CheckBox _chkBinaries;
        private readonly CheckBox _chkPrereqs;
        private readonly Label _lblPrereqStatus;
        private readonly CheckBox _chkBridge;
        private readonly CheckBox _chkHomeDrive;
        private readonly TextBox _txtDrive;
        private readonly TextBox _txtPort;
        private readonly TextBox _txtGuestUser;
        private readonly CheckBox _chkDeployGuest;
        private readonly Label _lblGuestStatus;
        private readonly CheckBox _chkShortcuts;

        // Installing controls
        private readonly Label _lblStatus;
        private readonly ProgressBar _progressBar;
        private readonly TextBox _txtLog;

        // Finish controls
        private readonly Label _lblFinishTitle;
        private readonly Label _lblFinishSummary;
        private readonly CheckBox _chkLaunchMgr;
        private readonly CheckBox _chkRunHealth;

        private bool _isInstalling;
        private InstallResult _lastResult;

        public WizardForm(string defaultInstallDir)
        {
            Text = "WacOS <-> WSM Compatibility Layer v3.0.0 Setup";
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(580, 482);
            Font = new Font("Segoe UI", 9.5f);
            BackColor = Color.White;
            try { Icon = Icon.ExtractAssociatedIcon(Assembly.GetExecutingAssembly().Location); } catch { }

            // Header
            _headerPanel = new Panel
            {
                Dock = DockStyle.Top,
                Height = 76,
                BackColor = Color.FromArgb(24, 28, 36),
                Padding = new Padding(22, 14, 22, 12)
            };
            _lblHeaderTitle = new Label
            {
                Text = "WacOS <-> WSM Compatibility Layer",
                ForeColor = Color.White,
                Font = new Font("Segoe UI Semibold", 13.5f),
                AutoSize = true,
                Location = new Point(22, 13)
            };
            _lblHeaderSub = new Label
            {
                Text = "Version 3.0.0  •  Windows Setup Wizard",
                ForeColor = Color.FromArgb(180, 192, 210),
                Font = new Font("Segoe UI", 9f),
                AutoSize = true,
                Location = new Point(23, 42)
            };
            _headerPanel.Controls.Add(_lblHeaderTitle);
            _headerPanel.Controls.Add(_lblHeaderSub);

            // Footer
            _footerPanel = new Panel
            {
                Dock = DockStyle.Bottom,
                Height = 56,
                BackColor = Color.FromArgb(246, 247, 249)
            };
            var sep = new Panel { Dock = DockStyle.Top, Height = 1, BackColor = Color.FromArgb(220, 224, 230) };
            _btnBack = new Button { Text = "< Back", Size = new Size(88, 30), Location = new Point(282, 13), FlatStyle = FlatStyle.System };
            _btnNext = new Button { Text = "Next >", Size = new Size(92, 30), Location = new Point(378, 13), FlatStyle = FlatStyle.System };
            _btnCancel = new Button { Text = "Cancel", Size = new Size(88, 30), Location = new Point(478, 13), FlatStyle = FlatStyle.System };
            _btnBack.Click += (s, e) => ShowPage(_page - 1);
            _btnNext.Click += OnNextClicked;
            _btnCancel.Click += (s, e) => Close();
            _footerPanel.Controls.AddRange(new Control[] { sep, _btnBack, _btnNext, _btnCancel });

            // Content host
            _contentHost = new Panel { Dock = DockStyle.Fill, BackColor = Color.White, Padding = new Padding(24, 18, 24, 14) };

            // --- Page 0: Welcome ---
            _pWelcome = new Panel { Dock = DockStyle.Fill };
            var lblWTitle = new Label
            {
                Text = "Welcome to the WacOS <-> WSM Bridge Setup Wizard",
                Font = new Font("Segoe UI Semibold", 12f),
                AutoSize = true,
                Location = new Point(0, 4)
            };
            var lblWBody = new Label
            {
                Text =
                    "This wizard will automatically install and configure the WacOS <-> WSM v3.0.0 compatibility layer on your PC — no manual file copying required.\n\n" +
                    "What this installer sets up:\n" +
                    "  •  WSM v3.0 binaries & UI (global menu bar docking, RDP/DPI fixes, click-to-focus)\n" +
                    "  •  macOS -> WacOS Notification & Dark/Light Appearance Sync bridge\n" +
                    "  •  Automatic macOS Home Drive mounting (W:\\ via SSHFS-Win)\n" +
                    "  •  Optional one-click deployment of macOS guest bridges over SSH\n" +
                    "  •  Start Menu shortcuts & clean Windows Uninstaller\n\n" +
                    "Click Next to choose your install location and options.",
                AutoSize = false,
                Size = new Size(526, 235),
                Location = new Point(0, 38)
            };
            _pWelcome.Controls.AddRange(new Control[] { lblWTitle, lblWBody });

            // --- Page 1: Options ---
            _pOptions = new Panel { Dock = DockStyle.Fill };
            var lblDir = new Label { Text = "WSM Installation Folder:", AutoSize = true, Location = new Point(0, 2) };
            _txtDir = new TextBox { Text = defaultInstallDir, Location = new Point(0, 24), Size = new Size(432, 25) };
            var btnBrowse = new Button { Text = "Browse...", Location = new Point(440, 23), Size = new Size(86, 27), FlatStyle = FlatStyle.System };
            btnBrowse.Click += (s, e) =>
            {
                using (var fbd = new FolderBrowserDialog { Description = "Select WSM Installation Folder", SelectedPath = _txtDir.Text })
                {
                    if (fbd.ShowDialog(this) == DialogResult.OK) _txtDir.Text = fbd.SelectedPath;
                }
            };

            _chkBinaries = new CheckBox { Text = "Install / update WSM v3.0 binaries and UI (backs up existing bin\\)", Checked = true, AutoSize = true, Location = new Point(0, 58) };
            _chkPrereqs = new CheckBox { Text = "Auto-install missing prerequisites (OpenSSH, WinFsp, SSHFS-Win)", Checked = true, AutoSize = true, Location = new Point(0, 82) };
            _lblPrereqStatus = new Label { Text = "", Font = new Font("Segoe UI", 8.5f), AutoSize = true, Location = new Point(20, 104) };
            _chkBridge = new CheckBox { Text = "Configure WacOS <-> WSM bridge scripts & automatic logon tasks", Checked = true, AutoSize = true, Location = new Point(0, 126) };
            _chkHomeDrive = new CheckBox { Text = "Mount macOS $HOME drive (W:\\ via WinFsp + SSHFS-Win)", Checked = true, AutoSize = true, Location = new Point(20, 150) };

            var lblDrive = new Label { Text = "Drive:", AutoSize = true, Location = new Point(22, 178) };
            _txtDrive = new TextBox { Text = "W:", Location = new Point(66, 174), Size = new Size(44, 24) };
            var lblPort = new Label { Text = "SSH Port:", AutoSize = true, Location = new Point(126, 178) };
            _txtPort = new TextBox { Text = "52222", Location = new Point(190, 174), Size = new Size(64, 24) };
            var lblUser = new Label { Text = "Guest User:", AutoSize = true, Location = new Point(270, 178) };
            _txtGuestUser = new TextBox { Text = "wsm", Location = new Point(348, 174), Size = new Size(92, 24) };

            _chkDeployGuest = new CheckBox { Text = "Also deploy unified WacOS WSM Bridge.app to macOS guest over SSH", Checked = false, AutoSize = true, Location = new Point(20, 206) };
            _lblGuestStatus = new Label { Text = "Checking macOS guest SSH...", ForeColor = Color.DimGray, Font = new Font("Segoe UI", 8.5f), AutoSize = true, Location = new Point(38, 228) };
            _chkShortcuts = new CheckBox { Text = "Create Start Menu shortcuts & register Windows Uninstaller", Checked = true, AutoSize = true, Location = new Point(0, 254) };

            _chkBridge.CheckedChanged += (s, e) => { UpdateBridgeOptionsEnabled(); RefreshPrereqStatus(); };
            _chkHomeDrive.CheckedChanged += (s, e) => { _txtDrive.Enabled = _chkBridge.Checked && _chkHomeDrive.Checked; RefreshPrereqStatus(); };

            _pOptions.Controls.AddRange(new Control[]
            {
                lblDir, _txtDir, btnBrowse, _chkBinaries, _chkPrereqs, _lblPrereqStatus, _chkBridge, _chkHomeDrive,
                lblDrive, _txtDrive, lblPort, _txtPort, lblUser, _txtGuestUser,
                _chkDeployGuest, _lblGuestStatus, _chkShortcuts
            });

            // --- Page 2: Installing ---
            _pInstalling = new Panel { Dock = DockStyle.Fill };
            _lblStatus = new Label { Text = "Preparing installation...", AutoSize = false, Size = new Size(526, 22), Location = new Point(0, 4) };
            _progressBar = new ProgressBar { Location = new Point(0, 30), Size = new Size(526, 22), Minimum = 0, Maximum = 100 };
            _txtLog = new TextBox
            {
                Multiline = true,
                ReadOnly = true,
                ScrollBars = ScrollBars.Vertical,
                Font = new Font("Consolas", 8.5f),
                BackColor = Color.FromArgb(248, 249, 251),
                Location = new Point(0, 64),
                Size = new Size(526, 204)
            };
            _pInstalling.Controls.AddRange(new Control[] { _lblStatus, _progressBar, _txtLog });

            // --- Page 3: Finish ---
            _pFinish = new Panel { Dock = DockStyle.Fill };
            _lblFinishTitle = new Label { Text = "Installation Complete", Font = new Font("Segoe UI Semibold", 12f), AutoSize = true, Location = new Point(0, 4) };
            _lblFinishSummary = new Label { AutoSize = false, Size = new Size(526, 155), Location = new Point(0, 36) };
            _chkLaunchMgr = new CheckBox { Text = "Launch WSM Manager now", Checked = true, AutoSize = true, Location = new Point(0, 200) };
            _chkRunHealth = new CheckBox { Text = "Run WacOS <-> WSM Bridge Health Check", Checked = false, AutoSize = true, Location = new Point(0, 226) };
            _pFinish.Controls.AddRange(new Control[] { _lblFinishTitle, _lblFinishSummary, _chkLaunchMgr, _chkRunHealth });

            _contentHost.Controls.AddRange(new Control[] { _pWelcome, _pOptions, _pInstalling, _pFinish });
            Controls.Add(_contentHost);
            Controls.Add(_footerPanel);
            Controls.Add(_headerPanel);

            FormClosing += (s, e) =>
            {
                if (_isInstalling) e.Cancel = true;
            };

            ShowPage(0);
            RefreshPrereqStatus();
            ProbeGuestSshAsync();
        }

        private void RefreshPrereqStatus()
        {
            var missing = InstallerEngine.GetMissingPrereqs(_chkBridge.Checked && _chkHomeDrive.Checked);
            if (missing.Count == 0)
            {
                _lblPrereqStatus.Text = "Detected: OpenSSH, WinFsp, and SSHFS-Win are already installed.";
                _lblPrereqStatus.ForeColor = Color.FromArgb(22, 122, 54);
            }
            else
            {
                _lblPrereqStatus.Text = "Missing: " + string.Join(", ", missing.ToArray()) + " (will auto-install via winget / MSI).";
                _lblPrereqStatus.ForeColor = Color.FromArgb(166, 98, 0);
            }
        }

        private void ProbeGuestSshAsync()
        {
            Task.Run(() =>
            {
                bool reachable = InstallerEngine.IsPortOpen("127.0.0.1", 52222, 600);
                try
                {
                    BeginInvoke((Action)(() =>
                    {
                        if (reachable)
                        {
                            _lblGuestStatus.Text = "WSM macOS guest detected on 127.0.0.1:52222 (ready for SSH deployment).";
                            _lblGuestStatus.ForeColor = Color.FromArgb(22, 122, 54);
                        }
                        else
                        {
                            _lblGuestStatus.Text = "WSM macOS guest not running right now (you can deploy guest bridges later).";
                            _lblGuestStatus.ForeColor = Color.DimGray;
                        }
                    }));
                }
                catch { }
            });
        }

        private void UpdateBridgeOptionsEnabled()
        {
            bool on = _chkBridge.Checked;
            _chkHomeDrive.Enabled = on;
            _txtDrive.Enabled = on && _chkHomeDrive.Checked;
            _txtPort.Enabled = on;
            _txtGuestUser.Enabled = on;
            _chkDeployGuest.Enabled = on;
        }

        private void ShowPage(int page)
        {
            _page = page;
            _pWelcome.Visible = (page == 0);
            _pOptions.Visible = (page == 1);
            _pInstalling.Visible = (page == 2);
            _pFinish.Visible = (page == 3);

            if (page == 0)
            {
                _lblHeaderSub.Text = "Version 3.0.0  •  Welcome";
                _btnBack.Enabled = false;
                _btnNext.Enabled = true;
                _btnNext.Text = "Next >";
                _btnCancel.Enabled = true;
                AcceptButton = _btnNext;
            }
            else if (page == 1)
            {
                _lblHeaderSub.Text = "Version 3.0.0  •  Choose Install Location & Components";
                _btnBack.Enabled = true;
                _btnNext.Enabled = true;
                _btnNext.Text = "Install";
                _btnCancel.Enabled = true;
                AcceptButton = _btnNext;
            }
            else if (page == 2)
            {
                _lblHeaderSub.Text = "Version 3.0.0  •  Installing...";
                _btnBack.Enabled = false;
                _btnNext.Enabled = false;
                _btnCancel.Enabled = false;
            }
            else if (page == 3)
            {
                _lblHeaderSub.Text = "Version 3.0.0  •  Setup Complete";
                _btnBack.Enabled = false;
                _btnNext.Enabled = true;
                _btnNext.Text = "Finish";
                _btnCancel.Enabled = false;
                AcceptButton = _btnNext;
            }
        }

        private async void OnNextClicked(object sender, EventArgs e)
        {
            if (_page == 0)
            {
                ShowPage(1);
                return;
            }

            if (_page == 1)
            {
                int port;
                if (!int.TryParse(_txtPort.Text.Trim(), out port) || port < 1 || port > 65535)
                {
                    MessageBox.Show(this, "Please enter a valid SSH port (1-65535).", "Invalid Option", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
                if (string.IsNullOrWhiteSpace(_txtDir.Text))
                {
                    MessageBox.Show(this, "Please choose an installation folder.", "Invalid Option", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }

                var opts = new InstallOptions
                {
                    InstallDir = _txtDir.Text.Trim(),
                    InstallWsmBinaries = _chkBinaries.Checked,
                    ConfigureBridge = _chkBridge.Checked,
                    AutoInstallPrereqs = _chkPrereqs.Checked,
                    MountHomeDrive = _chkHomeDrive.Checked,
                    DriveLetter = _txtDrive.Text.Trim(),
                    SshPort = port,
                    GuestUser = _txtGuestUser.Text.Trim(),
                    DeployMacGuest = _chkDeployGuest.Checked,
                    CreateShortcuts = _chkShortcuts.Checked
                };

                ShowPage(2);
                _isInstalling = true;
                _txtLog.Clear();
                _progressBar.Value = 0;

                _lastResult = await Task.Run(() => InstallerEngine.ExecuteInstall(
                    opts,
                    (pct, msg) => BeginInvoke((Action)(() =>
                    {
                        _progressBar.Value = Math.Max(0, Math.Min(100, pct));
                        _lblStatus.Text = msg;
                    })),
                    line => BeginInvoke((Action)(() =>
                    {
                        _txtLog.AppendText(line + Environment.NewLine);
                    }))));

                _isInstalling = false;

                if (_lastResult.Success)
                {
                    ExitCode = 0;
                    _lblFinishTitle.Text = "WacOS <-> WSM Compatibility Layer v3.0.0 Installed";
                    var sb = new StringBuilder();
                    sb.AppendLine("Installation completed successfully in:");
                    sb.AppendLine(opts.InstallDir);
                    sb.AppendLine();
                    if (_lastResult.Warnings.Count > 0)
                    {
                        sb.AppendLine("Notes:");
                        foreach (string w in _lastResult.Warnings) sb.AppendLine("• " + w);
                    }
                    else
                    {
                        sb.AppendLine("All selected components and logon tasks are ready.");
                        sb.AppendLine("Remember to grant Full Disk Access to ~/Applications/WSM Notification Bridge.app inside macOS if you haven't already.");
                    }
                    _lblFinishSummary.Text = sb.ToString();
                    _chkLaunchMgr.Visible = File.Exists(Path.Combine(opts.InstallDir, "bin", "WsmManager.exe"));
                    _chkRunHealth.Visible = File.Exists(Path.Combine(opts.InstallDir, "bridge", "windows", "Test-WacOS-WSM-Bridge.ps1"));
                }
                else
                {
                    ExitCode = 1;
                    _lblFinishTitle.Text = "Installation Failed";
                    _lblFinishSummary.Text = "An error occurred during installation:\n\n" + _lastResult.ErrorMessage;
                    _chkLaunchMgr.Checked = false;
                    _chkLaunchMgr.Visible = false;
                    _chkRunHealth.Checked = false;
                    _chkRunHealth.Visible = false;
                }

                ShowPage(3);
                return;
            }

            if (_page == 3)
            {
                string dir = _txtDir.Text.Trim();
                if (_lastResult != null && _lastResult.Success)
                {
                    if (_chkLaunchMgr.Visible && _chkLaunchMgr.Checked)
                    {
                        string mgr = Path.Combine(dir, "bin", "WsmManager.exe");
                        if (File.Exists(mgr))
                        {
                            try { Process.Start(new ProcessStartInfo(mgr) { WorkingDirectory = Path.GetDirectoryName(mgr), UseShellExecute = true }); } catch { }
                        }
                    }
                    if (_chkRunHealth.Visible && _chkRunHealth.Checked)
                    {
                        string psExe = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
                        string testScript = Path.Combine(dir, "bridge", "windows", "Test-WacOS-WSM-Bridge.ps1");
                        if (File.Exists(testScript))
                        {
                            try
                            {
                                Process.Start(new ProcessStartInfo(psExe, "-NoExit -ExecutionPolicy Bypass -File \"" + testScript + "\" -WsmRoot \"" + dir + "\"") { UseShellExecute = true });
                            }
                            catch { }
                        }
                    }
                }
                Close();
            }
        }
    }
}
