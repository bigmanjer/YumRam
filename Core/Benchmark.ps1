#requires -Version 5.1
# Copyright (C) 2026 BMJ Software
# YUMRAM is free software under the GNU GPL v3 or later (SPDX: GPL-3.0-or-later). See LICENSE. No warranty.
# 5.24.0 (user: "should show RAM latency, same with CPU and GPU"; "incorporate OCCT"). A short, read-only speed and
# latency test like AIDA64's cache & memory latency: a random pointer chase through buffers of growing size gives the
# time one dependent read takes from the CPU's L1, L2 and L3 caches and from RAM. RAM type, speed and channels come from
# Windows; the graphics card's PCIe link from nvidia-smi when there is an NVIDIA card. OCCT (free for personal use,
# not open source, so not bundled) is found or offered for real stress tests.
if(-not (Get-Command Add-YumCompiledType -ErrorAction SilentlyContinue)){ . (Join-Path $PSScriptRoot 'TypeCache.ps1') }

function Initialize-YumLatencyType {
    if('YumLatencyBench' -as [type]){ return }
    Add-YumCompiledType -TypeName 'YumLatencyBench' -Source @'
using System; using System.Diagnostics; using System.Threading;
public static class YumLatencyBench {
    // Nanoseconds per dependent read over a buffer of 'bytes': cache lines visited in a random cycle, so the
    // prefetcher cannot guess the next address. Best of 'rounds' runs (least disturbed by other programs).
    public static double ChaseNs(int bytes, int reads, int rounds) {
        const int line = 64; int ints = Math.Max(2, bytes / 4); int step = line / 4; int n = Math.Max(2, ints / step);
        int[] buf = new int[n * step];
        int[] order = new int[n]; for (int i = 0; i < n; i++) order[i] = i;
        var rnd = new Random(12345); for (int i = n - 1; i > 0; i--) { int j = rnd.Next(i + 1); int t = order[i]; order[i] = order[j]; order[j] = t; }
        for (int i = 0; i < n; i++) buf[order[i] * step] = order[(i + 1) % n] * step;
        int p = 0; for (int i = 0; i < n; i++) p = buf[p];   // warm up: page in and fill the caches
        double best = double.MaxValue; var sw = new Stopwatch();
        Thread.CurrentThread.Priority = ThreadPriority.AboveNormal;
        try {
            for (int r = 0; r < rounds; r++) {
                sw.Restart();
                for (int i = 0; i < reads; i += 8) { p = buf[p]; p = buf[p]; p = buf[p]; p = buf[p]; p = buf[p]; p = buf[p]; p = buf[p]; p = buf[p]; }
                sw.Stop();
                double ns = sw.Elapsed.TotalMilliseconds * 1e6 / reads; if (ns < best) best = ns;
            }
        } finally { Thread.CurrentThread.Priority = ThreadPriority.Normal; }
        if (p == -1) Console.Write("");   // keep the chain alive for the optimizer
        return best;
    }
}
'@
}

function Get-YumMemoryInfo {
    # RAM modules from Windows: type, rated / running speed, size and how many channels are filled.
    $mods=@(); try{ $mods=@(Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop) }catch{}
    $typeName=@{20='DDR';21='DDR2';24='DDR3';26='DDR4';34='DDR5';35='LPDDR5';30='LPDDR4';29='LPDDR3'}
    $t=''; foreach($m in $mods){ try{ $k=[int]$m.SMBIOSMemoryType; if($typeName.ContainsKey($k)){ $t=$typeName[$k]; break } }catch{} }
    $rated=0; $running=0; $gb=0
    foreach($m in $mods){ try{ $rated=[math]::Max($rated,[int]$m.Speed) }catch{}; try{ if([int]$m.ConfiguredClockSpeed -gt 0){ $running=if($running){[math]::Min($running,[int]$m.ConfiguredClockSpeed)}else{[int]$m.ConfiguredClockSpeed} } }catch{}; try{ $gb+=[double]$m.Capacity/1GB }catch{} }
    $parts=@($mods | ForEach-Object { ([string]$_.PartNumber).Trim() } | Where-Object { $_ } | Select-Object -Unique)
    $sizes=@($mods | ForEach-Object { [math]::Round([double]$_.Capacity/1GB) })
    return [pscustomobject]@{Type=$t;Modules=$mods.Count;Sizes=$sizes;TotalGB=[math]::Round($gb);RatedMTs=$rated;RunningMTs=$running;Parts=$parts;Maker=@($mods | ForEach-Object { ([string]$_.Manufacturer).Trim() } | Where-Object { $_ } | Select-Object -Unique)}
}

function Get-YumJedecCas {
    # Standard CAS latency for a speed grade (what modules run without XMP / EXPO). 0 when unknown.
    param([string]$Type,[int]$MTs)
    $ddr4=@{1600=11;1866=13;2133=15;2400=17;2666=19;2933=21;3200=22}
    $ddr5=@{4800=40;5200=42;5600=46;6000=48;6400=52}
    if($Type -match 'DDR4' -and $ddr4.ContainsKey($MTs)){ return $ddr4[$MTs] }
    if($Type -match 'DDR5' -and $ddr5.ContainsKey($MTs)){ return $ddr5[$MTs] }
    return 0
}

function Get-YumGpuLinkInfo {
    # NVIDIA cards: the PCIe link now and at most, and memory clock (nvidia-smi ships with the driver).
    $smi=@("$env:windir\System32\nvidia-smi.exe","$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe") | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if(-not $smi){ return @() }
    try{
        $out=@(& $smi '--query-gpu=name,pcie.link.gen.current,pcie.link.gen.max,pcie.link.width.current,pcie.link.width.max,clocks.max.memory,memory.total' '--format=csv,noheader,nounits' 2>$null)
        return @($out | Where-Object { $_ -match ',' } | ForEach-Object { $c=@($_ -split '\s*,\s*'); [pscustomobject]@{Name=$c[0];GenNow=[int]$c[1];GenMax=[int]$c[2];WidthNow=[int]$c[3];WidthMax=[int]$c[4];MemMHz=[int]$c[5];MemMB=[int]$c[6]} })
    }catch{ return @() }
}

function Find-YumOcct {
    # OCCT's program file, if it is installed (winget / installer / portable in Downloads).
    $c=@(); foreach($b in @("$env:ProgramFiles\OCCT","${env:ProgramFiles(x86)}\OCCT","$env:LOCALAPPDATA\Programs\OCCT","$env:LOCALAPPDATA\Microsoft\WinGet\Links")){ if($b -and (Test-Path -LiteralPath $b)){ $c+=@(Get-ChildItem -LiteralPath $b -Filter 'OCCT*.exe' -File -ErrorAction SilentlyContinue) } }
    try{ $c+=@(Get-ChildItem -Path "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\OCBase.OCCT*" -Filter 'OCCT*.exe' -File -Recurse -ErrorAction SilentlyContinue) }catch{}
    try{ $c+=@(Get-ChildItem -LiteralPath (Join-Path $env:USERPROFILE 'Downloads') -Filter 'OCCT*.exe' -File -ErrorAction SilentlyContinue) }catch{}
    $f=$c | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if($f){ return $f.FullName }; return ''
}

function Get-YumSpeedReport {
    # ~6-10 s. Returns health-style rows: @{Name;Text;Advice;State;StateText;Area;Page;ActionText;Count}.
    param($Progress=$null)
    $rows=@()
    $step={ param([string]$s) if($null -ne $Progress){ $Progress.Step=$s; $Progress.Done=[int]$Progress.Done+1 } }
    if($null -ne $Progress){ $Progress.Total=6 }
    Initialize-YumLatencyType
    & $step 'CPU caches'
    $cpu=$null; try{ $cpu=Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1 }catch{}
    $l1=[YumLatencyBench]::ChaseNs(16KB,20000000,3)
    $l2=[YumLatencyBench]::ChaseNs(192KB,20000000,3)
    $l3=[YumLatencyBench]::ChaseNs(1MB,10000000,3)   # bigger than L2 (512 KB-2 MB), inside L3
    & $step 'RAM'
    $ram=[YumLatencyBench]::ChaseNs(256MB,4000000,3)
    $mem=Get-YumMemoryInfo
    & $step 'graphics card'
    $gpus=@(Get-YumGpuLinkInfo)
    & $step 'OCCT'
    $occt=Find-YumOcct
    $f1={ param([double]$v) if($v -lt 10){ '{0:N1} ns' -f $v }else{ '{0:N0} ns' -f $v } }

    # RAM
    $memName=('{0}{1}' -f $(if($mem.Type){$mem.Type+'-'}else{'RAM '}),$(if($mem.RunningMTs){$mem.RunningMTs}else{$mem.RatedMTs}))
    $chan=if($mem.Modules -ge 2){'dual channel'}elseif($mem.Modules -eq 1){'single channel'}else{''}
    # Fully random reads over 256 MB include the address look-ups (TLB) a game also pays: higher than AIDA64's figure.
    $memState=if($ram -le 120){'Good'}elseif($ram -le 165){'Info'}else{'Warning'}
    $cl=Get-YumJedecCas -Type $mem.Type -MTs $(if($mem.RunningMTs){$mem.RunningMTs}else{$mem.RatedMTs})
    $memAdv=@()
    if($mem.Modules -eq 1){ $memAdv+='Only one memory stick is fitted, so the RAM runs in single channel - half the bandwidth. A second, identical stick doubles it (most noticeable in games and with integrated graphics).' }
    if($mem.RatedMTs -and $mem.RunningMTs -and $mem.RunningMTs -lt $mem.RatedMTs){ $memAdv+=('The sticks are rated {0} MT/s but run at {1}. On a desktop, turn on XMP / EXPO in the BIOS to use the rated speed.' -f $mem.RatedMTs,$mem.RunningMTs) }
    if($cl){ $memAdv+=('At {0} MT/s the standard (JEDEC) timing is CL{1} = {2:N1} ns per read command; XMP/EXPO kits can be faster.' -f $(if($mem.RunningMTs){$mem.RunningMTs}else{$mem.RatedMTs}),$cl,(2000.0*$cl/$(if($mem.RunningMTs){$mem.RunningMTs}else{$mem.RatedMTs}))) }
    $memAdv+='Measured with fully random reads - the worst case, including Windows'' address look-ups - so it is higher than the figure AIDA64 shows. Typical here: 90-120 ns fast desktops, 110-150 ns laptops. Lower is better; the number moves a little between runs and rises while other programs are busy.'
    $rows+=[pscustomobject]@{Name=('RAM latency: {0}' -f (& $f1 $ram));Text=('{0}{5}  •  {1}  •  {2} GB{3}{4}' -f $memName,$(if($chan){$chan}else{'—'}),$mem.TotalGB,$(if(@($mem.Sizes).Count -gt 1){' ({0})' -f ((@($mem.Sizes) | ForEach-Object { "$_ GB" }) -join ' + ')}else{''}),$(if(@($mem.Parts).Count){'  •  '+(@($mem.Parts) -join ', ')}else{''}),$(if($cl){' CL{0}' -f $cl}else{''}));Advice=($memAdv -join ' ');State=$(if($mem.Modules -eq 1 -and $memState -eq 'Good'){'Info'}else{$memState});StateText=$(if($memState -eq 'Good'){'Fast'}elseif($memState -eq 'Info'){'Normal'}else{'Slow'});Area='Speed';Page='';ActionText='';Count=0}

    # CPU caches
    $cpuName=if($cpu){([string]$cpu.Name).Trim()}else{'CPU'}
    $rows+=[pscustomobject]@{Name=('CPU cache latency: L1 {0} • L2 {1} • L3 {2}' -f (& $f1 $l1),(& $f1 $l2),(& $f1 $l3));Text=('{0}{1}' -f $cpuName,$(if($cpu){'  •  {0} cores / {1} threads' -f $cpu.NumberOfCores,$cpu.NumberOfLogicalProcessors}else{''}));Advice='How long the processor waits for data from its own fast memories: L1 (tiny, ~1 ns), L2 (~3-5 ns) and L3 (~10-15 ns), compared with RAM above. If these are much higher than usual, the CPU is probably held back by power saving or heat - plug in the charger and check What''s running for busy programs.';State='Good';StateText='Measured';Area='Speed';Page='';ActionText='';Count=0}

    # Graphics card link
    foreach($g in $gpus){
        $narrow=($g.WidthMax -gt 0 -and $g.WidthNow -gt 0 -and $g.WidthNow -lt $g.WidthMax)
        $adv='The PCIe link is the road between the graphics card and the rest of the PC. Windows slows it down when the card is idle to save power (lower "gen" now is normal); under load it should reach its maximum.'
        if($narrow){ $adv+=(' It is running at x{0} of x{1} lanes now. Many laptops wire the graphics card with fewer lanes on purpose; on a desktop, check the card sits in the top full-length slot.' -f $g.WidthNow,$g.WidthMax) }
        $rows+=[pscustomobject]@{Name=('Graphics link: PCIe {0}.0 x{1} (now gen {2} x{3})' -f $g.GenMax,$g.WidthMax,$g.GenNow,$g.WidthNow);Text=('{0}  •  {1:N0} GB video memory  •  memory {2:N0} MHz' -f $g.Name,($g.MemMB/1024),$g.MemMHz);Advice=$adv;State='Good';StateText='Measured';Area='Speed';Page='';ActionText='';Count=0}
    }

    # Stress test (OCCT)
    if($occt){
        $rows+=[pscustomobject]@{Name='Stress test: OCCT is installed';Text=$occt;Advice='OCCT tests CPU, RAM, graphics card and power supply under full load and finds errors and overheating that normal use hides - the tool overclockers use to check a PC is stable. Close your work first; watch the temperatures.';State='Info';StateText='Ready';Area='Speed';Page=('run:'+$occt);ActionText='Open OCCT ›';Count=0}
    } else {
        $rows+=[pscustomobject]@{Name='Stress test: get OCCT (free)';Text='Checks CPU, RAM, graphics card and power supply under full load';Advice='OCCT is free for personal use (not open source, so YUMRAM does not include it). It finds errors and overheating that normal use hides - useful after a RAM upgrade, an overclock, or random crashes. The button installs it with winget from the official source.';State='Info';StateText='Optional';Area='Speed';Page='winget:OCBase.OCCT.Personal';ActionText='Install OCCT ›';Count=0}
    }
    & $step 'done'
    return [pscustomobject]@{Items=$rows;Checked=(Get-Date);RamNs=$ram;L1=$l1;L2=$l2;L3=$l3;Memory=$mem;Gpus=$gpus;Occt=$occt}
}
