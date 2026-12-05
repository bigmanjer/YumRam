#requires -Version 5.1
# Copyright (C) 2026 BMJ Software
# YUMRAM is free software under the GNU GPL v3 or later (SPDX: GPL-3.0-or-later). See LICENSE. No warranty.
# 5.27.3 Disk space page (Core\DiskSpace.ps1 measures). User: "disk cleanup for more than one drive; I would like a
# better way to view files, like Windows Explorer; investigate TreeSize". Every drive as a card; one scan maps the
# whole drive in the background; the folder tree, the Explorer-style list and the extra views read that map, so
# clicking around is instant. The UI thread only draws (a timer polls the scan).

function New-YumDiskTreeItem {
    param($Node)
    $it=New-Object System.Windows.Controls.TreeViewItem
    $it.Tag=$Node
    $it.Header=(Get-YumDiskTreeHeader -Node $Node)
    if($Node.Folders -gt 0 -or @($Node.Kids()).Count -gt 0){ [void]$it.Items.Add('…') }
    return $it
}
function Get-YumDiskTreeHeader {
    param($Node)
    $name=if($null -eq $Node.Parent){ [string]$Node.Name }else{ [string]$Node.Name }
    return ('{0}  {1}   {2}' -f $(if($Node.Denied){'🔒'}else{'📁'}),$name,(Format-YumBytes ([int64]$Node.Bytes)))
}
function Expand-YumDiskTreeItem {
    # Fills a folder's sub-folders the first time it is opened (biggest first; the 300 biggest are plenty to browse).
    param($Item,[switch]$Force)
    if($null -eq $Item -or $null -eq $Item.Tag){ return }
    if(-not $Force -and -not ($Item.Items.Count -eq 1 -and $Item.Items[0] -is [string])){ return }
    $Item.Items.Clear()
    foreach($c in @($Item.Tag.Kids() | Sort-Object { -[int64]$_.Bytes } | Select-Object -First 300)){ [void]$Item.Items.Add((New-YumDiskTreeItem -Node $c)) }
}
function Update-YumDiskTreeHeaders {
    # While measuring: sizes in the visible tree grow; the top level is re-sorted so the biggest stay on top.
    param($Items,[int]$Depth=0)
    foreach($it in @($Items)){
        if($it -isnot [System.Windows.Controls.TreeViewItem] -or $null -eq $it.Tag){ continue }
        $h=Get-YumDiskTreeHeader -Node $it.Tag; if([string]$it.Header -ne $h){ $it.Header=$h }
        if($it.IsExpanded -and $Depth -lt 6){
            $kids=@($it.Tag.Kids()); $shown=@($it.Items | Where-Object { $_ -is [System.Windows.Controls.TreeViewItem] })
            if($shown.Count -lt [math]::Min(300,$kids.Count)){
                # New sub-folders were found: refill, keeping what was open.
                $open=@{}; foreach($s in $shown){ if($s.IsExpanded){ $open[[string]$s.Tag.Name]=$true } }
                Expand-YumDiskTreeItem -Item $it -Force
                foreach($s in @($it.Items)){ if($s -is [System.Windows.Controls.TreeViewItem] -and $open.ContainsKey([string]$s.Tag.Name)){ $s.IsExpanded=$true } }
            } else { Update-YumDiskTreeHeaders -Items $it.Items -Depth ($Depth+1) }
        }
    }
}

function Set-YumDiskSpaceFolder {
    param([hashtable]$State,$Node,[switch]$NoHistory)
    if($null -eq $Node){ return }
    if(-not $NoHistory -and $null -ne $State.Current -and -not [object]::ReferenceEquals($State.Current,$Node)){ $State.History.Push($State.Current) }
    $State.Current=$Node
    $State.Ui.Address.Text=[string]$Node.FullPath
    Update-YumDiskSpaceList -State $State
    $State.Ui.Back.IsEnabled=($State.History.Count -gt 0); $State.Ui.Up.IsEnabled=($null -ne $Node.Parent)
}
function Update-YumDiskSpaceList {
    param([hashtable]$State)
    $n=$State.Current; if($null -eq $n){ return }
    $keep=$null; try{ $keep=[string]$State.Ui.Items.SelectedItem.Path }catch{}
    $rows=@(Get-YumFolderListing -Node $n)
    $State.Ui.Items.ItemsSource=$rows
    if($keep){ $again=@($rows | Where-Object { $_.Path -eq $keep }) | Select-Object -First 1; if($again){ $State.Ui.Items.SelectedItem=$again } }
    $State.Ui.Details.Text=('{0}: {1} in {2:N0} files and {3:N0} folders{4}.' -f $n.FullPath,(Format-YumBytes ([int64]$n.Bytes)),[int64]$n.Files,[int64]$n.Folders,$(if($n.Denied){' - Windows did not let YUMRAM look inside'}else{''}))
}
function Update-YumDiskSpaceViews {
    param([hashtable]$State)
    $sc=$State.Scan; if($null -eq $sc){ return }
    $State.Ui.TopFiles.ItemsSource=@($sc.TopFiles() | Select-Object -First 200 | ForEach-Object { [pscustomobject]@{Name=$_.Name;Path=$_.Path;Folder=[IO.Path]::GetDirectoryName($_.Path);Bytes=[int64]$_.Bytes;SizeText=(Format-YumBytes ([int64]$_.Bytes));ModifiedText=$(if($_.Modified.Year -gt 1990){$_.Modified.ToString('yyyy-MM-dd')}else{''})} })
    $State.Ui.Types.ItemsSource=@(Get-YumTypeRows -Scan $sc)
    $State.Ui.Ages.ItemsSource=@(Get-YumAgeRows -Scan $sc)
}
function Update-YumDiskSpaceStatus {
    param([hashtable]$State)
    $sc=$State.Scan; if($null -eq $sc){ $State.Ui.Status.Text=''; return }
    $State.Ui.Status.Text=if(-not $sc.Finished){ 'Measuring… {0:N0} files, {1} so far' -f [int64]$sc.FilesSeen,(Format-YumBytes ([int64]$sc.Root.Bytes)) }
        elseif($sc.Cancel){ 'Stopped - {0} measured' -f (Format-YumBytes ([int64]$sc.Root.Bytes)) }
        else{ '{0} in {1:N0} files, measured in {2:N1} s{3}' -f (Format-YumBytes ([int64]$sc.Root.Bytes)),[int64]$sc.FilesSeen,$sc.Seconds,$(if([int64]$sc.DeniedCount -gt 0){' ({0} private places skipped{1})' -f $sc.DeniedCount,$(if(Test-YumIsElevated){''}else{' - run as administrator to include them'})}else{''}) }
    $State.Ui.Scan.Content=if($sc.Finished){'↻  Scan again'}else{'■  Stop'}
}

function Start-YumDiskSpaceScan {
    param([hashtable]$State,[string]$Path)
    if([string]::IsNullOrWhiteSpace($Path) -or -not [IO.Directory]::Exists($Path)){ $State.Ui.Details.Text=('That folder does not exist: {0}' -f $Path); return }
    try{ if($null -ne $State.Scan){ $State.Scan.Cancel=$true } }catch{}
    $sc=Start-YumDiskTreeScan -Path $Path
    $State.Scan=$sc; $State.History.Clear(); $State.Current=$null
    $State.Ui.Tree.Items.Clear()
    $rootItem=New-YumDiskTreeItem -Node $sc.Root; [void]$State.Ui.Tree.Items.Add($rootItem)
    Set-YumDiskSpaceFolder -State $State -Node $sc.Root -NoHistory
    try{ Update-YumConfigValue -Name DiskSpaceLastRoot -Value ([string]$sc.Root.Name) }catch{}
    if($null -eq $State.Timer){
        $t=New-Object System.Windows.Threading.DispatcherTimer; $t.Interval=[TimeSpan]::FromMilliseconds(700); $t.Tag=$State
        $t.Add_Tick({param($s,$e)
            $st=$s.Tag; $sc=$st.Scan
            try{
                if($null -eq $sc){ $s.Stop(); return }
                $done=[bool]$sc.Finished
                Update-YumDiskSpaceStatus -State $st
                $root=@($st.Ui.Tree.Items)[0]
                if($null -ne $root -and -not $root.IsExpanded -and @($sc.Root.Kids()).Count -gt 0){ $root.IsExpanded=$true }
                Update-YumDiskTreeHeaders -Items $st.Ui.Tree.Items
                if($null -ne $st.Current -and (-not $st.Current.Done -or $done)){ Update-YumDiskSpaceList -State $st }
                Update-YumDiskSpaceViews -State $st
                if($done){ $s.Stop(); if($null -ne $root){ Expand-YumDiskTreeItem -Item $root -Force; $root.IsExpanded=$true } }
            }catch{ try{ Write-YumLogException -Context 'Disk space refresh failed' -Exception $_.Exception }catch{}; $s.Stop() }
        })
        $State.Timer=$t
    }
    $State.Timer.Start()
    Update-YumDiskSpaceStatus -State $State
}

function Test-YumDiskSpaceProtected {
    # Things never moved to the Recycle Bin from here: Windows itself, drive roots, the main system folders, the
    # page / hibernation files, and your top-level personal folders (Desktop, Documents…) themselves.
    param([string]$Path)
    $p=([string]$Path).TrimEnd('\'); $low=$p.ToLowerInvariant()
    if($p.Length -le 3){ return 'a whole drive' }
    $win=([string]$env:windir).TrimEnd('\').ToLowerInvariant()
    if($low -eq $win -or $low.StartsWith($win+'\')){ return 'part of Windows' }
    if([IO.Path]::GetFileName($low) -in 'pagefile.sys','hiberfil.sys','swapfile.sys','dumpstack.log.tmp'){ return 'a file Windows needs' }
    $top=@($env:ProgramFiles,${env:ProgramFiles(x86)},$env:ProgramData,(Split-Path -Parent $env:USERPROFILE),$env:USERPROFILE,$env:APPDATA,$env:LOCALAPPDATA,(Join-Path $env:USERPROFILE 'AppData'),[Environment]::GetFolderPath('Desktop'),[Environment]::GetFolderPath('MyDocuments'),[Environment]::GetFolderPath('MyPictures'),[Environment]::GetFolderPath('MyVideos'),[Environment]::GetFolderPath('MyMusic'),(Join-Path $env:USERPROFILE 'Downloads'),(Join-Path $env:USERPROFILE 'OneDrive')) | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\').ToLowerInvariant() }
    if($top -contains $low){ return 'a main Windows or personal folder' }
    if([IO.Path]::GetFileName($low) -in '$recycle.bin','system volume information','recovery','boot','efi'){ return 'a system folder' }
    return ''
}

function Remove-YumDiskSpaceItems {
    param([hashtable]$State)
    $sel=@($State.Ui.Items.SelectedItems); if(-not $sel.Count){ $State.Ui.Details.Text='Select something in the list first.'; return }
    foreach($r in $sel){ $why=Test-YumDiskSpaceProtected -Path ([string]$r.Path); if($why){ $State.Ui.Details.Text=('{0} is {1} - YUMRAM never removes it from here.' -f $r.Name,$why); return } }
    $bytes=[int64](($sel | Measure-Object Bytes -Sum).Sum)
    $pf=@($sel | Where-Object { $p=([string]$_.Path).ToLowerInvariant(); @($env:ProgramFiles,${env:ProgramFiles(x86)}) | Where-Object { $_ -and $p.StartsWith($_.ToLowerInvariant()+'\') } }).Count
    $warn=if($pf){"`n`nThis is inside Program Files: to remove a program, use Uninstall programs instead - deleting its folder can leave it broken."}else{''}
    $ans=[System.Windows.MessageBox]::Show($script:Yum.Window,("Move {0} item{1} ({2}) to the Recycle Bin?`n`n{3}{4}`n`nYou can put them back from the Recycle Bin." -f $sel.Count,$(if($sel.Count -eq 1){''}else{'s'}),(Format-YumBytes $bytes),(($sel | Select-Object -First 10 | ForEach-Object { '• '+$_.Name }) -join "`n"),$warn),'YUMRAM - Disk space',[System.Windows.MessageBoxButton]::OKCancel,[System.Windows.MessageBoxImage]::Question)
    if($ans -ne [System.Windows.MessageBoxResult]::OK){ return }
    Add-Type -AssemblyName Microsoft.VisualBasic
    $ok=0; $bad=New-Object System.Collections.Generic.List[string]
    foreach($r in $sel){
        try{
            if([bool]$r.IsFolder){ [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory([string]$r.Path,[Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,[Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin) }
            else{ [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile([string]$r.Path,[Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,[Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin) }
            $ok++
            try{ if([bool]$r.IsFolder){ $State.Scan.Forget($State.Current,[int64]$r.Node.Bytes,[int64]$r.Node.Files,$r.Node) } else { $State.Scan.Forget($State.Current,[int64]$r.Bytes,1,$null) } }catch{}
        }catch{ [void]$bad.Add(('{0} ({1})' -f $r.Name,$_.Exception.Message)) }
    }
    Update-YumDiskSpaceList -State $State; Update-YumDiskTreeHeaders -Items $State.Ui.Tree.Items
    $State.Ui.Details.Text=('{0} moved to the Recycle Bin.{1}' -f $ok,$(if($bad.Count){' Not moved: '+($bad -join '; ')}else{''}))
    try{ Show-YumToast -Text ('{0} moved to the Recycle Bin' -f (Format-YumBytes $bytes)) }catch{}
}

function Open-YumDiskSpacePath {
    param([string]$Path,[switch]$Select)
    try{
        if($Select -or [IO.File]::Exists($Path)){ Start-Process explorer.exe -ArgumentList ('/select,"{0}"' -f $Path) }
        elseif([IO.Directory]::Exists($Path)){ Start-Process explorer.exe -ArgumentList ('"{0}"' -f $Path) }
    }catch{}
}

function Show-YumDiskSpace {
    try {
        Initialize-YumDiskTreeType
        [xml]$xaml=Read-YumXamlText -Path (Join-Path $script:Yum.Root 'UI\Xaml\DiskSpace.xaml')
        $window=[Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
        $ui=@{}
        foreach($n in 'PickFolder','Scan','Drives','Back','Up','OpenHere','Status','Address','Tree','Views','Items','MenuOpen','MenuShow','MenuCopy','MenuDelete','TopFiles','Types','Ages','Close','Details'){ $ui[$n]=$window.FindName($n); if($null -eq $ui[$n]){ throw "Disk space page control missing: $n" } }
        $state=@{Window=$window;Ui=$ui;Scan=$null;Current=$null;History=(New-Object System.Collections.Stack);Timer=$null}
        $window.Tag=$state
        foreach($c in 'PickFolder','Scan','Drives','Back','Up','OpenHere','Address','Tree','Items','MenuOpen','MenuShow','MenuCopy','MenuDelete','TopFiles','Close'){ $ui[$c].Tag=$state }
        $ui.Drives.ItemsSource=@(Get-YumDriveList)
        # Drive cards: one handler for all of them.
        $ui.Drives.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent,[System.Windows.RoutedEventHandler]{param($s,$e)
            try{ $b=$e.OriginalSource; if($b -is [System.Windows.Controls.Button] -and $b.Tag){ Start-YumDiskSpaceScan -State $s.Tag -Path ([string]$b.Tag) } }catch{ Write-YumLogException -Context 'Disk space drive scan failed' -Exception $_.Exception } })
        $ui.Scan.Add_Click({param($s,$e) $st=$s.Tag; try{ if($null -ne $st.Scan -and -not $st.Scan.Finished){ $st.Scan.Cancel=$true } else { Start-YumDiskSpaceScan -State $st -Path $(if($null -ne $st.Scan){[string]$st.Scan.Root.Name}else{$env:SystemDrive+'\'}) } }catch{} })
        $ui.PickFolder.Add_Click({param($s,$e) try{
            Add-Type -AssemblyName System.Windows.Forms
            $d=New-Object System.Windows.Forms.FolderBrowserDialog; $d.Description='Pick a folder to map'; $d.ShowNewFolderButton=$false
            if($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK -and $d.SelectedPath){ Start-YumDiskSpaceScan -State $s.Tag -Path $d.SelectedPath } }catch{} })
        $ui.Back.Add_Click({param($s,$e) $st=$s.Tag; if($st.History.Count -gt 0){ Set-YumDiskSpaceFolder -State $st -Node ($st.History.Pop()) -NoHistory } })
        $ui.Up.Add_Click({param($s,$e) $st=$s.Tag; if($null -ne $st.Current -and $null -ne $st.Current.Parent){ Set-YumDiskSpaceFolder -State $st -Node $st.Current.Parent } })
        $ui.OpenHere.Add_Click({param($s,$e) $st=$s.Tag; if($null -ne $st.Current){ Open-YumDiskSpacePath -Path ([string]$st.Current.FullPath) } })
        $ui.Address.Add_KeyDown({param($s,$e)
            if($e.Key -ne [System.Windows.Input.Key]::Return){ return }
            $st=$s.Tag; $p=([string]$s.Text).Trim().Trim('"'); if(-not $p){ return }
            $n=$null; if($null -ne $st.Scan){ $n=$st.Scan.Find($p) }
            if($null -ne $n){ Set-YumDiskSpaceFolder -State $st -Node $n } elseif([IO.Directory]::Exists($p)){ Start-YumDiskSpaceScan -State $st -Path $p } else { $st.Ui.Details.Text=('That folder does not exist: {0}' -f $p) } })
        $ui.Tree.AddHandler([System.Windows.Controls.TreeViewItem]::ExpandedEvent,[System.Windows.RoutedEventHandler]{param($s,$e) try{ Expand-YumDiskTreeItem -Item $e.OriginalSource }catch{} })
        $ui.Tree.Add_SelectedItemChanged({param($s,$e) try{ $it=$s.SelectedItem; if($it -is [System.Windows.Controls.TreeViewItem] -and $null -ne $it.Tag){ Set-YumDiskSpaceFolder -State $s.Tag -Node $it.Tag } }catch{} })
        $ui.Items.Add_MouseDoubleClick({param($s,$e) try{ $it=$s.SelectedItem; if($null -eq $it){ return }; if([bool]$it.IsFolder){ Set-YumDiskSpaceFolder -State $s.Tag -Node $it.Node } else { Open-YumDiskSpacePath -Path ([string]$it.Path) -Select } }catch{} })
        $ui.Items.Add_KeyDown({param($s,$e) try{ $st=$s.Tag
            if($e.Key -eq [System.Windows.Input.Key]::Delete){ Remove-YumDiskSpaceItems -State $st }
            elseif($e.Key -eq [System.Windows.Input.Key]::Back -and $null -ne $st.Current -and $null -ne $st.Current.Parent){ Set-YumDiskSpaceFolder -State $st -Node $st.Current.Parent }
            elseif($e.Key -eq [System.Windows.Input.Key]::Return){ $it=$s.SelectedItem; if($null -ne $it -and [bool]$it.IsFolder){ Set-YumDiskSpaceFolder -State $st -Node $it.Node } } }catch{} })
        $ui.MenuOpen.Add_Click({param($s,$e) try{ $st=$s.Tag; $it=$st.Ui.Items.SelectedItem; if($null -eq $it){ return }; if([bool]$it.IsFolder){ Set-YumDiskSpaceFolder -State $st -Node $it.Node } else { Start-Process -FilePath ([string]$it.Path) } }catch{ $s.Tag.Ui.Details.Text=$_.Exception.Message } })
        $ui.MenuShow.Add_Click({param($s,$e) $it=$s.Tag.Ui.Items.SelectedItem; if($null -ne $it){ Open-YumDiskSpacePath -Path ([string]$it.Path) -Select } })
        $ui.MenuCopy.Add_Click({param($s,$e) try{ $p=@($s.Tag.Ui.Items.SelectedItems | ForEach-Object { [string]$_.Path }) -join "`r`n"; if($p){ [System.Windows.Clipboard]::SetText($p); Show-YumToast -Text 'Path copied' } }catch{} })
        $ui.MenuDelete.Add_Click({param($s,$e) try{ Remove-YumDiskSpaceItems -State $s.Tag }catch{ $s.Tag.Ui.Details.Text=$_.Exception.Message } })
        $ui.TopFiles.Add_MouseDoubleClick({param($s,$e) $it=$s.SelectedItem; if($null -ne $it){ Open-YumDiskSpacePath -Path ([string]$it.Path) -Select } })
        $ui.Close.Add_Click({param($s,$e) $s.Tag.Window.Close() })
        $window.Add_Closed({param($s,$e) try{ $st=$s.Tag; if($null -ne $st.Scan){ $st.Scan.Cancel=$true }; if($null -ne $st.Timer){ $st.Timer.Stop() } }catch{} })
        # Start with the drive mapped last time (or Windows' drive).
        $start=[string]$script:Yum.Config['DiskSpaceLastRoot']; if(-not $start -or -not [IO.Directory]::Exists($start)){ $start=$env:SystemDrive+'\' }
        Start-YumDiskSpaceScan -State $state -Path $start
        if(-not (Enter-YumPage -Key 'DiskSpace' -Window $window -Persistent)){
            $window.Owner=$script:Yum.Window
            [void]$window.ShowDialog()
        }
    } catch { Write-YumLogException -Context 'Disk space page failed' -Exception $_.Exception; Show-YumMessage -Message ("Disk space could not be opened.`n`n{0}" -f $_.Exception.Message) -Title 'YUMRAM - Disk space' -Buttons 'OK' -Icon 'Error' }
}
