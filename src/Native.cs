// Free Space Tool - disk measuring engine.
// READ-ONLY: this file never deletes, moves or changes anything on the disk.
// Must stay compatible with C# 5 (the compiler used by Windows PowerShell 5.1).
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;

namespace FreeSpace
{
    // A folder (or a big file) in the measured tree.
    public class Node
    {
        public string Name;
        public string FullPath;
        public long Size;
        public bool IsFile;
        public long SmallFiles;             // total of the files too small to be listed one by one
        public List<Node> Children = new List<Node>();

        public Node Find(string path)
        {
            if (path == null || FullPath == null) return null;
            string mine = FullPath.TrimEnd('\\');
            string wanted = path.TrimEnd('\\');
            if (string.Equals(mine, wanted, StringComparison.OrdinalIgnoreCase)) return this;
            if (!wanted.StartsWith(mine + "\\", StringComparison.OrdinalIgnoreCase)) return null;
            foreach (Node c in Children)
            {
                Node r = c.IsFile ? null : c.Find(wanted);
                if (r != null) return r;
            }
            return null;
        }
    }

    public class Measure
    {
        public long Size;
        public long Count;
    }

    public class Scanner
    {
        const uint ATTR_DIRECTORY = 0x10, ATTR_SPARSE = 0x200, ATTR_REPARSE = 0x400, ATTR_COMPRESSED = 0x800,
                   ATTR_OFFLINE = 0x1000, ATTR_RECALL_OPEN = 0x40000, ATTR_RECALL_DATA = 0x400000;
        internal const uint CLOUD_ONLY = ATTR_OFFLINE | ATTR_RECALL_OPEN | ATTR_RECALL_DATA;
        const uint NAME_SURROGATE = 0x20000000;   // junctions, mount points and symbolic links
        const long LISTED_FILE = 20L * 1024 * 1024;

        public volatile bool Cancel;
        public volatile string Current = "";
        public long LargeFileMin = 500L * 1024 * 1024;
        public List<Node> LargeFiles = new List<Node>();
        long files, bytes, denied;

        public long Files { get { return Interlocked.Read(ref files); } }
        public long Bytes { get { return Interlocked.Read(ref bytes); } }
        public long Denied { get { return Interlocked.Read(ref denied); } }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        internal struct FindData
        {
            public uint Attributes;
            public uint CreationLow, CreationHigh, AccessLow, AccessHigh, WriteLow, WriteHigh;
            public uint SizeHigh, SizeLow;
            public uint ReparseTag, Reserved1;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string ShortName;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct HandleInfo
        {
            public uint Attributes;
            public uint CreationLow, CreationHigh, AccessLow, AccessHigh, WriteLow, WriteHigh;
            public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        internal static extern IntPtr FindFirstFileExW(string path, int level, out FindData data, int op, IntPtr filter, int flags);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        internal static extern bool FindNextFileW(IntPtr h, out FindData data);
        [DllImport("kernel32.dll")] internal static extern bool FindClose(IntPtr h);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        internal static extern uint GetCompressedFileSizeW(string path, out uint high);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        internal static extern IntPtr CreateFileW(string path, uint access, uint share, IntPtr sec, uint mode, uint flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool GetFileInformationByHandle(IntPtr h, out HandleInfo info);
        [DllImport("kernel32.dll")] internal static extern bool CloseHandle(IntPtr h);
        internal static readonly IntPtr INVALID = new IntPtr(-1);

        internal static string Long(string path)
        {
            return path.StartsWith("\\\\") ? path : "\\\\?\\" + path;
        }

        static string Join(string dir, string name)
        {
            return dir.EndsWith("\\") ? dir + name : dir + "\\" + name;
        }

        internal static bool IsLink(ref FindData d)
        {
            return (d.Attributes & ATTR_REPARSE) != 0 && (d.ReparseTag & NAME_SURROGATE) != 0;
        }

        // Space the file really takes on the disk (cloud-only and compressed files take less than their size).
        internal static long OnDisk(string full, ref FindData d)
        {
            long size = ((long)d.SizeHigh << 32) | d.SizeLow;
            if ((d.Attributes & (CLOUD_ONLY | ATTR_COMPRESSED | ATTR_SPARSE)) != 0)
            {
                uint high;
                uint low = GetCompressedFileSizeW(Long(full), out high);
                if (low == 0xFFFFFFFF && Marshal.GetLastWin32Error() != 0)
                    return (d.Attributes & CLOUD_ONLY) != 0 ? 0 : size;
                return ((long)high << 32) | low;
            }
            return size < 700 ? 0 : (size + 4095) / 4096 * 4096;
        }

        // Files in WinSxS that are also visible in other Windows folders must not be counted twice.
        static bool IsShared(string full)
        {
            IntPtr h = CreateFileW(Long(full), 0, 7, IntPtr.Zero, 3, 0x02200000, IntPtr.Zero);
            if (h == INVALID) return false;
            try { HandleInfo i; return GetFileInformationByHandle(h, out i) && i.Links > 1; }
            finally { CloseHandle(h); }
        }

        // Entries of the drive root: folders come back empty, files come back with their size.
        public Node ListRoot(string root)
        {
            Node node = new Node(); node.Name = root; node.FullPath = root;
            FindData d;
            IntPtr h = FindFirstFileExW(Long(Join(root, "*")), 1, out d, 0, IntPtr.Zero, 2);
            if (h == INVALID) throw new Win32Exception(Marshal.GetLastWin32Error());
            try
            {
                do
                {
                    if (d.Name == "." || d.Name == ".." || IsLink(ref d)) continue;
                    Node c = new Node(); c.Name = d.Name; c.FullPath = Join(root, d.Name);
                    c.IsFile = (d.Attributes & ATTR_DIRECTORY) == 0;
                    if (c.IsFile) c.Size = OnDisk(c.FullPath, ref d);
                    node.Children.Add(c);
                } while (FindNextFileW(h, out d));
            }
            finally { FindClose(h); }
            return node;
        }

        public Node[] ScanMany(string[] paths)
        {
            Node[] result = new Node[paths.Length];
            ParallelOptions opt = new ParallelOptions(); opt.MaxDegreeOfParallelism = 4;
            Parallel.For(0, paths.Length, opt, delegate(int i) { result[i] = Scan(paths[i]); });
            return result;
        }

        public Node Scan(string path)
        {
            string full = path.TrimEnd('\\');
            return Walk(full, full.Substring(full.LastIndexOf('\\') + 1), false);
        }

        Node Walk(string dir, string name, bool sxs)
        {
            Node node = new Node(); node.Name = name; node.FullPath = dir;
            if (Cancel) return node;
            Current = dir;
            if (!sxs && dir.EndsWith("\\Windows\\WinSxS", StringComparison.OrdinalIgnoreCase)) sxs = true;
            FindData d;
            IntPtr h = FindFirstFileExW(Long(Join(dir, "*")), 1, out d, 0, IntPtr.Zero, 2);
            if (h == INVALID) { Interlocked.Increment(ref denied); return node; }
            try
            {
                do
                {
                    if (Cancel) break;
                    if (d.Name == "." || d.Name == ".." || IsLink(ref d)) continue;
                    string full = Join(dir, d.Name);
                    if ((d.Attributes & ATTR_DIRECTORY) != 0)
                    {
                        Node c = Walk(full, d.Name, sxs);
                        node.Size += c.Size;
                        node.Children.Add(c);
                        continue;
                    }
                    long size = OnDisk(full, ref d);
                    if (sxs && size > 0 && IsShared(full)) size = 0;
                    Interlocked.Increment(ref files);
                    Interlocked.Add(ref bytes, size);
                    node.Size += size;
                    if (size >= LISTED_FILE)
                    {
                        Node f = new Node(); f.Name = d.Name; f.FullPath = full; f.Size = size; f.IsFile = true;
                        node.Children.Add(f);
                        if (size >= LargeFileMin) lock (LargeFiles) LargeFiles.Add(f);
                    }
                    else node.SmallFiles += size;
                } while (FindNextFileW(h, out d));
            }
            finally { FindClose(h); }
            node.Children.Sort(delegate(Node a, Node b) { return b.Size.CompareTo(a.Size); });
            return node;
        }

        // Measures one cleanup location. Never enters links of any kind.
        // minDays: only files created AND changed more than this many days ago. pattern: "*" or e.g. "thumbcache_*.db".
        public Measure MeasurePath(string path, int minDays, string pattern)
        {
            Measure m = new Measure();
            long limit = minDays > 0 ? DateTime.UtcNow.AddDays(-minDays).ToFileTimeUtc() : long.MaxValue;
            string full = path.TrimEnd('\\');
            int cut = full.LastIndexOf('\\');
            FindData d;
            IntPtr h = FindFirstFileExW(Long(full), 1, out d, 0, IntPtr.Zero, 0);
            if (h == INVALID) return m;
            FindClose(h);
            if ((d.Attributes & ATTR_REPARSE) != 0) return m;
            if ((d.Attributes & ATTR_DIRECTORY) == 0) AddFile(m, full.Substring(0, cut), ref d, limit);
            else Collect(m, full, limit, pattern);
            return m;
        }

        void AddFile(Measure m, string dir, ref FindData d, long limit)
        {
            long written = ((long)d.WriteHigh << 32) | d.WriteLow;
            long created = ((long)d.CreationHigh << 32) | d.CreationLow;
            if (Math.Max(written, created) > limit) return;
            m.Size += OnDisk(Join(dir, d.Name), ref d);
            m.Count++;
        }

        void Collect(Measure m, string dir, long limit, string pattern)
        {
            if (Cancel) return;
            bool all = pattern == "*";
            FindData d;
            IntPtr h = FindFirstFileExW(Long(Join(dir, pattern)), 1, out d, 0, IntPtr.Zero, 2);
            if (h == INVALID) return;
            try
            {
                do
                {
                    if (d.Name == "." || d.Name == ".." || (d.Attributes & ATTR_REPARSE) != 0) continue;
                    if ((d.Attributes & ATTR_DIRECTORY) != 0) { if (all) Collect(m, Join(dir, d.Name), limit, pattern); }
                    else AddFile(m, dir, ref d, limit);
                } while (FindNextFileW(h, out d));
            }
            finally { FindClose(h); }
        }
    }

    // One line on the screen.
    public class Row : INotifyPropertyChanged
    {
        public event PropertyChangedEventHandler PropertyChanged;
        string sizeText; bool isChecked; bool canCheck = true;

        public string Id { get; set; }
        public string Title { get; set; }
        public string Hint { get; set; }
        public string Path { get; set; }
        public string Action { get; set; }
        public string Fill { get; set; }
        public string Rest { get; set; }
        public bool CanOpen { get; set; }
        public object Tag { get; set; }
        public long Size { get; set; }
        public string SizeText { get { return sizeText; } set { sizeText = value; Changed("SizeText"); } }
        public bool IsChecked { get { return isChecked; } set { isChecked = value; Changed("IsChecked"); } }
        public bool CanCheck { get { return canCheck; } set { canCheck = value; Changed("CanCheck"); } }

        public Row() { Fill = "0*"; Rest = "1*"; Hint = ""; }

        public void SetBar(long max)
        {
            double part = max > 0 ? Math.Min(1.0, Math.Max(0.006, (double)Size / max)) : 0;
            Fill = part.ToString("0.####", CultureInfo.InvariantCulture) + "*";
            Rest = (1 - part).ToString("0.####", CultureInfo.InvariantCulture) + "*";
        }

        void Changed(string name)
        {
            PropertyChangedEventHandler h = PropertyChanged;
            if (h != null) h(this, new PropertyChangedEventArgs(name));
        }
    }
}
