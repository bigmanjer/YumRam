#requires -Version 5.1
# Copyright (C) 2026 BMJ Software
# YUMRAM is free software under the GNU GPL v3 or later (SPDX: GPL-3.0-or-later). See LICENSE. No warranty.
# 5.27.3 Disk space (user: "disk cleanup for more than one drive; a better way to view files, like Windows Explorer;
# investigate TreeSize"). A TreeSize / WizTree-style map of any drive or folder:
#  - one fast scan (Windows' FindFirstFileEx with large fetches, no .NET file objects) builds the whole folder tree in
#    memory; sizes grow live while it runs, so the biggest folders show up at once;
#  - browsing afterwards is instant: a folder tree with sizes, an Explorer-style list (folders and files mixed, biggest
#    first, share bars), the biggest files of the whole drive, kinds of files and how old the data is;
#  - junctions and symbolic links are never followed (no double counting, no loops); files that live only in OneDrive
#    (not on this disk) count as 0 bytes, like Explorer's "size on disk";
#  - nothing is ever deleted by the scan. Deleting from the list goes to the Recycle Bin, after asking.
if(-not (Get-Command Add-YumCompiledType -ErrorAction SilentlyContinue)){ . (Join-Path $PSScriptRoot 'TypeCache.ps1') }

function Initialize-YumDiskTreeType {
    if('YumDiskTree' -as [type]){ return }
    Add-YumCompiledType -TypeName 'YumDiskTree' -Source @'
using System; using System.IO; using System.Collections.Generic; using System.Runtime.InteropServices; using System.Threading;
public static class YumDiskTree {
    public sealed class Node {
        public string Name; public Node Parent; public long Bytes; public long Files; public long Folders; public long LooseBytes; public long LooseFiles;
        public long NewestTicks; public bool Done; public bool Denied;
        public readonly List<Node> Children = new List<Node>();
        public string FullPath { get { if (Parent == null) return Name; string p = Parent.FullPath; return p.EndsWith("\\") ? p + Name : p + "\\" + Name; } }
        public DateTime Newest { get { return NewestTicks > 0 ? new DateTime(NewestTicks) : DateTime.MinValue; } }
        public Node[] Kids() { lock (Children) { return Children.ToArray(); } }
    }
    public sealed class FileHit { public string Path; public string Name; public long Bytes; public DateTime Modified; }
    public sealed class Scan {
        public Node Root; public volatile bool Cancel; public volatile bool Finished; public long FilesSeen; public long FoldersSeen; public long DeniedCount;
        public volatile string Current = ""; public DateTime Started; public double Seconds; public string Error = "";
        internal readonly Dictionary<string, long[]> types = new Dictionary<string, long[]>(StringComparer.OrdinalIgnoreCase);
        public readonly long[] AgeBytes = new long[6]; public readonly long[] AgeFiles = new long[6];
        internal readonly List<FileHit> top = new List<FileHit>(); internal long topMin = 0; public int TopMax = 500;
        public FileHit[] TopFiles() { FileHit[] a; lock (top) { a = top.ToArray(); } Array.Sort(a, (x, y) => y.Bytes.CompareTo(x.Bytes)); return a; }
        public string[] TypeNames() { lock (types) { var l = new List<string>(types.Keys); return l.ToArray(); } }
        public long[] TypeTotals(string kind) { lock (types) { long[] v; return types.TryGetValue(kind, out v) ? new long[] { v[0], v[1] } : new long[] { 0, 0 }; } }
        // The node for a folder inside the scanned root (null when outside it or not reached yet).
        public Node Find(string path) {
            if (Root == null || string.IsNullOrEmpty(path)) return null;
            string root = Root.Name.TrimEnd('\\'), p = path.TrimEnd('\\');
            if (string.Equals(p, root, StringComparison.OrdinalIgnoreCase)) return Root;
            if (!p.StartsWith(root + "\\", StringComparison.OrdinalIgnoreCase)) return null;
            Node n = Root;
            foreach (var part in p.Substring(root.Length + 1).Split('\\')) {
                Node next = null; foreach (var c in n.Kids()) if (string.Equals(c.Name, part, StringComparison.OrdinalIgnoreCase)) { next = c; break; }
                if (next == null) return null; n = next;
            }
            return n;
        }
        // After something was moved to the Recycle Bin: take it out of the totals.
        public void Forget(Node folder, long bytes, long files, Node removedChild) {
            for (var a = folder; a != null; a = a.Parent) { Interlocked.Add(ref a.Bytes, -bytes); Interlocked.Add(ref a.Files, -files); }
            if (removedChild != null) { lock (folder.Children) folder.Children.Remove(removedChild); }
            else { Interlocked.Add(ref folder.LooseBytes, -bytes); Interlocked.Add(ref folder.LooseFiles, -files); }
        }
    }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct FindData { public uint Attr; public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Written; public uint SizeHigh, SizeLow, R0, R1;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string Alt; }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr FindFirstFileExW(string name, int level, out FindData data, int op, IntPtr filter, int flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool FindNextFileW(IntPtr h, out FindData data);
    [DllImport("kernel32.dll")] static extern bool FindClose(IntPtr h);
    static readonly IntPtr Invalid = new IntPtr(-1);
    static long Ticks(System.Runtime.InteropServices.ComTypes.FILETIME f) { long ft = ((long)f.dwHighDateTime << 32) | (uint)f.dwLowDateTime; if (ft <= 0 || ft > 2650467743999999999L) return 0; try { return DateTime.FromFileTime(ft).Ticks; } catch { return 0; } }
    static string Long(string p) { if (p.StartsWith("\\\\?\\")) return p; if (p.StartsWith("\\\\")) return "\\\\?\\UNC\\" + p.Substring(2); return "\\\\?\\" + p; }
    static readonly Dictionary<string, string> Kinds = BuildKinds();
    static Dictionary<string, string> BuildKinds() {
        var k = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        Action<string, string> add = (kind, exts) => { foreach (var e in exts.Split(' ')) if (e.Length > 0) k["." + e] = kind; };
        add("Videos", "mp4 mkv avi mov wmv webm m4v mpg mpeg ts m2ts flv 3gp");
        add("Pictures", "jpg jpeg png gif bmp webp heic heif tif tiff raw cr2 cr3 nef arw dng psd svg ico");
        add("Music & audio", "mp3 flac wav m4a aac ogg opus wma aiff");
        add("Documents", "pdf doc docx xls xlsx ppt pptx odt ods odp rtf txt csv md epub one pst ost");
        add("Archives & downloads", "zip rar 7z tar gz bz2 xz cab");
        add("Installers & disk images", "msi msix msixbundle appx iso img vhd vhdx vmdk wim esd");
        add("Programs", "exe dll sys ocx drv mui");
        add("Game data", "pak vpk bsa ba2 ucas utoc bundle assets resource bank wem forge pck rpf big dat arc");
        add("Code & developer", "cs ps1 js ts py java class jar obj pdb lib ilk node map json xml yml yaml h cpp c go rs");
        return k;
    }
    public static string KindOf(string name) { int i = name.LastIndexOf('.'); string kind; return (i >= 0 && Kinds.TryGetValue(name.Substring(i), out kind)) ? kind : "Other"; }
    // Several threads read folders at the same time (an SSD answers much faster that way); each folder is read by
    // exactly one thread. Sizes are added to every parent as files are found, so totals grow live.
    public static Scan Start(string root) { return Start(root, Math.Max(2, Math.Min(6, Environment.ProcessorCount))); }
    public static Scan Start(string root, int threads) {
        var s = new Scan { Started = DateTime.Now };
        s.Root = new Node { Name = root.Length == 2 && root[1] == ':' ? root + "\\" : root };
        var boss = new Thread(() => {
            try {
                var work = new Stack<Node>(); var gate = new object(); int active = 0; work.Push(s.Root);
                ThreadStart loop = () => {
                    while (true) {
                        Node n;
                        lock (gate) {
                            while (work.Count == 0 && active > 0 && !s.Cancel) Monitor.Wait(gate);
                            if (work.Count == 0 || s.Cancel) { Monitor.PulseAll(gate); return; }
                            n = work.Pop(); active++;
                        }
                        List<Node> subs = null; try { subs = Visit(s, n, n.FullPath); } catch { }
                        lock (gate) { active--; if (subs != null) foreach (var c in subs) work.Push(c); Monitor.PulseAll(gate); }
                    }
                };
                var ts = new List<Thread>();
                for (int i = 0; i < Math.Max(1, threads); i++) { var w = new Thread(loop); w.IsBackground = true; w.Priority = ThreadPriority.BelowNormal; w.Start(); ts.Add(w); }
                foreach (var w in ts) w.Join();
                // Biggest first everywhere, and mark what was read completely.
                var all = new Stack<Node>(); all.Push(s.Root);
                while (all.Count > 0) { var n = all.Pop(); lock (n.Children) { n.Children.Sort((x, y) => y.Bytes.CompareTo(x.Bytes)); foreach (var c in n.Children) all.Push(c); } if (!n.Denied) n.Done = !s.Cancel; }
            } catch (Exception e) { s.Error = e.Message; }
            s.Seconds = (DateTime.Now - s.Started).TotalSeconds; s.Current = ""; s.Finished = true;
        });
        boss.IsBackground = true; boss.Start();
        return s;
    }
    static List<Node> Visit(Scan s, Node n, string path) {
        s.Current = path;
        FindData fd; IntPtr h = FindFirstFileExW(Long(path) + (path.EndsWith("\\") ? "*" : "\\*"), 1, out fd, 0, IntPtr.Zero, 2);
        if (h == Invalid) { n.Denied = true; Interlocked.Increment(ref s.DeniedCount); return null; }
        var subs = new List<Node>(); long nowTicks = DateTime.Now.Ticks;
        try {
            do {
                string name = fd.Name; if (name == "." || name == "..") continue;
                if ((fd.Attr & 0x10) != 0) { if ((fd.Attr & 0x400) == 0) subs.Add(new Node { Name = name, Parent = n }); continue; }
                long len = ((long)fd.SizeHigh << 32) | fd.SizeLow;
                if ((fd.Attr & 0x400000) != 0 || (fd.Attr & 0x1000) != 0) len = 0;   // online-only (OneDrive) / offline: not on this disk
                long mt = Ticks(fd.Written);
                n.LooseBytes += len; n.LooseFiles++;
                for (var a = n; a != null; a = a.Parent) { Interlocked.Add(ref a.Bytes, len); Interlocked.Increment(ref a.Files); if (mt > a.NewestTicks) a.NewestTicks = mt; }
                Interlocked.Increment(ref s.FilesSeen);
                string kind = KindOf(name);
                lock (s.types) { long[] v; if (!s.types.TryGetValue(kind, out v)) { v = new long[2]; s.types[kind] = v; } v[0] += len; v[1]++; }
                double days = (nowTicks - mt) / (double)TimeSpan.TicksPerDay; int b = days < 30 ? 0 : days < 182 ? 1 : days < 365 ? 2 : days < 730 ? 3 : days < 1826 ? 4 : 5;
                Interlocked.Add(ref s.AgeBytes[b], len); Interlocked.Increment(ref s.AgeFiles[b]);
                if (len > s.topMin || s.top.Count < s.TopMax) {
                    lock (s.top) {
                        s.top.Add(new FileHit { Path = (path.EndsWith("\\") ? path : path + "\\") + name, Name = name, Bytes = len, Modified = new DateTime(mt) });
                        if (s.top.Count > s.TopMax * 2) { s.top.Sort((x, y) => y.Bytes.CompareTo(x.Bytes)); s.top.RemoveRange(s.TopMax, s.top.Count - s.TopMax); s.topMin = s.top[s.top.Count - 1].Bytes; }
                    }
                }
            } while (FindNextFileW(h, out fd));
        } finally { FindClose(h); }
        lock (n.Children) n.Children.AddRange(subs);
        for (var a = n; a != null; a = a.Parent) Interlocked.Add(ref a.Folders, subs.Count);
        Interlocked.Add(ref s.FoldersSeen, subs.Count);
        return subs;
    }
}
'@
}

function Get-YumDriveList {
    # Every drive with a disk in it: letter, name, size, free space, how full (fixed and USB drives; network drives too
    # when they answer). Windows' own drive is marked.
    $sys=([string]$env:SystemDrive).TrimEnd('\').ToUpperInvariant()
    $out=New-Object System.Collections.Generic.List[object]
    foreach($d in [IO.DriveInfo]::GetDrives()){
        try{
            if(-not $d.IsReady -or $d.DriveType -notin 'Fixed','Removable','Network'){ continue }
            $letter=$d.Name.TrimEnd('\').ToUpperInvariant(); $total=[double]$d.TotalSize; if($total -le 0){ continue }
            $free=[double]$d.AvailableFreeSpace; $pct=[math]::Round(100*(1-$free/$total),0)
            $label=[string]$d.VolumeLabel; if(-not $label){ $label=switch([string]$d.DriveType){'Removable'{'USB drive'};'Network'{'Network drive'};default{'Local disk'}} }
            [void]$out.Add([pscustomobject]@{Letter=$letter;Root=$d.Name;Label=$label;Kind=[string]$d.DriveType;Total=$total;Free=$free;UsedPct=$pct;IsSystem=($letter -eq $sys)
                Title=('{0}  {1}{2}' -f $letter,$label,$(if($letter -eq $sys){' (Windows)'}else{''}));Line=('{0} free of {1}' -f (Format-YumBytes $free),(Format-YumBytes $total))})
        }catch{}
    }
    return $out.ToArray()
}

function Start-YumDiskTreeScan {
    param([Parameter(Mandatory=$true)][string]$Path)
    Initialize-YumDiskTreeType
    return [YumDiskTree]::Start($Path)
}

function Get-YumFolderListing {
    # One folder, Explorer-style: its folders (sizes from the scan) and its files (read now), biggest first.
    param($Node,[int]$MaxFiles=3000)
    $rows=New-Object System.Collections.Generic.List[object]
    if($null -eq $Node){ return $rows.ToArray() }
    $path=$Node.FullPath; $total=[math]::Max([double]1,[double]$Node.Bytes)
    foreach($c in $Node.Kids()){
        [void]$rows.Add([pscustomobject]@{Name=$c.Name;Path=$c.FullPath;IsFolder=$true;Node=$c;Bytes=[int64]$c.Bytes;Icon='📁'
            Kind=$(if($c.Denied){'Folder (no access)'}else{'Folder'});Files=[int64]$c.Files;Modified=$c.Newest})
    }
    $n=0
    try{
        foreach($f in [IO.Directory]::EnumerateFiles($path)){
            try{ $fi=New-Object IO.FileInfo($f); $len=if(($fi.Attributes -band 0x400000) -ne 0 -or ($fi.Attributes -band [IO.FileAttributes]::Offline) -ne 0){[int64]0}else{[int64]$fi.Length}
                [void]$rows.Add([pscustomobject]@{Name=$fi.Name;Path=$fi.FullName;IsFolder=$false;Node=$null;Bytes=$len;Icon=(Get-YumFileIcon -Name $fi.Name);Kind=([YumDiskTree]::KindOf($fi.Name));Files=[int64]1;Modified=$fi.LastWriteTime}) }catch{}
            if(++$n -ge $MaxFiles){ break }
        }
    }catch{}
    foreach($r in $rows){
        $r | Add-Member -NotePropertyName SizeText -NotePropertyValue (Format-YumBytes $r.Bytes) -Force
        $r | Add-Member -NotePropertyName Share -NotePropertyValue ([math]::Round(100*[double]$r.Bytes/$total,1)) -Force
        $r | Add-Member -NotePropertyName ShareText -NotePropertyValue $(if($r.Bytes -gt 0){'{0:N1}%' -f (100*[double]$r.Bytes/$total)}else{''}) -Force
        $r | Add-Member -NotePropertyName FilesText -NotePropertyValue $(if($r.IsFolder){'{0:N0}' -f $r.Files}else{''}) -Force
        $r | Add-Member -NotePropertyName ModifiedText -NotePropertyValue $(if($r.Modified -gt [datetime]'1990-01-01'){([datetime]$r.Modified).ToString('yyyy-MM-dd HH:mm')}else{''}) -Force
    }
    return @($rows | Sort-Object @{Expression={[int64]$_.Bytes};Descending=$true},Name)
}

function Get-YumFileIcon {
    param([string]$Name)
    switch([YumDiskTree]::KindOf($Name)){ 'Videos'{'🎬'};'Pictures'{'🖼'};'Music & audio'{'🎵'};'Documents'{'📄'};'Archives & downloads'{'🗜'};'Installers & disk images'{'💿'};'Programs'{'⚙'};'Game data'{'🎮'};'Code & developer'{'🧩'};default{'📄'} }
}

function Get-YumAgeRows {
    # TreeSize's "age of files": how much of the scanned data was last changed when.
    param($Scan)
    $names=@('Less than a month','1 - 6 months','6 - 12 months','1 - 2 years','2 - 5 years','More than 5 years')
    $sum=[double]0; for($i=0;$i -lt 6;$i++){ $sum+=[double]$Scan.AgeBytes[$i] }; $sum=[math]::Max([double]1,$sum)
    for($i=0;$i -lt 6;$i++){ [pscustomobject]@{Name=$names[$i];Bytes=[int64]$Scan.AgeBytes[$i];SizeText=(Format-YumBytes ([int64]$Scan.AgeBytes[$i]));FilesText=('{0:N0} files' -f [int64]$Scan.AgeFiles[$i]);Share=[math]::Round(100*[double]$Scan.AgeBytes[$i]/$sum,1);ShareText=('{0:N0}%' -f (100*[double]$Scan.AgeBytes[$i]/$sum))} }
}

function Get-YumTypeRows {
    param($Scan)
    $pairs=@(foreach($k in $Scan.TypeNames()){ $v=$Scan.TypeTotals($k); ,@($k,[int64]$v[0],[int64]$v[1]) })
    $sum=[double]0; foreach($p in $pairs){ $sum+=[double]$p[1] }; $sum=[math]::Max([double]1,$sum)
    @($pairs | Sort-Object { -[int64]$_[1] } | ForEach-Object { [pscustomobject]@{Name=$_[0];Bytes=$_[1];SizeText=(Format-YumBytes $_[1]);FilesText=('{0:N0} files' -f $_[2]);Share=[math]::Round(100*[double]$_[1]/$sum,1);ShareText=('{0:N0}%' -f (100*[double]$_[1]/$sum))} })
}
