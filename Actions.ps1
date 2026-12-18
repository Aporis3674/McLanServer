param($Bridge,$taskName,$targetDir,$flavor)
$ErrorActionPreference='Stop'
function Push-Line([string]$text) {
    $text=($text -replace '\x1b\[[\d;]*m','').Trim()
    if (!$text) { return }
    if ($text.Length -gt 1200) { $text=$text.Substring(0,1200)+'...' }
    $Bridge.lines=@(($Bridge.lines+@($text)) | Select-Object -Last 60)
}
function Request-Input($kind,$label,$value='',$choices=@(),$selected=0) {
    if ($Bridge.cancel) { throw 'Cancelled' }
    $Bridge.answer=$null
    $Bridge.prompt=@{kind=$kind;label="$label";value="$value";items=@($choices);cards=$script:cards;selected=$selected;id=[guid]::NewGuid().ToString('N')}
    $script:cards=$null
    while ($null -eq $Bridge.answer) {
        if ($Bridge.cancel) { throw 'Cancelled' }
        Start-Sleep -Milliseconds 80
    }
    $Bridge.prompt=$null
    $response=$Bridge.answer
    $Bridge.answer=$null
    if ($Bridge.cancel) { throw 'Cancelled' }
    return $response
}
try {
    . (Join-Path $PSScriptRoot 'start-MinecraftServer.ps1') -LibraryOnly
    . (Join-Path $PSScriptRoot 'Studio.ps1')
    function Write-Host {
        param([Parameter(Position=0,ValueFromRemainingArguments=$true)]$Object,[switch]$NoNewline,$ForegroundColor,$BackgroundColor,$Separator=' ')
        Push-Line ($Object -join $Separator)
    }
    function Write-Warning($Message) { Push-Line "Warning: $Message" }
    function Read-Host($Prompt='Continue',[switch]$AsSecureString) {
        $type=if ($AsSecureString) { 'secret' } elseif ($Prompt -match '^(Press Enter|Enter$|Add your mods|  Click Download)') { 'ack' } else { 'text' }
        $v=Request-Input $type $Prompt
        if ($AsSecureString) {
            if (!$v) { return [Security.SecureString]::new() }
            return ConvertTo-SecureString -String $v -AsPlainText -Force
        }
        return [string]$v
    }
    function Ask($prompt,$default) {
        $kind=if ($prompt -match '(?i)\((y/n|yes/no)\)') { 'confirm' } else { 'text' }
        $v=[string](Request-Input $kind $prompt $default)
        if ([string]::IsNullOrWhiteSpace($v)) { return $default }
        return $v.Trim()
    }
    function Menu($title,$items,$start=0) {
        if($title -match '^(Mods for |Plugins for |Data packs for |Search filters)'){$Bridge.art=$null}
        $opts=@($items | ForEach-Object { "$_" -replace '\x1b\[[\d;]*m','' })
        $idx=[int](Request-Input 'menu' ($title -replace '\x1b\[[\d;]*m','') '' $opts $start)
        if ($idx -lt 0 -or $idx -ge $opts.Count) {return -1}
        return $idx
    }
    function Get-DashboardSettings($defRam) {
        $v=Request-Input 'settings' 'Configure server' $defRam
        if (!$v.accept -or [int]$v.ram -notin 1..64 -or [int]$v.port -lt 1 -or [int]$v.port -gt 65535 -or [int]$v.maxp -lt 1 -or [int]$v.maxp -gt 1000 -or $v.motd -match '[\r\n]') {throw 'Invalid settings or EULA not accepted.'}
        return @{ram=[int]$v.ram;port=[int]$v.port;maxp=[int]$v.maxp;motd=[string]$v.motd;online=if ($v.online) {'true'} else {'false'}}
    }
    function Test-Interactive { return $false }
    function Toast($title,$text) { Push-Line "$title - $text" }
    function Show-Bar($got,$total) {}
    function Write-Err($Message) { Push-Line "Error: $Message"; Write-Log ERROR "$Message"; $Bridge.issue="$Message" }
    $dir=$targetDir
    if ($dir) { $cfg=Get-Cfg $dir; $kind=Get-ServerKind $cfg }
    switch ($taskName) {
        'new' {
            switch ($flavor) {
                'paper' { New-PluginServer }
                'datapack' { New-DatapackServer }
                'modpack' { New-ModpackServer }
                {$_ -in 'forge','neoforge','fabric','vanilla'} { New-McServer $flavor }
                default { throw 'Unsupported server type' }
            }
        }
        'preferences' {Open-Preferences}
        'cache' {Show-CacheMenu}
        'library' {Start-Process $ServersDir}
        'folder' {Start-Process $dir}
        'play' {Start-McServer $dir}
        'importserver' {Import-ExistingServer}
        'mods' { Guard-World $dir; if ($kind -eq 'plugins') { Add-Plugins $dir $cfg.mc; Apply-ResourcePack $dir } elseif ($kind -eq 'mods') { Add-Mods $dir $cfg.mc $cfg.loader } else { Add-Datapacks $dir $cfg.mc;$null=Apply-ResourcePack $dir } }
        'installed' {Show-InstalledMenu $dir $kind}
        'verify' {Test-ModFolder $dir -Full; Push-Line 'Validation complete.'}
        'conflicts' {Resolve-Conflicts $dir}
        'settings' {Guard-World $dir;Edit-ServerSettings $dir}
        'packupdates' {Update-Packs}
        'togglepack' {
           if(!$cfg.pack){throw 'Not a pack.'}
           Update-ServerJson $dir @{packDisabled=(!$cfg.packDisabled)}
           Push-Line 'Launch preference updated.'
        }
        'worlds' {Open-WM $dir}
        'recovery' {Open-Recovery $dir}
        'files' {Open-Files $dir}
        'import' {Guard-World $dir; $script:PackCandidates=@(); Import-FromPath $dir $cfg}
        'offline' {Player-Archive $dir}
        'workshop' {Open-Workshop $dir $cfg $kind}
        'extensions' {
            $idx=Menu 'Performance tools' @('Install / update LanDesk for Paper 1.20.4+','Enable sampling profiler','Disable sampling profiler','Back')
            if($idx -eq 0){
                if($cfg.loader -ne 'paper'){throw 'LanDesk requires Paper 1.20.4 or compatible.'}
                $source=Join-Path $PSScriptRoot 'LanDesk.jar'
                if((Get-FileHash $source).Hash -ne '8fa3b2fe190af13a308e9848455f1c78a9c46f9f84581dec4c1e02d5ee73f684'){throw 'Plugin checksum invalid.'}
                $dest=Safe-Child (Ensure-Sub $dir plugins) 'LanDesk.jar'
                if((Ask 'Install LanDesk into plugins? (yes/no)' 'no') -match '^(y|yes)$'){
                 Guard-World $dir
                 if(Test-Path -LiteralPath $dest){[IO.File]::Move($dest,$dest+'.'+[guid]::NewGuid()+'.bak')}
                 [IO.File]::Copy($source,$dest);Push-Line 'Installed. Start Paper to load the bridge.'
                }
            }
            if($idx -in 1,2){Update-ServerJson $dir @{sample=($idx -eq 1)};Push-Line 'Profiler preference saved.'}
        }
        'care' {Open-Care $dir}
        'tools' {Open-ServerTools $dir}
        'backup' {Show-BackupMenu $dir}
        'more' {Show-ServerMenu $dir}
        default {throw 'Unknown action'}
    }
} catch {
    if (!$Bridge.cancel) { $Bridge.issue=$_.Exception.Message; Push-Line "Error: $_" }
} finally {
    $Bridge.prompt=$null
    $Bridge.running=$false
}
