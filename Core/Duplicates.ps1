#requires -Version 5.1
# 5.21.0: duplicate file finder (Glary Utilities, CCleaner and Wise have one). Only true copies count: same size, then
# the same quick fingerprint (first and last 64 KB), then the same full SHA-256. One copy of every group is always
# kept; the others go to the Recycle Bin only when you tick them and confirm. Skipped on purpose: Windows, Program
# Files and ProgramData (programs ship identical files on purpose), links/junctions, and files under 1 MB.

function Get-YumQuickFingerprint {
    param([string]$Path,[long]$Length)
    $fs=[IO.File]::Open($Path,'Open','Read','ReadWrite')
    try{
        $n=[int][math]::Min(65536,$Length); $buf=New-Object byte[] ($n*2)
        [void]$fs.Read($buf,0,$n)
        if($Length -gt $n){ [void]$fs.Seek(-$n,'End'); [void]$fs.Read($buf,$n,$n) }
        $sha=[Security.Cryptography.SHA256]::Create(); try{ return [BitConverter]::ToString($sha.ComputeHash($buf)) }finally{ $sha.Dispose() }
    }finally{ $fs.Dispose() }
}

function Find-YumDuplicateFiles {
    # Returns groups @{Size;Hash;Wasted;Files=@(@{Path;Name;Folder;Modified})} biggest waste first. $Shared (synchronized)
    # gets Phase / Files / Groups / Cancel for live progress.
    param([Parameter(Mandatory=$true)][string]$Path,[long]$MinBytes=1MB,$Shared)
    $skip=@($env:windir,$env:ProgramFiles,${env:ProgramFiles(x86)},$env:ProgramData) | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\').ToLowerInvariant() }
    $bySize=@{}; $count=0
    $stack=New-Object System.Collections.Generic.Stack[string]; $stack.Push($Path)
    if($Shared){ $Shared.Phase='Listing files' }
    while($stack.Count){
        if($Shared -and $Shared['Cancel']){ break }
        $d=$stack.Pop()
        $di=$null; try{ $di=[IO.DirectoryInfo]::new($d) }catch{ continue }
        try{
            foreach($sub in $di.EnumerateDirectories()){
                if($sub.Attributes -band [IO.FileAttributes]::ReparsePoint){ continue }
                if($skip -contains $sub.FullName.TrimEnd('\').ToLowerInvariant()){ continue }
                if($sub.Name -in '$Recycle.Bin','System Volume Information','node_modules','.git'){ continue }
                $stack.Push($sub.FullName)
            }
            foreach($f in $di.EnumerateFiles()){
                if($f.Length -lt $MinBytes -or ($f.Attributes -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::System))){ continue }
                $count++; $k=[long]$f.Length
                if(-not $bySize.ContainsKey($k)){ $bySize[$k]=New-Object System.Collections.Generic.List[object] }
                $bySize[$k].Add($f)
            }
        }catch{}
        if($Shared){ $Shared.Files=$count }
    }
    $cands=@($bySize.GetEnumerator() | Where-Object { $_.Value.Count -ge 2 })
    if($Shared){ $Shared.Phase='Comparing files'; $Shared.Total=$cands.Count; $Shared.Done=0 }
    $groups=New-Object System.Collections.Generic.List[object]
    foreach($c in $cands){
        if($Shared -and $Shared['Cancel']){ break }
        $byQuick=@{}
        foreach($f in $c.Value){ try{ $q=Get-YumQuickFingerprint -Path $f.FullName -Length $f.Length; if(-not $byQuick.ContainsKey($q)){ $byQuick[$q]=New-Object System.Collections.Generic.List[object] }; $byQuick[$q].Add($f) }catch{} }
        foreach($q in @($byQuick.Values | Where-Object { $_.Count -ge 2 })){
            $byFull=@{}
            foreach($f in $q){ try{ $h=(Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash; if(-not $byFull.ContainsKey($h)){ $byFull[$h]=New-Object System.Collections.Generic.List[object] }; $byFull[$h].Add($f) }catch{} }
            foreach($e in @($byFull.GetEnumerator() | Where-Object { $_.Value.Count -ge 2 })){
                # Keep the oldest copy by default (usually the original); newer ones are the copies.
                $files=@($e.Value | Sort-Object CreationTime | ForEach-Object { [pscustomobject]@{Path=$_.FullName;Name=$_.Name;Folder=$_.DirectoryName;Modified=$_.LastWriteTime.ToString('yyyy-MM-dd');Size=[long]$_.Length} })
                $groups.Add([pscustomobject]@{Size=[long]$c.Key;Hash=[string]$e.Key;Wasted=[long]$c.Key*($files.Count-1);Files=$files})
            }
        }
        if($Shared){ $Shared.Done=[int]$Shared.Done+1; $Shared.Groups=$groups.Count }
    }
    return @($groups | Sort-Object Wasted -Descending)
}

function ConvertTo-YumDuplicateRows {
    # Flat list for the screen: a header line per group, then each copy (all but the first ticked).
    param([object[]]$Groups)
    $rows=New-Object System.Collections.Generic.List[object]; $g=0
    foreach($grp in $Groups){
        $g++
        $i=0
        foreach($f in $grp.Files){
            $rows.Add([pscustomobject]@{Group=$g;Key=$f.Path;Path=$f.Path;Name=$f.Name;Folder=$f.Folder;Modified=$f.Modified;Size=$f.Size;SizeText=$(if($i -eq 0){'{0} × {1}' -f @($grp.Files).Count,(Format-YumBytes $f.Size)}else{''});Keep=($i -eq 0);Selected=($i -gt 0);Pickable=$true;Note=$(if($i -eq 0){'kept (oldest)'}else{'copy'})})
            $i++
        }
    }
    return $rows.ToArray()
}

function Remove-YumDuplicateCopies {
    # Ticked copies -> Recycle Bin. Refuses to remove every copy of a group. Returns @{Removed;Freed;Failed}.
    param([object[]]$Rows,[switch]$NoRecycleBin)   # -NoRecycleBin: tests only (temp files)
    Add-Type -AssemblyName Microsoft.VisualBasic
    $picked=@($Rows | Where-Object { [bool]$_.Selected })
    $removed=0; $freed=[long]0; $failed=@()
    foreach($grp in @($Rows | Group-Object Group)){
        $left=@($grp.Group | Where-Object { -not [bool]$_.Selected -and [IO.File]::Exists($_.Path) }).Count
        foreach($r in @($grp.Group | Where-Object { [bool]$_.Selected })){
            if($left -lt 1){ $failed+=('{0} (last copy - kept)' -f $r.Name); $left++; continue }
            try{ if($NoRecycleBin){ [IO.File]::Delete($r.Path) }else{ [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($r.Path,'OnlyErrorDialogs','SendToRecycleBin') }; $removed++; $freed+=[long]$r.Size }
            catch{ $failed+=('{0} ({1})' -f $r.Name,$_.Exception.Message) }
        }
    }
    return [pscustomobject]@{Removed=$removed;Freed=$freed;Failed=$failed}
}
