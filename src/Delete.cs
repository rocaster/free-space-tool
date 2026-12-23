// Free Space Tool - deleting engine. Everything that deletes a file is in this one class.
// Must stay compatible with C# 5 (the compiler used by Windows PowerShell 5.1).
//
// How it stays safe even when a user plants a link (junction) inside a folder that is being cleaned:
//  1. it never enters or deletes links of any kind;
//  2. the folder being cleaned stays open, so it cannot be swapped by another one meanwhile;
//  3. each file is opened first, Windows is asked for the REAL path of the open file, and the file is
//     deleted through that same handle only when the real path is the expected one.
using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace FreeSpace
{
    public class Cleaner
    {
        const uint ATTR_READONLY = 0x1, ATTR_DIRECTORY = 0x10, ATTR_REPARSE = 0x400;
        const uint READ_ATTRIBUTES = 0x80, WRITE_ATTRIBUTES = 0x100, DELETE = 0x10000;
        const uint SHARE_READ_WRITE = 3, SHARE_ALL = 7;
        const uint OPEN_FLAGS = 0x02200000;   // BACKUP_SEMANTICS (folders) + OPEN_REPARSE_POINT (never follow a link)
        const int ERROR_SHARING = 32, ERROR_LOCK = 33;

        public volatile bool Cancel;
        public volatile string Current = "";
        public TextWriter Log;
        public Hashtable Words = new Hashtable();   // texts of the log, from the lang folder
        public long Bytes, Files, Skipped, InUse;
        string[] forbidden = new string[0], forbiddenExact = new string[0];

        [StructLayout(LayoutKind.Sequential)]
        struct BasicInfo { public long Creation, Access, Write, Change; public uint Attributes; }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern uint GetFinalPathNameByHandleW(IntPtr h, StringBuilder path, uint size, uint flags);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool SetFileInformationByHandle(IntPtr h, int kind, ref int info, int size);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool SetFileInformationByHandle(IntPtr h, int kind, ref BasicInfo info, int size);

        // inside: neither these folders nor anything in them. exact: only the folder itself.
        // Folders that CONTAIN one of them are refused too.
        public void Forbid(string[] inside, string[] exact) { forbidden = inside; forbiddenExact = exact; }

        public bool IsForbidden(string path)
        {
            string p = path.TrimEnd('\\');
            if (p.Length < 4 || p[1] != ':' || p[2] != '\\' || p.Contains("\\..") || p.Contains("*")) return true;
            foreach (string f in forbidden)
                if (Same(p, f) || Inside(p, f) || Inside(f, p)) return true;
            foreach (string f in forbiddenExact)
                if (Same(p, f) || Inside(f, p)) return true;
            return false;
        }

        static bool Same(string a, string b) { return string.Equals(a, b, StringComparison.OrdinalIgnoreCase); }
        static bool Inside(string child, string parent) { return child.StartsWith(parent + "\\", StringComparison.OrdinalIgnoreCase); }

        static string RealPath(IntPtr h)
        {
            StringBuilder b = new StringBuilder(32768);
            uint n = GetFinalPathNameByHandleW(h, b, (uint)b.Capacity, 0);
            if (n == 0 || n >= b.Capacity) return null;
            string s = b.ToString();
            return s.StartsWith("\\\\?\\") ? s.Substring(4) : s;
        }

        void Write(string what, long size, string path)
        {
            if (Log != null) Log.WriteLine((Words[what] ?? what) + "\t" + (size / 1024) + " KB\t" + path);
        }

        void Skip(string why, string path)
        {
            Skipped++;
            Write(why, 0, path);
        }

        // Opens a file or folder and gives the handle back only when it is really at that path and is not a link.
        IntPtr OpenChecked(string path, uint access, uint share, out uint attributes, out uint links)
        {
            attributes = 0; links = 0;
            IntPtr h = Scanner.CreateFileW(Scanner.Long(path), access, share, IntPtr.Zero, 3, OPEN_FLAGS, IntPtr.Zero);
            if (h == Scanner.INVALID)
            {
                int e = Marshal.GetLastWin32Error();
                if (e == ERROR_SHARING || e == ERROR_LOCK) { InUse++; Skip("LogInUse", path); }
                else if (e != 2 && e != 3) Skip("LogNoAccess", path);
                return Scanner.INVALID;
            }
            Scanner.HandleInfo i;
            string real = RealPath(h);
            if (real == null || !Same(real, path) || !Scanner.GetFileInformationByHandle(h, out i) || (i.Attributes & ATTR_REPARSE) != 0)
            {
                Scanner.CloseHandle(h);
                Skip("LogLink", path);
                return Scanner.INVALID;
            }
            attributes = i.Attributes; links = i.Links;
            return h;
        }

        // Deletes the CONTENTS of one allowed folder (the folder itself stays), or one single file.
        // minDays: only files created AND changed more than this many days ago. simulate: writes the log and deletes nothing.
        public void Delete(string root, int minDays, string pattern, bool simulate)
        {
            root = root.TrimEnd('\\');
            if (IsForbidden(root)) throw new InvalidOperationException("Forbidden path: " + root);
            long limit = minDays > 0 ? DateTime.UtcNow.AddDays(-minDays).ToFileTimeUtc() : long.MaxValue;
            Scanner.FindData d;
            IntPtr f = Scanner.FindFirstFileExW(Scanner.Long(root), 1, out d, 0, IntPtr.Zero, 0);
            if (f == Scanner.INVALID) return;
            Scanner.FindClose(f);
            if ((d.Attributes & ATTR_DIRECTORY) != 0) Folder(root, limit, pattern, simulate);
            else DeleteFile(root, ref d, limit, simulate);
        }

        static bool IsOld(ref Scanner.FindData d, long limit)
        {
            long written = ((long)d.WriteHigh << 32) | d.WriteLow;
            long created = ((long)d.CreationHigh << 32) | d.CreationLow;
            return Math.Max(written, created) <= limit;
        }

        void Folder(string dir, long limit, string pattern, bool simulate)
        {
            if (Cancel) return;
            Current = dir;
            uint a, n;
            // Not sharing DELETE keeps this folder in place while it is being cleaned.
            IntPtr hold = OpenChecked(dir, READ_ATTRIBUTES, SHARE_READ_WRITE, out a, out n);
            if (hold == Scanner.INVALID) return;
            try
            {
                List<Scanner.FindData> items = new List<Scanner.FindData>();
                Scanner.FindData d;
                IntPtr f = Scanner.FindFirstFileExW(Scanner.Long(dir + "\\" + pattern), 1, out d, 0, IntPtr.Zero, 2);
                if (f == Scanner.INVALID) return;
                try { do { if (d.Name != "." && d.Name != "..") items.Add(d); } while (Scanner.FindNextFileW(f, out d)); }
                finally { Scanner.FindClose(f); }

                for (int i = 0; i < items.Count; i++)
                {
                    if (Cancel) return;
                    d = items[i];
                    string full = dir + "\\" + d.Name;
                    if ((d.Attributes & ATTR_REPARSE) != 0) { Skip("LogLink", full); continue; }
                    if ((d.Attributes & ATTR_DIRECTORY) == 0) { DeleteFile(full, ref d, limit, simulate); continue; }
                    if (pattern != "*") continue;
                    Folder(full, limit, pattern, simulate);
                    if (!simulate && !Cancel && IsOld(ref d, limit)) DeleteEmptyFolder(full);
                }
            }
            finally { Scanner.CloseHandle(hold); }
        }

        void DeleteFile(string path, ref Scanner.FindData d, long limit, bool simulate)
        {
            if (!IsOld(ref d, limit)) return;
            long size = Scanner.OnDisk(path, ref d);
            bool readOnly = (d.Attributes & ATTR_READONLY) != 0;
            uint access = simulate ? READ_ATTRIBUTES : DELETE | READ_ATTRIBUTES | (readOnly ? WRITE_ATTRIBUTES : 0);
            uint attributes, links;
            // Share 0: a file that any program is using cannot be opened this way, so it is skipped.
            IntPtr h = OpenChecked(path, access, simulate ? SHARE_ALL : 0, out attributes, out links);
            if (h == Scanner.INVALID) return;
            bool ok = true;
            try
            {
                if (!simulate)
                {
                    if ((attributes & ATTR_READONLY) != 0)
                    {
                        // Another name of this same file may live in a system folder: leave its attributes alone.
                        if (links > 1) { Skip("LogReadOnly", path); return; }
                        BasicInfo basic = new BasicInfo(); basic.Attributes = 0x80;
                        SetFileInformationByHandle(h, 0, ref basic, Marshal.SizeOf(typeof(BasicInfo)));
                    }
                    int yes = 1;
                    ok = SetFileInformationByHandle(h, 4, ref yes, 1);
                }
            }
            finally { Scanner.CloseHandle(h); }
            if (!ok) { Skip("LogNoAccess", path); return; }
            if (links > 1) size = 0;   // the space is only freed with the last name
            Bytes += size; Files++;
            Write(simulate ? "LogWouldDelete" : "LogDeleted", size, path);
        }

        void DeleteEmptyFolder(string path)
        {
            // Windows refuses to delete a folder that still has something inside.
            IntPtr h = Scanner.CreateFileW(Scanner.Long(path), DELETE | READ_ATTRIBUTES, SHARE_ALL, IntPtr.Zero, 3, OPEN_FLAGS, IntPtr.Zero);
            if (h == Scanner.INVALID) return;
            try
            {
                Scanner.HandleInfo i;
                string real = RealPath(h);
                if (real == null || !Same(real, path) || !Scanner.GetFileInformationByHandle(h, out i) || (i.Attributes & ATTR_REPARSE) != 0) return;
                int yes = 1;
                SetFileInformationByHandle(h, 4, ref yes, 1);
            }
            finally { Scanner.CloseHandle(h); }
        }
    }

    // OneDrive files kept on this disk. It only looks at files that OneDrive itself reports as "in sync" and that
    // the user did not mark as "always keep on this device". Applying does the same as "attrib +u": OneDrive then
    // removes the local copy by itself. Nothing is deleted here or in the cloud.
    public class CloudCopies
    {
        const uint ATTR_DIRECTORY = 0x10, ATTR_REPARSE = 0x400, ATTR_PINNED = 0x80000, ATTR_UNPINNED = 0x100000;
        const uint KEEP = 0x1 | 0x2 | 0x4 | 0x20 | 0x2000;
        const uint STATE_PLACEHOLDER = 1, STATE_IN_SYNC = 8;

        public volatile bool Cancel;
        public long Bytes, Files, Skipped;
        public TextWriter Log;
        public Hashtable Words = new Hashtable();

        [DllImport("cldapi.dll")] static extern uint CfGetPlaceholderStateFromAttributeTag(uint attributes, uint tag);
        [DllImport("ntdll.dll")] static extern sbyte RtlSetThreadPlaceholderCompatibilityMode(sbyte mode);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool SetFileAttributesW(string path, uint attributes);

        public void Run(string folder, bool apply)
        {
            sbyte before = RtlSetThreadPlaceholderCompatibilityMode(2);   // show the real cloud state of the files
            try { Walk(folder.TrimEnd('\\'), apply); }
            finally { RtlSetThreadPlaceholderCompatibilityMode(before); }
        }

        void Walk(string dir, bool apply)
        {
            if (Cancel) return;
            Scanner.FindData d;
            IntPtr h = Scanner.FindFirstFileExW(Scanner.Long(dir + "\\*"), 1, out d, 0, IntPtr.Zero, 2);
            if (h == Scanner.INVALID) return;
            try
            {
                do
                {
                    if (Cancel) return;
                    if (d.Name == "." || d.Name == ".." || Scanner.IsLink(ref d)) continue;
                    string full = dir + "\\" + d.Name;
                    if ((d.Attributes & ATTR_DIRECTORY) != 0) { Walk(full, apply); continue; }
                    if ((d.Attributes & (Scanner.CLOUD_ONLY | ATTR_PINNED)) != 0 || (d.Attributes & ATTR_REPARSE) == 0) continue;
                    uint state = CfGetPlaceholderStateFromAttributeTag(d.Attributes, d.ReparseTag);
                    if (state == 0xFFFFFFFF || (state & STATE_PLACEHOLDER) == 0 || (state & STATE_IN_SYNC) == 0) continue;
                    long size = Scanner.OnDisk(full, ref d);
                    if (size == 0) continue;
                    if (apply && !SetFileAttributesW(Scanner.Long(full), (d.Attributes & KEEP) | ATTR_UNPINNED)) { Skipped++; continue; }
                    Bytes += size; Files++;
                    if (Log != null) Log.WriteLine(Words[apply ? "LogCloud" : "LogWouldCloud"] + "\t" + (size / 1024) + " KB\t" + full);
                } while (Scanner.FindNextFileW(h, out d));
            }
            finally { Scanner.FindClose(h); }
        }
    }
}
