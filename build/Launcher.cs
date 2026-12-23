// Free Space Tool - the .exe. It opens the same PowerShell scripts of this folder, which travel inside it.
// Nothing is unpacked to the disk and no other process is started to open the window.
using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

static class Launcher
{
    const string Name = "Free Space Tool";
#if PT_BR
    const string UnknownOption = "Opção desconhecida. Use sem opções ou com -Simulate.";
    const string Failed = "A Free Space Tool encontrou um erro e precisou parar.";
#else
    const string UnknownOption = "Unknown option. Run it without options or with -Simulate.";
    const string Failed = "Free Space Tool ran into an error and had to stop.";
#endif

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int MessageBoxW(IntPtr owner, string text, string title, uint type);

    static void Say(string text, bool error) { MessageBoxW(IntPtr.Zero, text, Name, error ? 0x10u : 0x40u); }

    static Hashtable ReadFiles()
    {
        Hashtable files = new Hashtable(StringComparer.OrdinalIgnoreCase);
        Assembly me = Assembly.GetExecutingAssembly();
        foreach (string name in me.GetManifestResourceNames())
        {
            if (!name.StartsWith("fst/")) continue;
            using (StreamReader r = new StreamReader(me.GetManifestResourceStream(name), Encoding.UTF8))
                files[name.Substring(4).Replace('/', '\\')] = r.ReadToEnd();
        }
        return files;
    }

    [STAThread]
    static int Main(string[] args)
    {
        bool simulate = args.Length > 0 && string.Equals(args[0].TrimStart('-', '/'), "Simulate", StringComparison.OrdinalIgnoreCase);
        if (args.Length > 0 && !simulate) { Say(UnknownOption, true); return 2; }
        try
        {
            // Same effect as "powershell -ExecutionPolicy Bypass", only inside this process: Windows modules need it to load.
            Environment.SetEnvironmentVariable("PSExecutionPolicyPreference", "Bypass");
            Hashtable files = ReadFiles();
            using (Runspace space = RunspaceFactory.CreateRunspace())
            {
                space.ApartmentState = ApartmentState.STA;
                space.ThreadOptions = PSThreadOptions.UseCurrentThread;
                space.Open();
                space.SessionStateProxy.SetVariable("FstEmbedded", files);
                space.SessionStateProxy.SetVariable("FstExeFolder", AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\'));
                using (PowerShell shell = PowerShell.Create())
                {
                    shell.Runspace = space;
                    shell.AddScript((string)files["FreeSpaceTool.ps1"]);
                    if (simulate) shell.AddParameter("Simulate");
                    List<string> lines = new List<string>();
                    foreach (PSObject o in shell.Invoke()) if (o != null) lines.Add(o.ToString());
                    if (simulate && lines.Count > 0) Say(string.Join("\n", lines.ToArray()), false);
                }
            }
            return 0;
        }
        catch (Exception e)
        {
            Say(Failed + "\n\n" + e.GetBaseException().Message, true);
            return 1;
        }
    }
}
