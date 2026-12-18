#requires -Version 5.1
# Minecraft Java LAN Server Launcher v2.4.1
# Dual support: PowerShell 5.1 (Windows PowerShell) and 7+ (Core)
# Complete rebuild: all Phase 1-8 fixes integrated.
#   - Bug fixes (Forge installer, Download leak, Ctrl+C, client-mod, restore rollback)
#   - Disk cache (SHA1 dedup + API TTL) - don't re-download from scratch
#   - Client-side mod filtering (Modrinth + CurseForge, pre and post)
#   - Crash auto-diagnosis with fix suggestions
#   - Interactive import (mods / resource packs / configs only)
#   - Terminal config editor (values only, structure preserved)

[CmdletBinding()]
param(
    [switch]$LibraryOnly,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$DroppedPaths
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -AssemblyName System.IO.Compression

# ================================================================ PATHS
$Root = $PSScriptRoot
if (-not $Root) { $Root = Split-Path -Parent $MyInvocation.MyCommand.Path }
function Get-WritableBase([string]$preferred) {
    $candidates = @($preferred, $env:TEMP, 'C:\McLanServer')
    foreach ($c in $candidates) {
        if (-not $c) { continue }
        try {
            New-Item -ItemType Directory -Force $c -ErrorAction Stop | Out-Null
            $probe = Join-Path $c '.write-probe'
            [IO.File]::WriteAllText($probe, 'ok')
            Remove-Item $probe -Force
            return $c
        } catch { continue }
    }
    throw 'No writable directory found for launcher data.'
}

$Base = $Root
if ($Root -match '[^\x00-\x7F]') {
    $Base = Get-WritableBase (Join-Path $env:LOCALAPPDATA 'McLanServer')
    if ($Base -match '[^\x00-\x7F]') { $Base = Get-WritableBase (Join-Path $env:SystemDrive 'McLanServer') }
    Write-Host "Note: non-English path detected. Data stored in: $Base" -ForegroundColor Yellow
}

$ServersDir = Join-Path $Base 'servers'
$RuntimeDir = Join-Path $Base 'runtime'
$TmpDir     = Join-Path $Base 'tmp'
$CacheDir   = Join-Path $Base 'cache'
$CacheFiles = Join-Path $CacheDir 'files'
$CacheApi   = Join-Path $CacheDir 'api'
$CfKeyFile  = Join-Path $Base 'curseforge-api-key.txt'
$LogFile    = Join-Path $Base 'launcher.log'

try {
    New-Item -ItemType Directory -Force $ServersDir, $TmpDir, $CacheFiles, $CacheApi -ErrorAction Stop | Out-Null
} catch {
    $alt = Get-WritableBase (Join-Path $env:TEMP 'McLanServer')
    Write-Host "  [!] Base not writable, using: $alt" -ForegroundColor Yellow
    $Base = $alt
    $ServersDir = Join-Path $Base 'servers'; $RuntimeDir = Join-Path $Base 'runtime'
    $TmpDir = Join-Path $Base 'tmp'; $CacheDir = Join-Path $Base 'cache'
    $CacheFiles = Join-Path $CacheDir 'files'; $CacheApi = Join-Path $CacheDir 'api'
    $CfKeyFile = Join-Path $Base 'curseforge-api-key.txt'; $LogFile = Join-Path $Base 'launcher.log'
    New-Item -ItemType Directory -Force $ServersDir, $TmpDir, $CacheFiles, $CacheApi | Out-Null
}

# Clean stale temp files (>24h)
Get-ChildItem $TmpDir -Recurse -Force -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddHours(-24) } |
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

# ================================================================ CONSTANTS
$UA = 'mc-lan-launcher/2.4.1'
$MR = 'https://api.modrinth.com/v2'
$CF = 'https://api.curseforge.com/v1'
$SPIGET = 'https://api.spiget.org/v2'
$HANGAR = 'https://hangar.papermc.io/api/v1'
$PAPER3 = 'https://fill.papermc.io/v3/projects/paper'
$PAPER2 = 'https://api.papermc.io/v2/projects/paper'
$VT = 'https://vanillatweaks.net'
$PMC = 'https://www.planetminecraft.com'
$PmcUA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/124.0 Safari/537.36'
$PluginLoadersJson = '["paper","spigot","bukkit","purpur","folia"]'

$script:CfKey = $null
$script:CfKeyValid = $null
$script:Java  = $null
$script:PackCandidates = @()
$script:LastExit = -1

$SCRIPT_VERSION = '2.4.1'
$IsPS7 = $PSVersionTable.PSVersion.Major -ge 7
$Config = @{
    LogMaxBytes       = 5MB
    LogKeepDays       = 30
    CacheFilesMaxAge  = 60
    CacheApiMaxAge    = 7
    JavaCacheHours    = 24
    CfKeyTtlMinutes   = 10
    InstallerTimeout  = 300000
    ServerPort        = 25565
    PropsFile          = 'server.properties'
    EulaFile           = 'eula.txt'
    ServerJar          = 'server.jar'
    ModsDir            = 'mods'
    PluginsDir         = 'plugins'
    ConfigDir          = 'config'
    HttpTimeoutSeconds = 120
    ApiTimeoutSec      = 30
    PollIntervalMs     = 250

    PackPortRange     = @(8123, 8124, 8125, 8126, 8127)
    BackupKeepAuto    = 10
    BackupKeepLabeled = 5
    HashBatchSize     = 200
    DownloadRetries   = 3
    ParallelDownloads = 4
    CfKeyPlaintext    = $false
}
$script:filterMc=$script:filterLoader=$script:filterSide=$true
$script:order='relevance'
$script:prefs=Join-Path $Base 'launcher-settings.json'
$script:options=[pscustomobject]@{cacheMB=2048;proxy=''}
if (Test-Path $prefs) {
    try { $script:options=Get-Content $prefs -Encoding UTF8 -Raw | ConvertFrom-Json } catch { Write-Warning 'Cannot load settings' }
}
foreach ($key in 'filterMc','filterLoader','filterSide','order') {
    if ($null -ne $options.$key) { Set-Variable -Scope Script -Name $key -Value $options.$key }
}
function Save-Preferences { Write-Utf8NoBom $prefs ($options | ConvertTo-Json) }
function Hide-Private([string]$line) {
    foreach ($value in @($script:CfKey,$Base,$Root,$env:USERPROFILE,$env:USERNAME)) {
        if ($value -and $value.Length -gt 2) {
            $line=$line.Replace($value,'[hidden]').Replace($value.Replace('\','\\'),'[hidden]')
        }
    }
    return ($line -replace '(?i)(https?://[^?\s"]+)\?[^"\s]*','$1?[hidden]' -replace '(?i)[a-z]:[\\/]+users[\\/]+[^\\/"\s]+','[user]' -replace '\b(?:\d{1,3}\.){3}\d{1,3}\b','[ip]')
}
function Limit-Cache {
    $left=[long]$options.cacheMB*1MB
    foreach ($item in Get-ChildItem -LiteralPath $CacheFiles,$CacheApi -Recurse -File -EA SilentlyContinue | Sort-Object LastWriteTime -Descending) {
        if ($item.Length -le $left) { $left-=$item.Length }
        else { Remove-Item -LiteralPath $item.FullName -Force -EA SilentlyContinue }
    }
}
function Open-Preferences {
    while ($true) {
    $choice=Menu 'Preferences' @('Search filters and sorting',"Cache MB: $($options.cacheMB)",'HTTP proxy','Network tests','Back')
        switch ($choice) {
            0 { Edit-Filters }
            1 { $mb=Ask 'MB (64-102400)' $options.cacheMB; if ($mb -match '^\d{2,6}$' -and [int]$mb -ge 64 -and [int]$mb -le 102400) { $options.cacheMB=[int]$mb; Limit-Cache } }
            2 {
                $addr=Ask 'http://host:port (blank resets, restart launcher)' ''
                if ($addr -and ($addr -notmatch '^http://[a-z0-9.-]+:\d+$' -or !($addr -as [uri]))) { Write-Warning 'Invalid proxy'; continue }
                $options.proxy=$addr
            }
            3 {
                foreach ($endpoint in "$MR/tag/loader","$CF/games/432",'https://meta.fabricmc.net/v2/versions/loader','https://piston-meta.mojang.com/mc/game/version_manifest_v2.json','https://api.adoptium.net/v3/info/available_releases') {
                    try {
                        $headers=@{}
                        if ($endpoint.StartsWith($CF)) {
                            if (!(Ensure-CfKey)) { continue }
                            $headers['x-api-key']=$script:CfKey
                        }
                        [void](Get-Json $endpoint $headers)
                        Write-Host "OK $endpoint" -ForegroundColor Green
                    } catch { Write-Err "$endpoint $_" }
                }
                [void](Read-Host 'Enter')
            }
            default { return }
        }
        Save-Preferences
    }
}
function Assert-Level($world) {
    $path=Join-Path $world 'level.dat'
    $f=[IO.File]::OpenRead($path)
    try {
        $gz=[IO.Compression.GZipStream]::new($f,[IO.Compression.CompressionMode]::Decompress)
        try {
            if ($gz.ReadByte() -ne 10 -or $gz.ReadByte() -ne 0 -or $gz.ReadByte() -ne 0) { throw "Invalid level.dat: $world" }
            $buf=[byte[]]::new(8192); $count=0; $tail=-1
            while (($read=$gz.Read($buf,0,$buf.Length)) -gt 0) {
                $count+=$read; $tail=$buf[$read-1]
                if ($count -gt 128MB) { throw 'World metadata exceeds verification limit' }
            }
            if ($count -lt 9 -or $tail -ne 0) { throw 'Incomplete level.dat' }
        } finally { $gz.Dispose() }
    } finally { $f.Dispose() }
}
# A null result means the declared syntax cannot be decided safely.
function Compare-ModNumber($v,$refVersion) {
    $parts=@()
    foreach ($s in @($v,$refVersion)) {
        $raw=("$s" -split '\+')[0].Trim()
        if ($raw -notmatch '^\d{1,9}(\.\d{1,9}){0,3}$') { return $null }
        $parts+=[version]($raw+('.0'*(4-($raw -split '\.').Count)))
    }
    return $parts[0].CompareTo($parts[1])
}
function Test-ModRange($v,$ranges) {
    $uncertain=$false
    foreach ($range in @($ranges)) {
        foreach ($expr in ("$range" -split '\s*\|\|\s*')) {
            $expr=$expr.Trim()
            if ($expr -in '','*') { return $true }
            if (!$v) { $uncertain=$true;continue }
            if ($expr -match '^([\[(])\s*([^,]*)\s*,\s*([^,]*?)\s*([\])])$') {
                $l=$Matches[1];$low=$Matches[2].Trim();$high=$Matches[3].Trim();$r=$Matches[4]
                $a=if ($low) {Compare-ModNumber $v $low} else {1}
                $b=if ($high) {Compare-ModNumber $v $high} else {-1}
                if ($null -eq $a -or $null -eq $b) { $uncertain=$true;continue }
                if (($a -gt 0 -or ($a -eq 0 -and $l -eq '[')) -and ($b -lt 0 -or ($b -eq 0 -and $r -eq ']'))) {return $true}
                continue
            }
            if ($expr -match '^\[([^\],]+)\]$') { $expr=$Matches[1] }
            $ok=$true
            foreach ($term in (($expr -replace '([=<>~^])\s+','$1') -split '\s+')) {
                if ($term -eq $v) { continue }
                if ($term -match '^(\d+(?:\.\d+)*)\.[x*]$') {
                    $prefix=$Matches[1]
                    if ("$v" -notmatch '^\d+(\.\d+)*(\+.*)?$') { $uncertain=$true; $ok=$false }
                    elseif (!$v.StartsWith("$prefix.") -and $v -ne $prefix) { $ok=$false }
                    continue
                }
                if ($term -notmatch '^(<=|>=|=|<|>|~|\^)?(.+)$') { $uncertain=$true;$ok=$false;break }
                $op=$Matches[1];$want=$Matches[2]
                $cmp=Compare-ModNumber $v $want
                if ($null -eq $cmp) { $uncertain=$true; $ok=$false; break }
                $hit=switch ($op) {
                    '>=' { $cmp -ge 0 }
                    '<=' { $cmp -le 0 }
                    '<' { $cmp -lt 0 }
                    '>' { $cmp -gt 0 }
                    {$_ -in '~','^'} {
                        $nums=$want.Split('.')
                        $i=0
                        if ($op -eq '~' -and $nums.Count -gt 1) { $i=1 }
                        if ($op -eq '^') { while ($i -lt $nums.Count-1 -and [int]$nums[$i] -eq 0) { $i++ } }
                        $upper=@($nums[0..$i]); $upper[$i]=[int]$nums[$i]+1
                        $cmp -ge 0 -and (Compare-ModNumber $v ($upper -join '.')) -lt 0
                    }
                    default { $cmp -eq 0 }
                }
                if (!$hit) { $ok=$false;break }
            }
            if ($ok) { return $true }
        }
    }
    if ($uncertain) {return $null}
    return $false
}
function Read-ModRules($z) {
    $versions=@{}; $rules=@(); $formats=@(); $provided=@{}
    $fabric=$z.GetEntry('fabric.mod.json')
    if ($fabric) {
        $formats+='fabric'
        $m=Read-ZipEntryText $fabric | ConvertFrom-Json
        $versions[$m.id]=[string]$m.version
        foreach ($alias in $m.provides) { if ($alias) { $provided[$alias]=[string]$m.version } }
        foreach ($kind in 'depends','breaks','conflicts','recommends') {
            foreach ($p in $m.$kind.PSObject.Properties) {
                if ($p.Name) { $rules+=@{Kind=$kind;Target=$p.Name;Range=@($p.Value);Format='fabric'} }
            }
        }
        foreach ($j in $m.jars) {
            $entry=$z.GetEntry([string]$j.file)
            if (!$entry -or $entry.Length -gt 32MB) {continue}
            $stream=$entry.Open()
            try {
                $nested=[IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Read)
                try {
                    $meta=$nested.GetEntry('fabric.mod.json')
                    if ($meta) {
                        $lib=Read-ZipEntryText $meta | ConvertFrom-Json
                        if ($lib.id) { $provided[$lib.id]=$lib.version }
                    }
                } finally { $nested.Dispose() }
            } catch { Write-Log WARN "Cannot inspect bundled library: $_" } finally { $stream.Dispose() }
        }
    }
    $manifest=$z.GetEntry('META-INF/MANIFEST.MF')
    $impl=''
    if ($manifest -and (Read-ZipEntryText $manifest) -match '(?m)^Implementation-Version:\s*(.+)$') { $impl=$Matches[1].Trim() }
    foreach ($path in 'META-INF/mods.toml','META-INF/neoforge.mods.toml') {
        $entry=$z.GetEntry($path)
        if (!$entry) { continue }
        $format=if ($path -like '*neoforge*') {'neoforge'} else {'forge'}
        $formats+=$format
        foreach ($section in ((Read-ZipEntryText $entry) -split '(?m)^\s*(?=\[\[)' )) {
            if ($section -notmatch '(?im)^\s*modId\s*=\s*["'']([^"'']+)') { continue }
            $id=$Matches[1]
            if ($section -match '^\[\[mods\]\]') {
                $value=''
                if ($section -match '(?im)^\s*version\s*=\s*["'']([^"'']+)') { $value=$Matches[1] }
                if ($value -like '*jarVersion*') { $value=$impl }
                $versions[$id]=$value
                continue
            }
            if ($section -notmatch '^\[\[dependencies\.' -or $section -match '(?im)^\s*side\s*=\s*["'']CLIENT') { continue }
            $kind='optional'
            if ($section -match '(?im)^\s*(mandatory\s*=\s*true|type\s*=\s*["'']required)') { $kind='depends' }
            elseif ($section -match '(?im)^\s*type\s*=\s*["'']incompatible') { $kind='breaks' }
            elseif ($section -match '(?im)^\s*type\s*=\s*["'']discouraged') { $kind='conflicts' }
            $range='*'
            if ($section -match '(?im)^\s*versionRange\s*=\s*["'']([^"'']+)') { $range=$Matches[1] }
            $rules+=@{Kind=$kind;Target=$id;Range=@($range);Format=$format}
        }
    }
    return @{Versions=$versions;Rules=$rules;Formats=$formats;Provided=$provided}
}
function Assert-ModSet($dir,$extra=@(),$exclude='') {
    $folder=Join-Path $dir $Config.ModsDir
    $paths=@(Get-ChildItem -LiteralPath $folder -File -Filter '*.jar' -EA SilentlyContinue | Where-Object { $_.FullName -ne $exclude } | ForEach-Object {$_.FullName})+@($extra)
    $records=@(foreach ($path in $paths) { Read-ModRecord $path })
    $cfg=if (Test-Path -LiteralPath (Join-Path $dir 'server.json')) { Get-Cfg $dir }
    $index=@{}; $issues=@(); $notes=@()
    if ($cfg.mc) { $index.minecraft=@{Version=$cfg.mc;Name='Minecraft'} }
    if ($cfg.loader) {
        $key=if ($cfg.loader -eq 'fabric') {'fabricloader'} else {$cfg.loader}
        $index[$key]=@{Version=$cfg.loaderVersion;Name=$key}
    }
    foreach ($mod in $records) {
        foreach ($id in @($mod.Ids)+@("sha1:$($mod.Sha)")) {
            if ($index.ContainsKey($id)) { $issues+="Duplicate $id in $($mod.Name) and $($index[$id].Name)"; continue }
            $index[$id]=@{Version=$mod.Meta.Versions[$id];Name=$mod.Name}
        }
    }
    foreach ($mod in $records) {
        foreach ($alias in $mod.Meta.Provided.Keys) {
            if (!$index.ContainsKey($alias)) { $index[$alias]=@{Version=$mod.Meta.Provided[$alias];Name=$mod.Name;Alias=$true} }
        }
    }
    foreach ($mod in $records) {
        $formats=$mod.Meta.Formats
        if ($formats.Count -and $cfg.loader -and $cfg.loader -notin $formats) { $notes+="$($mod.Name) declares $($formats -join '/') on $($cfg.loader). Check loader compatibility." }
        foreach ($rule in $mod.Meta.Rules) {
            if ($cfg.loader -and $formats.Count -gt 1 -and $rule.Format -ne $cfg.loader) { continue }
            $target=$rule.Target; $other=$index[$target]
            if ($target -eq 'java') {continue}
            $label="$($mod.Name) $($rule.Kind) $target $($rule.Range -join ' OR ')"
            if (!$other) {
                if ($rule.Kind -eq 'depends') { $notes+="$label - missing or not recognized. Check dependencies." }
                continue
            }
            $match=Test-ModRange $other.Version $rule.Range
            $detail="$label | found $($other.Version) in $($other.Name)"
            if ($null -eq $match) { $notes+="Cannot verify: $detail"; continue }
            if (($rule.Kind -eq 'breaks' -and $match) -or ($rule.Kind -eq 'depends' -and !$match)) {
                if ($other.Alias) { $notes+="Check bundled dependency: $detail" } else { $issues+=$detail }
            } elseif (($rule.Kind -eq 'conflicts' -and $match) -or ($rule.Kind -in 'optional','recommends' -and !$match)) { $notes+=$detail }
        }
    }
    foreach ($note in ($notes | Select-Object -Unique)) { Write-Warning $note }
    if ($issues.Count) {
        $msg="Mod conflicts. Use Server tools > Resolve conflicts to disable a mod, or install a compatible release."+[Environment]::NewLine+($issues -join [Environment]::NewLine)
        Write-Log ERROR $msg
        throw $msg
    }
}
function Resolve-Conflicts($dir) {
    $mods=Join-Path $dir $Config.ModsDir
    $off=Join-Path $dir 'mods-disabled'
    while ($true) {
        try { Test-ModFolder $dir -Full; Write-Host 'No blocking metadata conflicts detected.' -ForegroundColor Green }
        catch { Write-Host $_.Exception.Message -ForegroundColor Red }
        $cmd=Menu 'Resolve conflicts' @('Disable a mod (move to mods-disabled)','Restore a disabled mod','Back')
        if ($cmd -notin 0,1) { return }
        $from,$to=if ($cmd -eq 0) { $mods;$off } else { $off;$mods }
        $files=@(Get-ChildItem -LiteralPath $from -File -Filter '*.jar' -EA SilentlyContinue|Sort-Object Name)
        if (!$files.Count) { Write-Warning 'No JARs in this folder.';continue }
        $i=Menu 'Select one file' @($files.Name)
        if ($i -lt 0) { continue }
        $file=$files[$i]
        try {
            if ($cmd -eq 1) { Assert-ModSet $dir @($file.FullName) }
            if ((Ask "Moving $($file.Name) can affect saved worlds. Continue? (yes/no)" 'no') -notmatch '^(y|yes)$') { continue }
            if (@(Get-WorldFolders $dir).Count -and !(New-WorldBackup $dir 'before-mod-change' $false)) { throw 'Backup failed' }
            [void][IO.Directory]::CreateDirectory($to)
            [IO.File]::Move($file.FullName,(Join-Path $to $file.Name))
        } catch { Write-Err $_.Exception.Message }
    }
}

$script:jarIndex=@{}
function Read-ModRecord($path) {
    $fi=Get-Item -LiteralPath $path
    $stamp="$($fi.Length)/$($fi.LastWriteTimeUtc.Ticks)/$($fi.CreationTimeUtc.Ticks)"
    $prior=$script:jarIndex[$fi.FullName]
    if ($prior -and $prior.Stamp -eq $stamp) { return $prior }
    if (!(Test-ZipFile $path)) { throw "Corrupt JAR: $path" }
    $ids=@(Get-JarIds $path | Where-Object { $_ } | Select-Object -Unique)
    $z=[IO.Compression.ZipFile]::OpenRead($path)
    try {
        $details=Read-ModRules $z






















        if (!$ids.Count) {
            $manifest=$z.GetEntry('META-INF/MANIFEST.MF')
            if (!$manifest -or (Read-ZipEntryText $manifest) -notmatch 'FMLCorePlugin:|FMLModType:|TweakClass:') { throw "Unrecognized mod JAR: $($fi.Name)" }
        }
    } finally { $z.Dispose() }
    $record=[pscustomobject]@{Stamp=$stamp;Ids=$ids;Meta=$details;Sha=(Get-FileHash -LiteralPath $path -Algorithm SHA1).Hash;Name=$fi.Name}
    $script:jarIndex[$fi.FullName]=$record
    return $record
}
function Test-ModFolder($dir,[switch]$Full) {
    if ($Full) { $script:jarIndex=@{} }
    Assert-ModSet $dir













}
function Assert-NewMod($path,$mods) {
    $r=Read-ModRecord $path
    foreach ($other in Get-ChildItem -LiteralPath $mods -Filter '*.jar' -File -EA SilentlyContinue) {
        $o=Read-ModRecord $other.FullName
        if ($o.Sha -eq $r.Sha -or @($o.Ids|Where-Object {$_ -in $r.Ids}).Count) { throw "Already installed: $($o.Name)" }



    }
}
function Update-ModRecord($dir,$oldHash,$target,$ver) {
    $path=Join-Path $dir 'mod-sources.json'
    $rec=Read-ModRecord $target
    $data=@()
    if (Test-Path $path) { $data=@(Get-Content $path -Raw | ConvertFrom-Json | Where-Object { $_.sha -ne $oldHash -and $_.sha -ne $rec.Sha }) }
    $data+=@{source='Modrinth';id=$ver.project_id;version=$ver.id;sha=$rec.Sha}
    $tmp=New-TempPath '.json'
    try {
        Write-Utf8NoBom $tmp (ConvertTo-Json -InputObject $data -Depth 6)
        Link-CachedFile $tmp $path
    } finally { Remove-Item -LiteralPath $tmp -Force -EA SilentlyContinue }
}

function Open-ServerTools($dir) {
    $cfg=Get-Cfg $dir
    $n=Menu 'Server tools' @('Verify mods','Select Java','Export safe log summary',"Live CPU/RAM in title ($($cfg.monitor))","Separate error viewer ($($cfg.errorsOnly))",'Dependency scan','Java processor count','CPU hard limit','Resolve conflicts','Server care','World Manager','Back')
    switch ($n) {
        8 { Resolve-Conflicts $dir }
        9 { Open-Care $dir }
        10 { Open-WM $dir }
        0 { Test-ModFolder $dir -Full; Write-Host 'Archive / duplicate checks passed'; [void](Read-Host 'Enter') }
        1 {
            $path=(Ask 'Path to java.exe (blank = auto)' '').Trim('"')
            if ($path -and (!(Test-Path -LiteralPath $path -PathType Leaf) -or $path -notmatch '[/\\]java\.exe$' -or (Get-JavaMajorOf $path) -lt (Get-RequiredJava $cfg.mc))) { throw 'Invalid Java' }
            Update-ServerJson $dir @{javaPath=$path}
        }
        2 {
            $out=Join-Path $dir 'diagnostics-safe.json'
            $summary=@(foreach ($line in Get-Content -LiteralPath $LogFile -Encoding UTF8 -Tail 5000) {
                try {
                    $r=$line | ConvertFrom-Json
                    if ($r.lvl -in 'INFO','WARN','ERROR','DEBUG') {
                        @{time=([datetime]$r.t).ToString('s');level=$r.lvl;event=($r.msg -split ' ')[0] -replace '^(?!Server$|Java$|Backup$|Download$|Launcher$).*','other'}
                    }
                } catch { continue }
            })
            $result=@{version=$SCRIPT_VERSION;events=$summary;exitCode=[int]$cfg.lastExitCode;crash=(Get-CrashDiagnosis (Get-CrashSignature $dir) $cfg).Tag}
            Write-Utf8NoBom $out (ConvertTo-Json $result -Depth 6); Write-Host $out; [void](Read-Host 'Enter')
        }
        3 { Update-ServerJson $dir @{monitor=!(Get-CfgFlag $cfg 'monitor' $false)} }
        5 { Find-MissingMods $dir $cfg }
        6 {
            $count=Read-ValidatedInt 'JVM active processors (0 = automatic)' 0 0 ([Environment]::ProcessorCount)
            Update-ServerJson $dir @{cpuCount=$count}
        }
        7 {
            $cap=Read-ValidatedInt 'CPU limit % of system (0 = off)' '0' 0 100
            Update-ServerJson $dir @{cpuLimit=$cap}
        }
        4 { Update-ServerJson $dir @{errorsOnly=!(Get-CfgFlag $cfg 'errorsOnly' $false)} }
    }
}
function Start-Observer($dir,$cfg) {
    if (!$cfg.errorsOnly) { return }
    $shell=(Get-Process -Id $PID).Path
    $argsText='-NoProfile -ExecutionPolicy Bypass -File "'+(Join-Path $PSScriptRoot 'monitor.ps1')+'" -Launcher '+$PID
    if ($cfg.errorsOnly) { $argsText+=' -ErrorsOnly' }
    Start-Process -FilePath $shell -ArgumentList $argsText -WorkingDirectory $dir -PassThru
}

function Confirm-Artifact($file,$hash) {
    if (!$hash) {
        $hash=Ask 'No published checksum. Supply SHA256, or type TRUST for unverified download' ''
        if ($hash -eq 'TRUST') { Write-Log WARN 'Unverified file accepted'; return }
    }
    $algo=switch ($hash.Length) {40 {'SHA1'} 64 {'SHA256'} 128 {'SHA512'} default {throw 'Expected checksum required'}}
    if ((Get-FileHash -LiteralPath $file -Algorithm $algo).Hash -ne $hash) { throw 'Checksum mismatch' }
}
function Find-MissingMods($dir,$cfg) {
    $hashes=@(Get-ChildItem -LiteralPath (Join-Path $dir $Config.ModsDir) -Filter '*.jar' -File -EA SilentlyContinue | ForEach-Object { (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA1).Hash.ToLowerInvariant() })
    if (!$hashes.Count -or (Ask 'Send mod SHA1 hashes to Modrinth for dependency check? (y/n)' 'n') -ne 'y') { return }
    $versions=@{}
    for ($i=0; $i -lt $hashes.Count; $i+=100) {
        $body=@{hashes=@($hashes[$i..([math]::Min($i+99,$hashes.Count-1))]);algorithm='sha1'}|ConvertTo-Json
        $result=Invoke-RestMethod -Uri "$MR/version_files" -Method Post -Body $body -ContentType 'application/json' -UserAgent $UA -TimeoutSec 30
        foreach ($prop in $result.PSObject.Properties) { $versions[$prop.Value.project_id]=$prop.Value }
    }
    Write-Host "Recognized $($versions.Count) projects in $($hashes.Count) files"
    $handled=@{}
    foreach ($v in $versions.Values) {
        foreach ($d in $v.dependencies) {
            $id=$d.project_id
            if (!$id) { continue }
            if ($d.dependency_type -eq 'incompatible' -and $versions[$id] -and (!$d.version_id -or $d.version_id -ceq $versions[$id].id)) { Write-Host "Conflict: $($v.name) / $($versions[$id].name)" -ForegroundColor Red }
            if ($d.dependency_type -ne 'required') { continue }
            if ($versions[$id]) {
                if ($d.version_id -and $d.version_id -cne $versions[$id].id) { Write-Host "$($v.name) requires $id version $($d.version_id)" -ForegroundColor Yellow }
                continue
            }
            if ($handled[$id]) { continue }
            $handled[$id]=$true
            $project=Get-Json "$MR/project/$id"
            if ((Ask "$($v.name) requires $($project.title). Select build? (y/n)" 'n') -eq 'y') {
                [void](Install-ModHit @{Source='Modrinth';Id=$id} $dir $cfg.mc $cfg.loader $d.version_id)
            }
        }
    }
    [void](Read-Host 'Enter')
}

function Write-Utf8NoBom([string]$path, [string]$content, [switch]$Append) {
    $enc = [System.Text.UTF8Encoding]::new($false)
    if ($Append) {
        [IO.File]::AppendAllText($path, $content, $enc)
    } else {
        [IO.File]::WriteAllText($path, $content, $enc)
    }
}

function Initialize-Log {
    $logDir = Split-Path $LogFile -Parent
    try {
        New-Item -ItemType Directory -Force $logDir | Out-Null
        if ((Test-Path $LogFile) -and ((Get-Item $LogFile).Length -gt $Config.LogMaxBytes)) {
            $old = "$LogFile.old"
            Remove-Item $old -Force -ErrorAction SilentlyContinue
            Move-Item $LogFile $old -Force -ErrorAction SilentlyContinue
        }
        Get-ChildItem $logDir -Filter 'launcher.log*' -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$Config.LogKeepDays) } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    } catch {
        Write-Host "  [!] Log init failed: $($_.Exception.Message)" -ForegroundColor Yellow
    }
    $os = try { (Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue).Caption } catch { 'unknown' }
    Write-Log 'INFO' '=== Launcher started ===' @{
        version = $SCRIPT_VERSION
        ps      = $PSVersionTable.PSVersion.ToString()
        os      = $os
        platform = 'Windows'

    }
}

function Write-Log($Level, $Message, [hashtable]$Data = @{}) {
    try {
        $entry = @{ t = (Get-Date -Format 'o'); lvl = $Level; msg = $Message; data = $Data } |
                 ConvertTo-Json -Compress -Depth 5
        if ((Test-Path $LogFile) -and (Get-Item $LogFile).Length -ge $Config.LogMaxBytes) { Move-Item $LogFile "$LogFile.old" -Force }
        Write-Utf8NoBom $LogFile ((Hide-Private $entry)+[Environment]::NewLine) -Append
    } catch {
        Write-Host "  [!] Log write failed: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

function Write-Err($Message) {
    Write-Host "  [!] $Message" -ForegroundColor Red
    Write-Log 'ERROR' $Message
}

# ================================================================ NETWORK
function Get-Json($url, $headers = @{}) {
    $attempt = 0
    while ($attempt -lt 3) {
        $attempt++
        try {
            $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -UserAgent $UA -Headers $headers -TimeoutSec $Config.ApiTimeoutSec -ErrorAction Stop
            $rawBytes = $resp.RawContentStream.ToArray()
            $json = [Text.Encoding]::UTF8.GetString($rawBytes)
            return ($json | ConvertFrom-Json)
        } catch {
            $status = $null
            if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
            if ($status -eq 429 -and $attempt -lt 3) {
                $retryAfter = 2
                try { $retryAfter = [int]$_.Exception.Response.Headers['Retry-After'] } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
                Start-Sleep -Seconds $retryAfter
                continue
            }
            if ($status -and $status -ge 500 -and $attempt -lt 3) {
                Start-Sleep -Seconds ([math]::Pow(2, $attempt - 1))
                continue
            }
            throw
        }
    }
}

function Get-JsonCached($url, $ttlMinutes = 60, $headers = @{}) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hdrStr = ($headers.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join '&'
        $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("$url|$hdrStr"))) -replace '-',''
    } finally { $sha.Dispose() }
    $file = Join-Path $CacheApi "$hash.json"
    $stale = $null
    if (Test-Path $file) {
        $ageMin = ((Get-Date) - (Get-Item $file).LastWriteTime).TotalMinutes
        try {
            $cached = Get-Content $file -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($ageMin -lt $ttlMinutes) { return $cached }
            $stale = [pscustomobject]@{ Data = $cached; AgeMin = $ageMin }
        } catch {
            Write-Log 'WARN' "Corrupt cache, removing: $file"
            Remove-Item $file -Force -ErrorAction SilentlyContinue
        }
    }
    try {
        $data = Get-Json $url $headers
        try { $data | ConvertTo-Json -Depth 20 | Set-Content $file -Encoding UTF8 } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
        return $data
    } catch {
        if ($stale) {
            Write-Host ("  [cache] network failed, using stale ({0:N0} min old)" -f $stale.AgeMin) -ForegroundColor DarkYellow
            Write-Log 'WARN' "Using stale cache for $url" @{ age = $stale.AgeMin; err = $_.Exception.Message }
            return $stale.Data
        }
        throw
    }
}

# Console and WebView use the same local appearance profile.
$script:consoleThemes = [ordered]@{
    Grove    = @('Green','DarkGreen')
    Midnight = @('Cyan','DarkBlue')
    Berry    = @('Magenta','DarkMagenta')
    Graphite = @('White','DarkGray')
    Dusk     = @('Magenta','DarkBlue')
    Spruce   = @('Cyan','DarkGreen')
    Ember    = @('Yellow','DarkRed')
    Ocean    = @('Cyan','DarkCyan')
}
$script:consoleLook = [pscustomobject]@{}
function Set-ConsolePalette {
    $name = $script:consoleLook.theme
    if (!$name -or !$script:consoleThemes.Contains([string]$name)) { $name='Grove' }
    $script:terminalTheme = $name
    $script:terminalAccent, $script:terminalSelection = $script:consoleThemes[$name]
    $script:denseRows = $script:consoleLook.density -eq 'compact'
    $script:animateBar = $script:consoleLook.motion -notin 'reduced','off'
}
Set-ConsolePalette

function Edit-ConsoleLook {
    $themes = @($script:consoleThemes.Keys)
    while($true){
        $pick = Menu 'Appearance' @('Theme','Compact layout','Motion','Language','Back')
        if($pick -lt 0 -or $pick -eq 4){ return }
        switch($pick){
            0 { $key='theme'; $choices=$themes; $labels=$themes; $current=$script:terminalTheme }
            1 { $key='density'; $choices=@('normal','compact'); $labels=@('Default','Compact layout'); $current=$script:consoleLook.density }
            2 { $key='motion'; $choices=@('on','reduced','off'); $labels=@('Full motion','Reduced motion','Off'); $current=$script:consoleLook.motion }
            3 { $key='lang'; $choices=@('en','fa','ru','zh','de','es','tr'); $labels=@('English','فارسی','Русский','简体中文','Deutsch','Español','Türkçe'); $current=$script:consoleLook.lang }
        }
        $index = Menu (@('Theme','Compact layout','Motion','Language')[$pick]) $labels ([array]::IndexOf($choices, $current))
        if($index -lt 0){ continue }
        $script:consoleLook | Add-Member -NotePropertyName $key -NotePropertyValue $choices[$index] -Force
        if($key -eq 'theme'){ $script:consoleLook.PSObject.Properties.Remove('accent') }
        Save-AtomicText (Join-Path $Base 'appearance.json') ($script:consoleLook | ConvertTo-Json -Compress)
        Set-ConsolePalette
        if($key -eq 'lang'){ Set-ConsoleLanguage }
        Show-Title
    }
}
function Show-Bar($got, $total, $rate = 0, $eta = '?') {
    $mb = '{0:N1}' -f ($got / 1MB)
    $known = $total -gt 0
    $pct = if ($known) { [Math]::Min(100,[int][Math]::Floor(100.0*$got/$total)) } else { 0 }
    $txt = if($known){ ' {0,3}%  {1} / {2:N1} MB' -f $pct,$mb,($total/1MB) }else{ " $mb MB" }
    try {
        if($rate -gt 0 -and [Console]::WindowWidth -ge 80) {
            $txt += ('  {0,5:N1} MB/s' -f ($rate/1MB))
            if($known){ $txt += ('  ETA {0,4}s' -f $eta) }
        }
        $size = [Math]::Min(34,[Console]::WindowWidth - $txt.Length - 8)
        if ($size -lt 10 -or !(Test-Interactive)) { Write-Host ("`r  "+$txt) -NoNewline; return }
        $fill = [int][Math]::Floor($size*$pct/100)
        $bar = ('━' * $fill) + ('┈' * ($size-$fill))
        if(!$known -and $script:animateBar){
            $pos=[int](([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() / 120) % ($size-4))
            $bar=$bar.Remove($pos,4).Insert($pos,'━━━━')
        }
        Write-Host ("`r  "+$bar) -NoNewline -ForegroundColor $script:terminalAccent
        Write-Host $txt.PadRight([Math]::Min(62,[Console]::WindowWidth-$size-4)) -NoNewline -ForegroundColor White
    } catch { Write-Host ("`r  "+$txt) -NoNewline }
}


# ================================================================ NETWORK (E1, E2)
if ($options.proxy) {
    $PSDefaultParameterValues['Invoke-WebRequest:Proxy']=$options.proxy
    $PSDefaultParameterValues['Invoke-RestMethod:Proxy']=$options.proxy
}
if (-not $script:HttpClient) {
    Add-Type -AssemblyName System.Net.Http
    $handler = New-Object System.Net.Http.HttpClientHandler
    if ($options.proxy) { $handler.Proxy=[Net.WebProxy]::new($options.proxy) }
    $handler.AllowAutoRedirect=$true
    $handler.MaxAutomaticRedirections = 10
    $handler.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
    $script:HttpClient = New-Object System.Net.Http.HttpClient($handler)
    $script:HttpClient.Timeout = [TimeSpan]::FromSeconds($Config.HttpTimeoutSeconds)
    [void]$script:HttpClient.DefaultRequestHeaders.TryAddWithoutValidation('User-Agent', $UA)
}

function Download($url, $dest) {
    Write-Host (Hide-Private "$url") -ForegroundColor DarkGray
    $ProgressPreference='Continue'; $attempt=0
    $lastErr = $null
    while ($attempt -lt $Config.DownloadRetries) {
        if ($Bridge -and $Bridge.cancel) { throw 'User cancelled' }
        if ($Bridge) { $Bridge.progress=0 }
        $attempt++
        $request = $null; $resp = $null; $in = $null; $out = $null
        try {
            $offset = 0L
            if (Test-Path -LiteralPath $dest) {
                try { $offset = [long](Get-Item -LiteralPath $dest).Length } catch { $offset = 0L }
            }
            $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, $url)
            if ($offset -gt 0) {
                $request.Headers.Range = [System.Net.Http.Headers.RangeHeaderValue]::new($offset)
            }
            $resp = $script:HttpClient.SendAsync($request, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).Result
            $code = [int]$resp.StatusCode
            if ($code -eq 416 -and $offset -gt 0) {
                Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue
                throw 'HTTP 416 (discarding partial file and retrying from zero)'
            }
            if ($code -ge 400) {
                if ($code -eq 429 -or $code -eq 408 -or $code -ge 500) { throw "HTTP $code (retryable)" }
                throw "HTTP $code (client error, no retry)"
            }

            $append = ($offset -gt 0 -and $code -eq 206)
            if ($append -and $resp.Content.Headers.ContentRange.From -ne $offset) { Remove-Item -LiteralPath $dest -Force; throw 'Invalid resume offset' }
            if ($offset -gt 0 -and -not $append) { $offset = 0L }
            $total = $resp.Content.Headers.ContentLength
            if ($append -and $null -ne $total) { $total += $offset }
            $in = $resp.Content.ReadAsStreamAsync().Result
            if ($append) {
                $out = [IO.File]::Open($dest, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::None)
            } else {
                $out = [IO.File]::Create($dest)
            }
            $buf = [byte[]]::new(81920); $got = $offset; $last = Get-Date
            $clock = [Diagnostics.Stopwatch]::StartNew()
            Write-Host 'P pause/resume | Esc cancel'
            while ($true) {
                if($Bridge -and $Bridge.cancel){throw 'Download cancelled'}
                $read = $in.ReadAsync($buf,0,$buf.Length)
                if (!$read.Wait(1000*$Config.HttpTimeoutSeconds)) { throw 'Read timeout' }
                $n=$read.Result
                if (!$n) { break }
                $out.Write($buf,0,$n); $got+=$n
                if (((Get-Date)-$last).TotalMilliseconds -gt 250) {
                    if ($Bridge) { $Bridge.progress=if ($total) { [int](100*$got/$total) } else { -1 }; while ($Bridge.pause -and !$Bridge.cancel) { Start-Sleep -Milliseconds 150 }; if($Bridge.cancel){throw 'Download cancelled'} }
                    if ((Test-Interactive) -and [Console]::KeyAvailable) {
                        $key=[Console]::ReadKey($true).Key
                        if ($key -eq 'P') {
                            $clock.Stop(); Write-Host ''; Write-Host 'Paused. Press P or Esc.' -ForegroundColor $script:terminalAccent
                            do { $key=[Console]::ReadKey($true).Key } until ($key -in 'P','Escape')
                            $clock.Start()
                        }
                        if ($key -eq 'Escape') { throw 'User cancelled' }
                    }
                    $rate=($got-$offset)/[math]::Max(0.01,$clock.Elapsed.TotalSeconds)
                    $eta=if ($total) { [int](($total-$got)/$rate) } else { '?' }
                    if(!$Bridge -and (Test-Interactive)){Show-Bar $got $total $rate $eta}
                    $last=Get-Date
                }
            }
            if ($total -and $got -ne $total) { throw 'Incomplete download' }

            Show-Bar $got $total
            Write-Host ''
            return
        } catch {
            $lastErr = $_.Exception.Message
            if ($Bridge -and $Bridge.cancel) { $lastErr='User cancelled'; break }
            if ($lastErr -match 'client error, no retry|User cancelled') { break }
            if ($attempt -lt $Config.DownloadRetries) {
                $delay = [math]::Pow(2, $attempt - 1) * 0.5
                Write-Host "`n  (retry $attempt/$($Config.DownloadRetries) in ${delay}s: $lastErr)" -ForegroundColor DarkYellow
                Start-Sleep -Seconds $delay
            }
        } finally {
            if ($Bridge) { $Bridge.progress=$null; $Bridge.pause=$false }
            if ($out) { $out.Dispose() }
            if ($in) { $in.Dispose() }
            if ($resp) { $resp.Dispose() }
            if ($request) { $request.Dispose() }
        }
    }
    if ($dest -notlike '*.partial' -or $lastErr -match 'User cancelled') { Remove-Item -LiteralPath $dest -Force -EA SilentlyContinue }
    Write-Host ''
    throw "Download failed after $($Config.DownloadRetries) attempts: $lastErr"
}

# Phase 2: cached download with SHA1 dedup
function Get-CachedFile($url, $sha1, $filename) {
    if (-not $sha1) {
        $tmp = New-TempPath ([IO.Path]::GetExtension($filename))
        try { Download $url $tmp; return $tmp }
        catch { Remove-Item $tmp -Force -ErrorAction SilentlyContinue; throw }
    }
    $sha1 = $sha1.ToLower()
    $cachePath = Join-Path $CacheFiles "$sha1\$filename"
    if (Test-Path $cachePath) {
        try {
            if ((Get-FileHash $cachePath -Algorithm SHA1).Hash.ToLower() -eq $sha1) { return $cachePath }
        } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
        Remove-Item $cachePath -Force -ErrorAction SilentlyContinue
    }
    if ($sha1 -notmatch '^[a-f0-9]{40}$') { throw 'Invalid expected SHA1' }
    $tmp = Join-Path $CacheFiles "$sha1.partial"
    try {
        Download $url $tmp
        $actual = (Get-FileHash $tmp -Algorithm SHA1).Hash.ToLower()
        if ($actual -ne $sha1) { Remove-Item -LiteralPath $tmp -Force; throw "hash mismatch (expected $sha1, got $actual)" }
        New-Item -ItemType Directory -Force (Split-Path $cachePath) | Out-Null
        Move-Item $tmp $cachePath -Force
        return $cachePath
    } catch {
        Write-Log WARN "Download incomplete: $filename"
        throw
    }
}

function Link-CachedFile($src, $dest) {
    New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
    $tmp = "$dest.$([guid]::NewGuid()).part"
    try {
        [IO.File]::Copy($src,$tmp)
        if ([IO.File]::Exists($dest)) { [IO.File]::Replace($tmp,$dest,"$tmp.bak"); Remove-Item -LiteralPath "$tmp.bak" -EA SilentlyContinue }
        else { [IO.File]::Move($tmp,$dest) }
    } finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }

}

function New-TempPath($ext) {
    New-Item -ItemType Directory -Force $TmpDir | Out-Null
    (Join-Path $TmpDir ('dl-' + [guid]::NewGuid().ToString('N') + $ext))
}

function Save-FileFromUrl($url, $sha1, $dest, [switch]$SkipSha, [string]$CacheKey) {
    $filename = Split-Path -Leaf $dest
    if ([string]::IsNullOrWhiteSpace($CacheKey)) { $CacheKey = [string]$url }

    # SHA256 is used by Paper v3; SHA1 remains the existing Vanilla/modpack path.
    if (-not $SkipSha -and $sha1 -match '^[0-9a-fA-F]{40}$') {
        $cached = Get-CachedFile $url $sha1 $filename
        Link-CachedFile $cached $dest
        return $dest
    }
    if (-not $SkipSha -and $sha1 -match '^[0-9a-fA-F]{64}$') {
        $expected = $sha1.ToLowerInvariant()
        $cachePath = Join-Path $CacheFiles ("sha256-$expected\$filename")
        if (Test-Path -LiteralPath $cachePath) {
            try {
                if ((Get-FileHash -LiteralPath $cachePath -Algorithm SHA256).Hash.ToLowerInvariant() -eq $expected) {
                    Link-CachedFile $cachePath $dest
                    return $dest
                }
            } catch { Write-Log 'WARN' "Save-FileFromUrl SHA256 cache validation: $($_.Exception.Message)" }
            Remove-Item -LiteralPath $cachePath -Force -ErrorAction SilentlyContinue
        }
        $tmp = New-TempPath ([IO.Path]::GetExtension($filename))
        try {
            Download $url $tmp
            $actual = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($actual -ne $expected) { throw "SHA256 mismatch (expected $expected, got $actual)" }
            New-Item -ItemType Directory -Force (Split-Path $cachePath) | Out-Null
            Move-Item -LiteralPath $tmp -Destination $cachePath -Force
            Link-CachedFile $cachePath $dest
            return $dest
        } catch {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            throw
        }
    }

    # URL-keyed cache for endpoints that publish no SHA (e.g. Fabric server.jar).
    # The sidecar is written only after a complete download and is verified on every hit.
    $keyBytes = [Text.Encoding]::UTF8.GetBytes([string]$CacheKey)
    $keyHasher = [Security.Cryptography.SHA256]::Create()
    try { $keyDigest = $keyHasher.ComputeHash($keyBytes) } finally { $keyHasher.Dispose() }
    $keyHash = ([BitConverter]::ToString($keyDigest)).Replace('-', '').ToLowerInvariant().Substring(0, 20)
    $safeName = $filename -replace '[^A-Za-z0-9._-]', '_'
    $cachePath = Join-Path (Join-Path $CacheFiles "url-$keyHash") $safeName
    $sidecar = "$cachePath.sha256"
    if (Test-Path -LiteralPath $cachePath) {
        try {
            if (Test-Path -LiteralPath $sidecar) {
                $expectedSidecar = (Get-Content -LiteralPath $sidecar -Raw -ErrorAction Stop).Trim().ToLowerInvariant()
                $actualSidecar = (Get-FileHash -LiteralPath $cachePath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
                if ($expectedSidecar -match '^[0-9a-f]{64}$' -and $actualSidecar -eq $expectedSidecar) {
                    Link-CachedFile $cachePath $dest
                    return $dest
                }
            }
        } catch { Write-Log 'WARN' "Save-FileFromUrl URL-cache validation: $($_.Exception.Message)" }
        Remove-Item -LiteralPath $cachePath,$sidecar -Force -ErrorAction SilentlyContinue
    }
    $tmp = New-TempPath ([IO.Path]::GetExtension($filename))
    try {
        Download $url $tmp
        Confirm-Artifact $tmp $null
        $actual = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLowerInvariant()
        New-Item -ItemType Directory -Force (Split-Path $cachePath) | Out-Null
        Move-Item -LiteralPath $tmp -Destination $cachePath -Force
        [IO.File]::WriteAllText($sidecar, $actual, [Text.UTF8Encoding]::new($false))
        Link-CachedFile $cachePath $dest
        return $dest
    } catch {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $cachePath,$sidecar -Force -ErrorAction SilentlyContinue
        throw
    }
}

function Clear-StaleCache {
    $now = Get-Date; $removed = 0; $freed = 0L
    foreach ($pair in @(
        @{ Dir = $CacheFiles; Days = $Config.CacheFilesMaxAge },
        @{ Dir = $CacheApi;   Days = $Config.CacheApiMaxAge }
    )) {
        if (-not (Test-Path $pair.Dir)) { continue }
        Get-ChildItem $pair.Dir -Recurse -File -EA SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt $now.AddDays(-$pair.Days) } |
            ForEach-Object {
                $freed += $_.Length; $removed++
                Remove-Item $_.FullName -Force -EA SilentlyContinue
            }
    }
    if ($removed -gt 0) {
        Write-Host ("  Cache cleaned: {0} files, {1:N1} MB freed" -f $removed, ($freed / 1MB)) -ForegroundColor Green
    }
}

function Get-CacheSize {
    function Get-TreeBytes([string]$path) {
        if (-not (Test-Path -LiteralPath $path)) { return [long]0 }
        $sum = (Get-ChildItem -LiteralPath $path -Recurse -File -Force -EA SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if ($null -eq $sum) { return [long]0 }
        return [long]$sum
    }
    $filesBytes = Get-TreeBytes $CacheFiles
    $apiBytes = Get-TreeBytes $CacheApi
    $tmpBytes = Get-TreeBytes $TmpDir
    $runtimeBytes = Get-TreeBytes $RuntimeDir
    $logBytes = [long]0
    if (Test-Path -LiteralPath $LogFile -PathType Leaf) { $logBytes = (Get-Item -LiteralPath $LogFile).Length }
    [pscustomobject]@{
        Files = $filesBytes
        Api = $apiBytes
        Tmp = $tmpBytes
        Runtime = $runtimeBytes
        Log = $logBytes
        Total = ($filesBytes + $apiBytes + $tmpBytes + $runtimeBytes + $logBytes)
    }
}

function Show-CacheMenu {
    Write-Host ''
    $before = Get-CacheSize
    Write-Host '  Cache breakdown:' -ForegroundColor Cyan
    Write-Host ("    Files:    {0,8:N1} MB" -f ($before.Files / 1MB))
    Write-Host ("    Api:      {0,8:N1} MB" -f ($before.Api / 1MB))
    Write-Host ("    Tmp:      {0,8:N1} MB" -f ($before.Tmp / 1MB))
    Write-Host ("    Runtime:  {0,8:N1} MB" -f ($before.Runtime / 1MB))
    Write-Host ("    Log:      {0,8:N1} MB" -f ($before.Log / 1MB))
    Write-Host ("    Total:    {0,8:N1} MB" -f ($before.Total / 1MB)) -ForegroundColor Yellow
    if ((Ask 'Clean stale cache entries now? (y/n)' 'y') -eq 'y') {
        Clear-StaleCache
        $after = Get-CacheSize
        Write-Host ("  After: {0:N1} MB total (freed {1:N1} MB from cache files)" -f ($after.Total / 1MB), (($before.Total - $after.Total) / 1MB)) -ForegroundColor Green
    }
}

# ================================================================ UI
function Test-Interactive { return -not ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) }

function Local-Label([string]$text){
 if($script:localizedLabels -and $script:localizedLabels.ContainsKey($text.Trim())){return $script:localizedLabels[$text.Trim()]}
 return $text
}
function Ask($prompt, $default) {
    $prompt=Local-Label $prompt
    Write-Host '  ? ' -NoNewline -ForegroundColor Yellow
    Write-Host $prompt -NoNewline -ForegroundColor White
    if (-not [string]::IsNullOrWhiteSpace("$default")) { Write-Host " [$default]" -NoNewline -ForegroundColor DarkGray }
    Write-Host ': ' -NoNewline -ForegroundColor White
    $r = Read-Host
    if ([string]::IsNullOrWhiteSpace($r)) { return $default } else { return $r.Trim() }
}

function Get-MenuSymbol([string]$label) {
    switch -Regex ($label) {
        '^(<<|Back|Cancel)' {return '←'}
        'Minecraft|World|Vanilla|^\d+\.\d+' {return '◈'}
        'Restore|Backup|Recover' {return '↺'}
        'Settings|Tools|Config|Preferences' {return '⚙'}
        'Mods|Packs|Plugins|Content' {return '▣'}
        'Start|Launch|Play server' {return '▶'}
        'Delete|Stop|Remove' {return '■'}
        default {return '◆'}
    }
}

function Menu-Plain($title, $items) {
    Write-Host ("`n  "+$title) -ForegroundColor $script:terminalAccent
    for ($i=0; $i -lt $items.Count; $i++) {
        Write-Host ('  {0,2}  ' -f ($i+1)) -NoNewline -ForegroundColor $script:terminalAccent
        Write-Host $items[$i]
    }
    Write-Host ('   0  '+(Local-Label 'Back')) -ForegroundColor Gray
    while ($true) {
        $answer = Read-Host (Local-Label 'Choose')
        if ($null -eq $answer -or $answer.Trim() -match '^(exit|quit|q|0)$') { return -1 }
        $n=0
        if ([int]::TryParse($answer.Trim(),[ref]$n) -and $n -ge 1 -and $n -le $items.Count) { return ($n - 1) }
    }
}

# Measure double-width glyphs when the host supports it; clip without splitting a surrogate pair.
function Format-MenuRow([string]$label,[int]$width){
    $label = $label -replace '[\x00-\x1f]',' '
    $count = $label.Length
    try { $count = $Host.UI.RawUI.LengthInBufferCells($label) } catch {}
    if($count -le $width) { return $label + (' ' * ($width-$count)) }
    $used=0; $out=''
    $chars=[Globalization.StringInfo]::GetTextElementEnumerator($label)
    while ($chars.MoveNext()){
        $ch=$chars.GetTextElement()
        $cells=$ch.Length
        try { $cells=$Host.UI.RawUI.LengthInBufferCells($ch) } catch {}
        if($used+$cells -gt ($width-1)){ break }
        $out+=$ch; $used+=$cells
    }
    return $out+'…'+(' ' * ($width-$used-1))
}

function Menu($title, $items, $start = 0) {
    $title = (Get-MenuSymbol $title)+'  '+(Local-Label $title)
    $items = @($items | ForEach-Object { (Get-MenuSymbol "$_")+'  '+(Local-Label "$_") -replace '\x1b\[[0-9;]*[a-zA-Z]','' })
    if(!$items.Count){ return -1 }
    if (!(Test-Interactive) -or [Console]::WindowWidth -lt 38 -or [Console]::WindowHeight -lt 12) { return (Menu-Plain $title $items) }
    $sel=[Math]::Min([Math]::Max([int]$start,0),$items.Count-1)
    $off=0; $done=$false; $result=-1; $renderFailed=$false
    try {
        $winW=[Console]::WindowWidth
        $winH=[Console]::WindowHeight
        $w=[Math]::Min(90,$winW-6)
        $rowsPer=if(!$script:denseRows -and $items.Count -le 7 -and $winH -ge 26){2}else{1}
        $page=[Math]::Min($items.Count,[int][Math]::Floor(($winH-8)/$rowsPer))
        $reserve=$page*$rowsPer+3
        # Reserve real lines before reading the cursor. Scrolling moves the anchor.
        for($i=0;$i -lt $reserve;$i++){Write-Host ''}
        $top=[Console]::CursorTop-$reserve
        if($top -lt 0){throw 'No console space'}
        [Console]::CursorVisible=$false
        $hint=if($w -ge 56){'↑ ↓  '+(Local-Label 'Move')+'    Enter  '+(Local-Label 'Choose')+'    1-9    Esc  '+(Local-Label 'Back')}else{'↑ ↓   Enter   1-9   Esc'}
        $rows=@{}
        $last=@{}
        while($true){
            if($winW -ne [Console]::WindowWidth -or $winH -ne [Console]::WindowHeight){throw 'Terminal resized'}
            if($sel -lt $off){$off=$sel}elseif($sel -ge $off+$page){$off=$sel-$page+1}
            [Console]::SetCursorPosition(2,$top)
            $counter=('{0} / {1}' -f ($sel+1),$items.Count)
            Write-Host ((Format-MenuRow $title ($w-$counter.Length))+$counter) -ForegroundColor $script:terminalAccent -NoNewline
            for($r=0;$r -lt $page;$r++){
                $idx=$off+$r
                $active=$idx -eq $sel
                $id="$idx-$active"
                if($last[$r] -eq $id){continue}
                $last[$r]=$id
                $text=$items[$idx]
                $prefix=if($active){' ▸ '}else{'   '}
                if(!$rows.ContainsKey($idx)){$rows[$idx]=Format-MenuRow ('{0,2}    {1}' -f ($idx+1),$text) ($w-3)}
                $line=$prefix+$rows[$idx]
                [Console]::SetCursorPosition(2,$top+1+$r*$rowsPer)
                if($active){ Write-Host $line -NoNewline -ForegroundColor White -BackgroundColor $script:terminalSelection }
                else{
                    $color=if($text -match 'Mismatch|Client only'){'Red'}elseif($text -match 'Unknown'){'Yellow'}elseif($text -match 'MC\+Loader|Server OK'){'Green'}else{'Gray'}
                    Write-Host $line -NoNewline -ForegroundColor $color
                }
            }
            [Console]::SetCursorPosition(2,$top+$reserve-2)
            Write-Host (Format-MenuRow $hint $w) -ForegroundColor $script:terminalAccent -NoNewline
            [Console]::SetCursorPosition(0,$top+$reserve)

            if($done){break}
            $k = [Console]::ReadKey($true)
            switch ($k.Key) {
                'UpArrow'   { if ($sel -gt 0) { $sel-- } else { $sel = $items.Count - 1 } }
                'DownArrow' { if ($sel -lt $items.Count - 1) { $sel++ } else { $sel = 0 } }
                'Home'      { $sel = 0 }
                'End'       { $sel = $items.Count - 1 }
                'PageUp'    { $sel = [math]::Max(0, $sel - $page) }
                'PageDown'  { $sel = [math]::Min($items.Count - 1, $sel + $page) }
                'Enter'     { $result = $sel; $done = $true }
                'Escape'    { $result = -1; $done = $true }
                'Backspace' { $result = -1; $done = $true }
                'Q'         { $result = -1; $done = $true }
                default {
                    $ch = [string]$k.KeyChar
                    if ($ch -match '^[1-9]$' -and ([int]$ch) -le $items.Count) { $sel = [int]$ch - 1; $result = $sel; $done = $true }
                }
            }
        }
    } catch {
        $renderFailed = $true
    } finally {
        try { [Console]::CursorVisible = $true } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    }
    if ($renderFailed) { return (Menu-Plain $title $items) }
    return $result
}
function Toast($title,$text) {
    Write-Host ("  ◆  "+(Local-Label $title)) -ForegroundColor $script:terminalAccent
    Write-Host ("     "+$text) -ForegroundColor Gray
}

function Show-Title($serverCount) {
    Write-Host ''
    if($script:denseRows -or [Console]::WindowWidth -lt 48){
        Write-Host "  ◆  McLanServer   /   $script:terminalTheme" -ForegroundColor $script:terminalAccent
    }else{
        Write-Host '  ▄██████▄   ' -NoNewline -ForegroundColor $script:terminalAccent
        Write-Host 'McLanServer' -ForegroundColor White
        Write-Host '  █▀██▀▀██   ' -NoNewline -ForegroundColor $script:terminalAccent
        Write-Host "Java Edition   /   $script:terminalTheme" -ForegroundColor Gray
        Write-Host '  ▀▓▒▓▓▒▓▀   ' -NoNewline -ForegroundColor DarkYellow
        Write-Host "v$SCRIPT_VERSION" -ForegroundColor DarkGray
    }
    if ($null -ne $serverCount) {Write-Host ('  '+(Local-Label 'My servers')+'  '+$serverCount) -ForegroundColor $script:terminalAccent}
    Write-Host ''
}

function Fmt-Num($n) {
    if ($n -ge 1000000) { return ('{0:N1}M' -f ($n / 1e6)) }
    if ($n -ge 1000) { return ('{0:N0}K' -f ($n / 1e3)) }
    return "$n"
}
function Sort-Versions($list) { $list | Where-Object { $_ -match '^\d+(\.\d+)+$' } | Sort-Object { [version]$_ } -Descending }
function Short-Date($d) {
    if ($null -eq $d -or "$d" -eq '') { return '' }
    if ($d -is [datetime]) { return $d.ToString('yyyy-MM-dd') }
    if ("$d" -match '^\d{9,}$') { try { return [DateTimeOffset]::FromUnixTimeSeconds([long]$d).ToString('yyyy-MM-dd') } catch { return '' } }
    $s = "$d"; if ($s.Length -gt 10) { $s = $s.Substring(0, 10) }; return $s
}
function To-Utc($d) {
    if ($d -is [datetime]) { return $d.ToUniversalTime() }
    $st = [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal
    [datetime]::Parse("$d", [Globalization.CultureInfo]::InvariantCulture, $st)
}
function Get-McMinor($mc) { $p = "$mc" -split '\.'; if ($p.Count -ge 2) { return ($p[0] + '.' + $p[1]) }; return "$mc" }
function Test-ZipFile($path) {
    try {
        $z = [IO.Compression.ZipFile]::OpenRead($path)
        try {
            if (!$z.Entries.Count) { return $false }
            foreach ($e in $z.Entries) {
                $stream=$e.Open()
                try { $stream.CopyTo([IO.Stream]::Null) } finally { $stream.Dispose() }
            }
            return $true
        } finally { $z.Dispose() }
    } catch { Write-Log WARN "Archive check: $_"; return $false }
}

# ================================================================ JAVA
function Get-JavaMajorOf($exe) {
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try {
        $out = (& $exe -version 2>&1 | ForEach-Object { "$_" }) -join ' '
        if ($out -match 'version "(\d+)(?:\.(\d+))?') { $m = [int]$Matches[1]; if ($m -eq 1) { return [int]$Matches[2] }; return $m }
    } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } } finally { $ErrorActionPreference = $old }
    return 0
}

function Get-RequiredJava($mc) {
    if ($mc -notmatch '^1\.') { return 25 }
    $p = $mc -split '\.'
    $x = [int]$p[1]; $y = if ($p.Count -gt 2) { [int]$p[2] } else { 0 }
    if ($x -ge 21 -or ($x -eq 20 -and $y -ge 5)) { return 21 }
    if ($x -ge 17) { return 17 }
    return 8
}

function Find-JavaCandidates {
    $cacheFile = Join-Path $Base 'java-cache.json'
    if (Test-Path $cacheFile) {
        try {
            $cache = Get-Content $cacheFile -Raw | ConvertFrom-Json
            $ageH  = ((Get-Date) - [datetime]$cache.scannedAt).TotalHours
            if ($ageH -lt $Config.JavaCacheHours) {
                $valid = @($cache.paths | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
                if ($valid.Count -gt 0) { return $valid }
            }
        } catch {
            Remove-Item $cacheFile -Force -EA SilentlyContinue
        }
    }
    $list = [System.Collections.Generic.List[string]]::new()
    if ($env:JAVA_HOME) { $list.Add((Join-Path $env:JAVA_HOME 'bin\java.exe')) }
    $cmd = Get-Command java -ErrorAction SilentlyContinue
    if ($cmd) { $list.Add($cmd.Source) }
    foreach ($k in 'HKLM:\SOFTWARE\JavaSoft\JDK\*','HKLM:\SOFTWARE\JavaSoft\JRE\*','HKLM:\SOFTWARE\JavaSoft\Java Development Kit\*','HKLM:\SOFTWARE\JavaSoft\Java Runtime Environment\*') {
        Get-ItemProperty $k -ErrorAction SilentlyContinue | Where-Object { $_.JavaHome } | ForEach-Object { $list.Add((Join-Path $_.JavaHome 'bin\java.exe')) }
    }
    foreach ($k in 'HKLM:\SOFTWARE\Eclipse Adoptium\*\*\hotspot\MSI','HKLM:\SOFTWARE\Microsoft\JDK\*\hotspot\MSI','HKLM:\SOFTWARE\Eclipse Foundation\*\*\hotspot\MSI') {
        Get-ItemProperty $k -ErrorAction SilentlyContinue | Where-Object { $_.Path } | ForEach-Object { $list.Add((Join-Path $_.Path 'bin\java.exe')) }
    }
    $dirs = @()
    foreach ($r in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $r) { continue }
        foreach ($v in 'Java','Eclipse Adoptium','Microsoft','Zulu','Amazon Corretto','BellSoft','Semeru','AdoptOpenJDK','Eclipse Foundation') {
            $dirs += (Join-Path $r $v)
        }
    }
    $dirs += (Join-Path $env:USERPROFILE '.jdks')
    $dirs += (Join-Path $env:APPDATA '.minecraft\runtime')
    foreach ($pk in @(Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Packages') -Filter 'Microsoft.4297127D64EC6*' -Directory -ErrorAction SilentlyContinue)) {
        $dirs += (Join-Path $pk.FullName 'LocalCache\Local\runtime')
    }
    $dirs += (Join-Path $env:APPDATA 'PrismLauncher\java')
    $dirs += (Join-Path $env:USERPROFILE 'curseforge\minecraft\Install\runtime')
    $dirs += (Join-Path $env:LOCALAPPDATA 'Programs')
    $dirs += $RuntimeDir
    foreach ($d in $dirs) {
        if (-not (Test-Path $d)) { continue }
        Get-ChildItem -Path $d -Recurse -Depth 5 -Filter 'java.exe' -ErrorAction SilentlyContinue | ForEach-Object { $list.Add($_.FullName) }
    }
    $found = @($list | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique)
    try {
        @{ scannedAt = (Get-Date).ToString('o'); paths = $found } | ConvertTo-Json -Depth 3 | Set-Content $cacheFile -Encoding UTF8
    } catch { Write-Log 'WARN' "java-cache write failed: $($_.Exception.Message)" }
    return $found
}

function Install-BundledJava($feature) {
    $dest = Join-Path $RuntimeDir "jre-$feature"
    $exe = Join-Path $dest 'bin\java.exe'
    $zip = Join-Path $RuntimeDir "jre-$feature.zip"
    $tmp = Join-Path $RuntimeDir "tmp-$feature"
    $tips = @('Never dig straight down.','Always carry a water bucket.','Torches stop monsters.')
    Write-Host ''
    Write-Host '  ==========================================================' -ForegroundColor DarkGreen
    Write-Host ("     Crafting Java $feature ...") -ForegroundColor Green
    Write-Host '  ==========================================================' -ForegroundColor DarkGreen
    Write-Host ("  Tip: " + ($tips | Get-Random)) -ForegroundColor DarkYellow
    try {
        New-Item -ItemType Directory -Force $RuntimeDir | Out-Null
$arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'aarch64' } else { 'x64' }
        $asset = Get-Json "https://api.adoptium.net/v3/assets/latest/$feature/hotspot?architecture=$arch&image_type=jre&os=windows&vendor=eclipse" | Select-Object -First 1
        if (!$asset.binary.package.checksum) { throw 'Java checksum unavailable' }
        Download $asset.binary.package.link $zip
        Confirm-Artifact $zip $asset.binary.package.checksum
        Write-Host '  Smelting the archive...' -ForegroundColor Yellow
        if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
        if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }
        Expand-Archive -Path $zip -DestinationPath $tmp -Force
        $inner = Get-ChildItem $tmp -Directory | Select-Object -First 1
        Move-Item $inner.FullName $dest
        Remove-Item -Recurse -Force $tmp
        Remove-Item $zip -Force
    } catch { Write-Err "Could not download Java: $($_.Exception.Message)"; return $null }
    if ((Get-JavaMajorOf $exe) -le 0) { Write-Err "Downloaded Java does not run: $dest"; return $null }
    Toast 'Achievement get!' "Java $feature installed"
    return $exe
}

function Get-Java($mc) {
    $need = Get-RequiredJava $mc
    $feature = if ($need -le 8) { 8 } elseif ($need -le 17) { 17 } else { $need }
    $best = $null; $bestMajor = 999; $found = @()
    foreach ($exe in (Find-JavaCandidates)) {
        $m = Get-JavaMajorOf $exe
        if ($m -le 0) { continue }
        $found += $m
        $ok = if ($feature -eq 8) { $m -eq 8 } else { $m -ge $feature }
        if ($ok -and $m -lt $bestMajor) { $best = $exe; $bestMajor = $m }
    }
    if ($best) { return $best }
    $have = if ($found.Count -gt 0) { 'Java ' + (($found | Sort-Object -Unique) -join ', ') } else { 'none' }
    Write-Host ''
    Write-Host '  +--------------------------------------------------------+' -ForegroundColor Red
    Write-Host '  |  ERROR: Java version missing                           |' -ForegroundColor Red
    Write-Host '  +--------------------------------------------------------+' -ForegroundColor Red
    Write-Host ("  Minecraft {0} needs Java {1}{2}" -f $mc, $feature, $(if ($feature -eq 8) { '' } else { ' or newer' })) -ForegroundColor Yellow
    Write-Host "  Found: $have" -ForegroundColor Yellow
    $a = (Read-Host "  Download Java $feature now? (Y/N) - or paste path to java.exe").Trim().Trim('"')
    if ($a -match '^(y|yes)$') { return (Install-BundledJava $feature) }
    if ($a -and $a -notmatch '^(n|no)$') {
        $pth = $a
        if (Test-Path -LiteralPath $pth -PathType Container) { $pth = Join-Path $pth 'bin\java.exe' }
        if (Test-Path -LiteralPath $pth -PathType Leaf) {
            $m = Get-JavaMajorOf $pth
            $good = if ($feature -eq 8) { $m -eq 8 } else { $m -ge $feature }
            if ($good) { return $pth }
            Write-Host "  That Java is v$m, need $feature$(if ($feature -ne 8) { ' or newer' })." -ForegroundColor Yellow
        } else { Write-Host '  Path does not exist.' -ForegroundColor Yellow }
    }
    Write-Host '  Cancelled.' -ForegroundColor DarkGray
    return $null
}

# ================================================================ VERSION SOURCES
function Get-NeoMap {
    $all = (Get-JsonCached 'https://maven.neoforged.net/api/maven/versions/releases/net/neoforged/neoforge' 60).versions
    $map = @{}
    foreach ($v in $all) {
        if ($v -match '(?i)(alpha|beta|rc)') { continue }
        if ($v -notmatch '^(\d+)\.(\d+)') { continue }
        $maj = [int]$Matches[1]; $min = [int]$Matches[2]
        if ($maj -le 25) { $mc = if ($min -eq 0) { "1.$maj" } else { "1.$maj.$min" } }
        else { $mc = "$maj.$min" }
        if (-not $map.ContainsKey($mc) -or ([version]$v) -gt ([version]$map[$mc])) { $map[$mc] = $v }
    }
    return $map
}
function Get-ForgePromos { (Get-JsonCached 'https://files.minecraftforge.net/net/minecraftforge/forge/promotions_slim.json' 60).promos }

function Get-AvailableVersions($loader) {
    switch ($loader) {
        'vanilla'  { return ((Get-JsonCached 'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json' 60).versions | Where-Object { $_.type -eq 'release' }).id }
        'fabric'   { return ((Get-JsonCached 'https://meta.fabricmc.net/v2/versions/game' 60) | Where-Object { $_.stable }).version }
        'forge'    { $keys = (Get-ForgePromos).PSObject.Properties.Name; return Sort-Versions ($keys | ForEach-Object { $_ -replace '-(latest|recommended)$', '' } | Select-Object -Unique) }
        'neoforge' { return Sort-Versions ((Get-NeoMap).Keys) }
    }
}

# ================================================================ LOADER INSTALLERS
function Install-Vanilla($mc, $dir) {
    $manifest = Get-JsonCached 'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json' 60
    $entry = $manifest.versions | Where-Object { $_.id -eq $mc } | Select-Object -First 1
    if (-not $entry) { throw "Minecraft $mc not found." }
    $meta = Get-Json $entry.url
    $dl = $meta.downloads.server
    Save-FileFromUrl $dl.url $dl.sha1 (Join-Path $dir $Config.ServerJar) | Out-Null
    return 'latest'
}

function Install-Fabric($mc, $dir, $lv) {
    if (-not $lv) {
        $loaders = Get-JsonCached "https://meta.fabricmc.net/v2/versions/loader/$mc" 60
        if (-not $loaders) { throw "Fabric does not support $mc." }
        $lv = ($loaders | Where-Object { $_.loader.stable } | Select-Object -First 1).loader.version
    }
    $inst = ((Get-JsonCached 'https://meta.fabricmc.net/v2/versions/installer' 60) | Where-Object { $_.stable } | Select-Object -First 1).version
    $url = "https://meta.fabricmc.net/v2/versions/loader/$mc/$lv/$inst/server/jar"
    Save-FileFromUrl $url $null (Join-Path $dir $Config.ServerJar) -CacheKey $url | Out-Null
    return $lv
}

function Install-PackFabricApi($dir,$mc,$loaderVersion) {
    $mods=Join-Path $dir $Config.ModsDir
    $installed=@{}
    $rules=@(foreach($jar in Get-ChildItem -LiteralPath $mods -File -Filter '*.jar'){
        $zip=[IO.Compression.ZipFile]::OpenRead($jar.FullName)
        try {
            if(!$zip.GetEntry('fabric.mod.json')){continue}
            $meta=Read-ModRules $zip
            foreach($id in @($meta.Versions.Keys)+@($meta.Provided.Keys)){$installed[$id]=$true}
            foreach($rule in $meta.Rules){
                if($rule.Format -eq 'fabric' -and $rule.Kind -in 'depends','breaks' -and
                    $rule.Target -match '^(fabric|fabric-api|fabric-api-base|fabric-[a-z0-9-]+-v\d+)$'){$rule}
            }
        } finally {$zip.Dispose()}
    })
    $missing=@($rules | Where-Object {$_.Kind -eq 'depends' -and !$installed[$_.Target]})
    if(!$missing.Count){return}
    if($installed['fabric-api'] -or $installed['fabric']){
        throw "Fabric API is installed but required modules are missing: $($missing.Target -join ', '). Repair the pack before starting."
    }
    Write-Host "Checking required Fabric API for Minecraft $mc..."
    $g=[uri]::EscapeDataString("[""$mc""]")
    $l=[uri]::EscapeDataString('["fabric"]')
    $builds=Get-JsonCached "$MR/project/fabric-api/version?game_versions=$g&loaders=$l" 30
    foreach($build in ($builds | Where-Object {$_.version_type -eq 'release' -and $_.server_side -ne 'unsupported'} | Sort-Object date_published -Descending)){
        $file=$build.files | Where-Object {$_.primary -and $_.filename -match '^[a-z0-9_+.-]+\.jar$'} | Select-Object -First 1
        if(!$file -or $file.hashes.sha1 -notmatch '^[a-f0-9]{40}$'){continue}
        $tmp=Join-Path $mods ('.api-'+[guid]::NewGuid().ToString('N')+'.part')
        try {
            Save-ValidatedZipFromUrl $file.url $file.hashes.sha1 $tmp $file.url | Out-Null
            $zip=[IO.Compression.ZipFile]::OpenRead($tmp)
            try {$api=Read-ModRules $zip} finally {$zip.Dispose()}
            if(!$api.Versions['fabric-api'] -and !$api.Versions['fabric']){continue}
            $candidate=$api.Provided.Clone()
            foreach($id in $api.Versions.Keys){$candidate[$id]=$api.Versions[$id]}
            $compatible=$true
            foreach($r in $rules){
                if($installed[$r.Target]){continue}
                if(!$candidate[$r.Target]){
                    if($r.Kind -eq 'depends'){$compatible=$false}
                    continue
                }
                $hit=Test-ModRange $candidate[$r.Target] $r.Range
                if($null -eq $hit -or $hit -ne ($r.Kind -eq 'depends')){$compatible=$false;break}
            }
            foreach($r in $api.Rules){
                if($r.Target -ne 'fabricloader' -or $r.Kind -notin 'depends','breaks'){continue}
                $hit=Test-ModRange $loaderVersion $r.Range
                if($null -eq $hit -or $hit -ne ($r.Kind -eq 'depends')){$compatible=$false;break}
            }
            if(!$compatible){continue}
            $destination=Join-Path $mods $file.filename
            if([IO.File]::Exists($destination)){
                throw "Fabric API file already exists with different contents: $($file.filename)"
            }
            [IO.File]::Move($tmp,$destination)
            Write-Host "Installed required Fabric API: $($file.filename)"
            return
        } finally {if([IO.File]::Exists($tmp)){[IO.File]::Delete($tmp)}}
    }
    throw "No compatible Fabric API release for Minecraft $mc / Fabric Loader $loaderVersion. Required: $($missing.Target -join ', ')"
}


function Install-FabricApi($mc, $dir) {
    try {
        $g = [uri]::EscapeDataString("[`"$mc`"]")
        $l = [uri]::EscapeDataString('["fabric"]')
        $v = Get-JsonCached "$MR/project/fabric-api/version?game_versions=$g&loaders=$l" 30 | Select-Object -First 1
        if (-not $v) { Write-Host '  No Fabric API for this version.' -ForegroundColor Yellow; return }
        $f = $v.files | Where-Object { $_.primary } | Select-Object -First 1
        if (-not $f) { $f = $v.files | Select-Object -First 1 }
        if (-not $f) { Write-Host '  No Fabric API file available.' -ForegroundColor Yellow; return }
        $leaf = [IO.Path]::GetFileName([string]$f.filename)
        if (-not $leaf) { throw 'Fabric API returned an invalid filename.' }
        $dest = Join-Path (Join-Path $dir $Config.ModsDir) $leaf
        Save-ValidatedZipFromUrl $f.url $f.hashes.sha1 $dest $f.url | Out-Null
        Write-Host '  Fabric API installed.' -ForegroundColor Green
    } catch { Write-Host "  [!] Fabric API download failed: $($_.Exception.Message)" -ForegroundColor Yellow }
}

function Install-WithInstaller($url, $dir, $name) {
    $installer = Join-Path $dir 'installer.jar'
    try {
        Download $url $installer
        $expectedHash=$null
        try { $expectedHash=((Invoke-WebRequest -UseBasicParsing -Uri "$url.sha1" -TimeoutSec 20).Content.ToString().Trim() -split '\s+')[0] } catch { Write-Log WARN "Checksum unavailable: $_" }
        if ($expectedHash -notmatch '^[a-f0-9]{40}$') { $expectedHash=$null }
        Confirm-Artifact $installer $expectedHash
        Push-Location $dir
        try {
            $p = Start-Process -FilePath $script:Java -ArgumentList @('-jar','installer.jar','--installServer') -NoNewWindow -PassThru
            if (-not $p.WaitForExit($Config.InstallerTimeout)) {
                try { $p.Kill() } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
                throw "$name installer timed out after $([int]($Config.InstallerTimeout/1000))s."
            }

            # PowerShell sometimes returns $null for ExitCode with -PassThru.
            # Never treat $null as failure — verify via post-conditions instead.
            $exitCode = $null
            try { $exitCode = $p.ExitCode } catch { $exitCode = $null }

            $hasArgs = Get-ChildItem (Join-Path $dir 'libraries') -Recurse -Filter 'win_args.txt' -EA SilentlyContinue | Select-Object -First 1
            $hasRun  = Test-Path (Join-Path $dir 'run.bat')
            $hasJar  = Get-ChildItem $dir -File -EA SilentlyContinue |
                       Where-Object { $_.Name -match '^(forge|neoforge)-.*\.jar$' -and $_.Name -notmatch 'installer' } |
                       Select-Object -First 1
            $hasOutput = [bool]($hasArgs -or $hasRun -or $hasJar)

            if ($null -eq $exitCode) {
                # Fallback: check the installer's own log for success markers
                $installerLog = Join-Path $dir 'installer.jar.log'
                $logSuccess = $false
                if (Test-Path $installerLog) {
                    $tail = @(Get-Content $installerLog -Tail 50 -EA SilentlyContinue)
                    if (@($tail -match 'server installed successfully|You can delete this installer').Count -gt 0) {
                        $logSuccess = $true
                    }
                }
                if (-not ($logSuccess -or $hasOutput)) {
                    throw "$name installer exit code unknown and no runnable output found."
                }
                Write-Log 'WARN' "$name installer exit code unknown, but output indicates success"
            } elseif ($exitCode -ne 0) {
                throw "$name installer failed (exit $exitCode)."
            }

            if (-not $hasOutput) { throw "$name installer produced no runnable output." }
        } finally { Pop-Location }
    } finally {
        Remove-Item $installer -Force -EA SilentlyContinue
    }
}

function Install-Forge($mc, $dir, $lv) {
    $build = $lv
    if (-not $build) { $promos = Get-ForgePromos; $build = $promos."$mc-recommended"; if (-not $build) { $build = $promos."$mc-latest" } }
    if (-not $build) { throw "Forge does not support $mc." }
    $full = "$mc-$build"
    Install-WithInstaller "https://maven.minecraftforge.net/net/minecraftforge/forge/$full/forge-$full-installer.jar" $dir 'Forge'
    return $build
}

function Install-NeoForge($mc, $dir, $lv) {
    $ver = $lv
    if (-not $ver) { $ver = (Get-NeoMap)[$mc] }
    if (-not $ver) { throw "NeoForge does not support $mc." }
    Install-WithInstaller "https://maven.neoforged.net/releases/net/neoforged/neoforge/$ver/neoforge-$ver-installer.jar" $dir 'NeoForge'
    return $ver
}

function Install-Paper($mc, $dir) {
    $dest = Join-Path $dir $Config.ServerJar
    $url = $null; $build = 'latest'; $sha = $null
    try {
        $b = Get-Json "$PAPER3/versions/$mc/builds/latest"
        $d = $b.downloads.'server:default'
        if ($d -and $d.url) { $url = $d.url; $build = "$($b.id)"; $sha = $d.sha256 }
    } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    if (-not $url) {
        $bl = Get-Json "$PAPER2/versions/$mc/builds"
        $last = @($bl.builds | Where-Object { $_.channel -eq 'default' }) | Select-Object -Last 1
        if (-not $last) { $last = @($bl.builds) | Select-Object -Last 1 }
        if (-not $last) { throw "Paper has no build for $mc." }
        $build = "$($last.build)"
        $sha=$last.downloads.application.sha256
        $url = "$PAPER2/versions/$mc/builds/$build/downloads/$($last.downloads.application.name)"
    }
    if ($sha -match '^[0-9a-fA-F]{64}$') { Save-FileFromUrl $url $sha $dest | Out-Null }
    else { Save-FileFromUrl $url $null $dest -SkipSha -CacheKey $url | Out-Null }
    return $build
}

function Install-Loader($loader, $mc, $dir, $lv) {
    switch ($loader) {
        'vanilla'  { return (Install-Vanilla  $mc $dir) }
        'fabric'   { return (Install-Fabric   $mc $dir $lv) }
        'forge'    { return (Install-Forge    $mc $dir $lv) }
        'neoforge' { return (Install-NeoForge $mc $dir $lv) }
        'paper'    { return (Install-Paper    $mc $dir) }
        default    { throw "Loader '$loader' not supported." }
    }
}

# ================================================================ SERVER SETTINGS
function Read-ValidatedInt($prompt, $default, $min, $max) {
    while ($true) {
        $raw = Ask $prompt $default
        if ($raw -match '^\d+$') {
            $n = [int]$raw
            if ($n -ge $min -and $n -le $max) { return $n }
        }
        Write-Host "  [!] Enter a whole number between $min and $max." -ForegroundColor Yellow
    }
}

function Get-ServerSettings($defRam) {
    $s = @{}
    if ($Bridge) { return Get-DashboardSettings $defRam }
    $s.ram    = Read-ValidatedInt 'RAM for the server in GB' $defRam 1 64
    $s.port   = Read-ValidatedInt 'Port' "$($Config.ServerPort)" 1 65535
    $s.motd   = Ask 'Server name (MOTD)' 'LAN Server'
    if ([string]::IsNullOrWhiteSpace($s.motd)) { $s.motd = 'LAN Server' }
    $s.maxp   = Read-ValidatedInt 'Max players' '10' 1 1000
    $s.online = if ((Ask 'Allow offline (cracked) accounts? Names can be impersonated. Trusted LAN only (y/n)' 'n') -match '^(y|yes)$') { 'false' } else { 'true' }
    Write-Host "`nBy continuing you agree to the Minecraft EULA: https://aka.ms/MinecraftEULA"
    if ((Ask 'Accept EULA? (y/n)' 'y') -notmatch '^(y|yes)$') { Write-Host 'EULA not accepted.'; return $null }
    return $s
}

function Get-UniqueServerDir($base) {
    $base = ($base -replace '[^A-Za-z0-9._-]+', '-').Trim('-')
    if (-not $base) { $base = 'server' }
    if ($Bridge) {
        $base=Ask 'Server folder name' $base
        if ($base -match '^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)' -or $base -notmatch '^[a-zA-Z0-9_-][a-zA-Z0-9 _.()-]{0,62}$' -or $base.EndsWith('.')) { throw 'Use letters, numbers, spaces, dots, underscores or dashes.' }
    }
    $candidate = Join-Path $ServersDir $base
    if (-not (Test-Path -LiteralPath $candidate)) {
        return [pscustomobject]@{ Name = $base; Dir = $candidate }
    }
    Write-Host "`n  [!] Server '$base' already exists." -ForegroundColor Yellow
    $choice = Ask 'Choose: (1) auto-rename  (2) custom name  (3) cancel' '1'
    switch ($choice) {
        '1' {
            $n = 2
            while (Test-Path -LiteralPath (Join-Path $ServersDir "$base-$n")) { $n++ }
            $name = "$base-$n"
            return [pscustomobject]@{ Name = $name; Dir = (Join-Path $ServersDir $name) }
        }
        '2' {
            while ($true) {
                $custom = Ask 'New server name' ''
                if ([string]::IsNullOrWhiteSpace($custom)) { continue }
                $safe = ($custom -replace '[^A-Za-z0-9._-]+', '-').Trim('-')
                if (-not $safe) { Write-Host '  Invalid name.' -ForegroundColor Yellow; continue }
                $d = Join-Path $ServersDir $safe
                if (Test-Path -LiteralPath $d) { Write-Host "  '$safe' already exists." -ForegroundColor Yellow; continue }
                return [pscustomobject]@{ Name = $safe; Dir = $d }
            }
        }
        default { return $null }
    }
}

function Set-Props($file, $kv) {
    $lines = @()
    if (Test-Path $file) { $lines = @(Get-Content $file) } else { $lines = @('# Minecraft server properties') }
    foreach ($k in $kv.Keys) {
        $found = $false
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match ('^' + [regex]::Escape($k) + '=')) { $lines[$i] = "$k=$($kv[$k])"; $found = $true }
        }
        if (-not $found) { $lines += "$k=$($kv[$k])" }
    }
    Save-AtomicText $file (($lines -join [Environment]::NewLine)+[Environment]::NewLine)
}

function Import-ExistingServer {
    $source=[string](Ask 'Folder path of the existing server' '')
    if(!$source){return}
    $source=[IO.Path]::GetFullPath($source.Trim('"'))
    if(!(Test-Path -LiteralPath $source -PathType Container)){throw 'Server folder not found.'}
    $root=[IO.Path]::GetFullPath($ServersDir).TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
    if($source.StartsWith($root,[StringComparison]::OrdinalIgnoreCase)){throw 'This server is already in the library.'}
    $sourceInfo=Get-Item -LiteralPath $source -Force
    if($sourceInfo.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Linked folders cannot be imported.'}
    $name=($sourceInfo.Name -replace '[^A-Za-z0-9._ -]','-').Trim(' .')
    if(!$name -or $name -in '.','..'){throw 'Invalid folder name.'}
    $destination=Join-Path $ServersDir $name
    if(Test-Path -LiteralPath $destination){throw "A server named $name already exists."}
    $items=@(Get-ChildItem -LiteralPath $source -Recurse -Force -ErrorAction Stop)
    if($items.Count -gt 200000){throw 'Folder contains too many files.'}
    foreach($item in $items){if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw "Linked path cannot be imported: $($item.FullName)"}}
    $sourcePrefix=$source.TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
    $hasConfig=Test-Path -LiteralPath (Join-Path $source 'server.json') -PathType Leaf
    $cfg=$null
    if($hasConfig){
        $cfg=Get-Content -LiteralPath (Join-Path $source 'server.json') -Raw -Encoding UTF8|ConvertFrom-Json
        if($cfg.loader -notin 'vanilla','fabric','forge','neoforge','paper' -or $cfg.mc -notmatch '^\d+\.\d+(?:\.\d+)?$'){throw 'Unsupported server.json. Import a supported server folder.'}
    } else {
        if(!(Test-Path -LiteralPath (Join-Path $source $Config.ServerJar) -PathType Leaf)){throw "No server.json or $($Config.ServerJar) found. Add a server JAR first."}
        $mc=[string](Ask 'Minecraft version of this server' '')
        if($mc -notmatch '^\d+\.\d+(?:\.\d+)?$'){throw 'Invalid Minecraft version.'}
        $loaders=@('vanilla','fabric','forge','neoforge','paper')
        $selection=Menu 'Server loader' $loaders
        if($selection -lt 0){return}
        $cfg=[ordered]@{loader=$loaders[$selection];mc=$mc;loaderVersion='';ramGB=4;autoBackup=$false;autoRestart=$true;displayName=$name}
    }
    $confirm=Menu "Copy $($items.Count) items from $source into McLanServer?" @('Import a separate copy','Cancel')
    if($confirm -ne 0){return}
    $stage=Join-Path $ServersDir ('.import-'+[guid]::NewGuid().ToString('N'))
    try {
        [void][IO.Directory]::CreateDirectory($stage)
        foreach($item in $items){
            if($Bridge -and $Bridge.cancel){throw 'Import cancelled'}
            $relative=$item.FullName.Substring($sourcePrefix.Length)
            $target=Join-Path $stage $relative
            if($item.PSIsContainer){[void][IO.Directory]::CreateDirectory($target)}
            else{[void][IO.Directory]::CreateDirectory((Split-Path -Parent $target));[IO.File]::Copy($item.FullName,$target,$false)}
        }
        if(!$hasConfig){Write-Utf8NoBom (Join-Path $stage 'server.json') ($cfg|ConvertTo-Json -Depth 10)}
        [IO.Directory]::Move($stage,$destination)
        Write-Host "Imported $name as a separate server. Review its Java version and settings before starting."
    } finally {if(Test-Path -LiteralPath $stage){Remove-Item -LiteralPath $stage -Recurse -Force}}
}

function Complete-Server($dir, $loader, $mc, $lv, $s, $extra) {
    Write-Utf8NoBom (Join-Path $dir $Config.EulaFile) 'eula=true'
    Set-Props (Join-Path $dir $Config.PropsFile) ([ordered]@{
        'server-port' = $s.port; 'motd' = $s.motd; 'max-players' = $s.maxp; 'online-mode' = $s.online; 'enforce-secure-profile' = $s.online
    })
    $cfg = [ordered]@{
        loader = $loader; mc = $mc; loaderVersion = $lv; ramGB = [int]$s.ram
        autoBackup = $true; autoRestart = $true; backupKeep = 10; backupKeepLabeled = 5
        displayName = (Split-Path $dir -Leaf)
    }
    if ($extra) { foreach ($k in $extra.Keys) { $cfg[$k] = $extra[$k] } }
    $json = $cfg | ConvertTo-Json -Depth 10
    Write-Utf8NoBom (Join-Path $dir 'server.json') $json
    Toast 'Achievement get!' "Server created: $(Split-Path $dir -Leaf)"
    Write-Log 'INFO' "Server created: $dir"
}

# ================================================================ CONFIG HELPERS
function Get-Cfg($dir) { Get-Content (Join-Path $dir 'server.json') -Raw | ConvertFrom-Json }
function Get-CfgFlag($cfg, $name, $def) {
    if ($null -eq $cfg.PSObject.Properties[$name]) { return $def }
    $v = $cfg.PSObject.Properties[$name].Value
    if ($null -eq $v) { return $def }
    return $v
}
function Update-ServerJson($dir, $kv) {
    $f = Join-Path $dir 'server.json'
    $cfg = Get-Content -LiteralPath $f -Encoding UTF8 -Raw | ConvertFrom-Json
    foreach ($k in $kv.Keys) { $cfg | Add-Member -NotePropertyName $k -NotePropertyValue $kv[$k] -Force }
    $json = $cfg | ConvertTo-Json -Depth 10
    Save-AtomicText $f $json
}
function Get-Prop($file, $key, $def) {
    if (Test-Path $file) {
        foreach ($l in @(Get-Content $file)) {
            if ($l -match ('^' + [regex]::Escape($key) + '=(.*)$')) {
                $val = $Matches[1]
                # D2: don't trim MOTD (spaces meaningful)
                if ($key -ne 'motd') { $val = $val.Trim() }
                return $val
            }
        }
    }
    return $def
}

# ================================================================ PHASE 6: CRASH DIAGNOSIS
function Get-CrashSignature($dir, $since=[datetime]::MinValue) {
    $crashDir = Join-Path $dir 'crash-reports'
    $report = $null
    if (Test-Path $crashDir) {
        $report = Get-ChildItem $crashDir -Filter *.txt -File -EA SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    }
    $log = Join-Path $dir 'logs\latest.log'
    $text = ''; $src = 'none'; $path = $null
    if ($report -and $report.LastWriteTime -ge $since) {
        $text = Get-Content $report.FullName -Raw -EA SilentlyContinue; $src = 'crash-report'; $path = $report.FullName
    } elseif ((Test-Path $log) -and (Get-Item $log).LastWriteTime -ge $since) {
        $text = (Get-Content $log -Tail 5000 -EA SilentlyContinue) -join [Environment]::NewLine; $src = 'latest.log'; $path = $log
    }
    if ($text.Length -gt 1000000) { $text = $text.Substring(0,250000) + $text.Substring($text.Length-750000) }

    return [pscustomobject]@{ Source = $src; Text = $text; Path = $path }
}

function Get-CrashDiagnosis($sig, $cfg) {
    if (-not $sig -or -not $sig.Text) { return $null }
    $t = $sig.Text
    $rules = @(
        @{ P = 'java\.lang\.OutOfMemoryError|OutOfMemoryError: Java heap space'; Cause = 'The server ran out of RAM.'; Fix = 'Increase RAM in Settings -> "RAM for the server". 4-6 GB typical for modpacks, 2 GB for vanilla.'; Tag = 'out-of-memory' }
        @{ P = 'UnsupportedClassVersionError|class file version \d+\.\d+'; Cause = 'Java is too old for this Minecraft version.'; Fix = 'Launcher will offer to download correct Java next start (or install Temurin from adoptium.net).'; Tag = 'java-too-old' }
        @{ P = 'Address already in use|Failed to bind to port|BindException'; Cause = 'Port is in use by another program.'; Fix = 'Close the other server, or change port in Settings.'; Tag = 'port-in-use' }
        @{ P = 'Unable to access jarfile|Could not find or load main class'; Cause = "$($Config.ServerJar) is missing or corrupted."; Fix = "Re-run the loader from the menu (Upgrade Minecraft version re-downloads the JAR)."; Tag = 'jar-missing' }
        @{ P = 'Missing or unsupported mandatory dependencies|Mod ID: .* requires'; Cause = 'A mod requires another mod not installed.'; Fix = 'Log lists required mods. Add them via "Add mods". Fabric often needs "Fabric API".'; Tag = 'missing-dependency' }
        @{ P = 'Incompatible mod set|incompatible mods|ModResolutionException'; Cause = 'Two or more mods do not work together.'; Fix = 'Check log for "requires"/"conflicts with". Try removing last-added mod.'; Tag = 'mod-conflict' }
        @{ P = 'MixinApplyError|MixinTransformerError|Mixin apply failed'; Cause = 'A mod failed to modify game code (mixin conflict).'; Fix = 'Usually two mods touching same code, or client-only mod on server. Update via "Installed mods -> Update all".'; Tag = 'mixin-failed' }
        @{ P = 'NoSuchMethodError|NoSuchFieldError|NoClassDefFoundError'; Cause = 'A mod/plugin built for a different Minecraft or Java version.'; Fix = 'Update or remove the mod/plugin named in the log.'; Tag = 'version-mismatch' }
        @{ P = ('You need to agree to the EULA|' + [regex]::Escape($Config.EulaFile) + '.*false'); Cause = 'Minecraft EULA not accepted.'; Fix = "Set eula=true in $($Config.EulaFile)."; Tag = 'eula' }
        @{ P = 'Caused by: java\.net\.(UnknownHostException|ConnectException|SocketTimeoutException)'; Cause = 'Server could not reach remote service.'; Fix = 'Check internet. Server can run offline if online-mode=false.'; Tag = 'network' }
        @{ P = 'This server is not compatible with Minecraft|requires Minecraft \d'; Cause = 'A mod/plugin is for a different Minecraft version.'; Fix = 'Run "Upgrade Minecraft version" or remove the incompatible mod.'; Tag = 'wrong-mc-version' }
        @{ P = 'StackOverflowError|Too many levels of recursion'; Cause = 'A mod has a bug causing crash.'; Fix = 'Identify mod in stack trace and update/remove it.'; Tag = 'mod-bug' }
        @{ P = 'Exception in server tick loop'; Cause = 'Server error during tick (usually mod/plugin bug).'; Fix = 'Check "Caused by" lines below in log - names the culprit.'; Tag = 'tick-loop' }
    )
    foreach ($r in $rules) { if ($t -match $r.P) { return [pscustomobject]@{ Tag = $r.Tag; Cause = $r.Cause; Fix = $r.Fix } } }
    return $null
}

function Show-CrashDiagnosis($dir, $code, $diag, $cfg = $null) {

    Write-Host '  +----------------------------------------------------------+' -ForegroundColor Red
    Write-Host '  |  SERVER STOPPED UNEXPECTEDLY                            |' -ForegroundColor Red
    Write-Host '  +----------------------------------------------------------+' -ForegroundColor Red
    if ($diag) {
        Write-Host "  What happened : $($diag.Cause)" -ForegroundColor Yellow
        Write-Host "  What to do    : $($diag.Fix)" -ForegroundColor Green
    } else {
        Write-Host "  Exit code     : $code" -ForegroundColor Yellow
        Write-Host '  No known pattern matched. Log saved to crash-logs\.' -ForegroundColor Yellow
    }
    Write-Host ''
    Write-Host '  Useful actions:' -ForegroundColor Cyan
    Write-Host '    1) Open crash-logs folder' -ForegroundColor White
    Write-Host '    2) Open logs\latest.log' -ForegroundColor White
    Write-Host '    3) Re-check diagnosis now' -ForegroundColor White
    Write-Host '    Enter) Continue' -ForegroundColor DarkGray
    $c = Read-Host '  Choice'
    switch ($c.Trim()) {
        '1' { Start-Process (Join-Path $dir 'crash-logs') -EA SilentlyContinue }
        '2' { $l = Join-Path $dir 'logs\latest.log'; if (Test-Path $l) { Start-Process notepad.exe $l } }
        '3' {
            $newSig = Get-CrashSignature $dir $started
            $newDiag = Get-CrashDiagnosis $newSig $cfg
            Show-CrashDiagnosis $dir $code $newDiag $cfg
        }
    }
}

# ================================================================ MODPACKS: Modrinth
function Fmt-Loader($l) {
    switch -Regex ("$l".ToLower()) {
        '^neoforge$' { return 'NeoForge' }; '^forge$' { return 'Forge' }; '^fabric$' { return 'Fabric' }; '^quilt$' { return 'Quilt' }; default { return '' }
    }
}

function Test-ServerSideEnv($client, $server) {
    return "$server".Trim() -ne 'unsupported'

}

function Get-SearchName([string]$text) {
    return (($text.Normalize().ToLowerInvariant() -replace '[\s_\-\p{Pd}]+',' ').Trim())
}
function Get-SearchSlug([string]$text) {
    return (((Get-SearchName $text) -replace '[^a-z0-9 ]','') -replace ' +','-').Trim('-')
}
function Get-SearchRank($hit,$term) {
    $name=Get-SearchName $hit.Title
    if($name -eq $term){return 0}
    if($hit.Slug -and (Get-SearchName $hit.Slug) -eq $term){return 1}
    if($name.StartsWith($term,[StringComparison]::Ordinal)){return 2}
    if($name.Contains($term)){return 3}
    return 4
}
function Sort-ProjectHits($list,$text,$preferSimilar=$true) {
    $term=Get-SearchName $text
    if(!$term){return $list}
    $seen=@{}
    $groups=@{0=@();1=@();2=@();3=@();4=@()}
    foreach($hit in $list){
        if(!$hit){continue}
        $key="$($hit.Source)/$($hit.Id)"
        if($seen[$key]){continue}
        $seen[$key]=$true
        $rank=Get-SearchRank $hit $term
        if(!$preferSimilar -and $rank -gt 1){$rank=2}
        $groups[$rank]+=$hit
    }
    foreach($n in 0..4){foreach($hit in $groups[$n]){$hit}}
}

function Mr-Search($query, $mcv, $limit) {
    $f = '["project_type:modpack"]'
    if ($mcv) { $f += ",[`"versions:$mcv`"]" }
    $f += ',["server_side:required","server_side:optional"]'
    $facets = [uri]::EscapeDataString("[$f]")
    $q = [uri]::EscapeDataString($query)
    $index = if ($query) { 'relevance' } else { 'downloads' }
    $r = Get-JsonCached "$MR/search?query=$q&facets=$facets&limit=$limit&index=$index" 30
    $vmap = @{}
    $vids = @($r.hits | Where-Object { $_.latest_version } | ForEach-Object { $_.latest_version })
    if ($vids.Count -gt 0) {
        try {
            $arr = '[' + (($vids | ForEach-Object { '"' + $_ + '"' }) -join ',') + ']'
            foreach ($v in @(Get-Json "$MR/versions?ids=$([uri]::EscapeDataString($arr))")) { $vmap[$v.id] = $v }
        } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    }
    foreach ($h in $r.hits) {
        $v = $vmap[$h.latest_version]
        $label = if ($v -and $v.version_number) { 'v' + ($v.version_number -replace '^[vV]', '') } else { '' }
        $parts = @()
        if ($label) { $parts += $label }
        if ($v) { $parts += "MC $($v.game_versions | Select-Object -Last 1)" }
        $ln = (@($v.loaders | Where-Object { $_ } | ForEach-Object { Fmt-Loader $_ } | Where-Object { $_ } | Select-Object -Unique)) -join '/'
        if ($ln) { $parts += $ln }
        [pscustomobject]@{ Source = 'Modrinth'; Id = $h.project_id; Icon=$h.icon_url; Summary=$h.description; Slug = $h.slug; Title = $h.title; Downloads = [long]$h.downloads; Info = ($parts -join ' | ') }
    }
}

function Get-ModrinthArchive($projectId, $title, $versionSpec) {
    # Fetch full project metadata for the information panel.
    $proj = $null
    try { $proj = Get-Json "$MR/project/$projectId" } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }

    $raw = Get-Json "$MR/project/$projectId/version"
    $vs = @($raw)
    # PowerShell 5.1 can wrap a JSON array in an extra array layer.
    while ($vs.Count -eq 1 -and $vs[0] -is [array]) { $vs = @($vs[0]) }
    if ($vs.Count -eq 0) { Write-Host '  No versions.' -ForegroundColor Yellow; return $null }

    # A supplied versionSpec is used by automatic dependency installation.
    if ($versionSpec) {
        $v = $vs | Where-Object { $_.id -eq $versionSpec -or $_.version_number -eq $versionSpec } | Select-Object -First 1
        if ($v) { return (Download-ModrinthVersion $v $title) }
    }

    # Display project details before asking the user to choose a version.
    if ($proj) {
        $loaders = @($vs | ForEach-Object { @($_.loaders) } | Where-Object { $_ } | Select-Object -Unique) -join ', '
        $mcs = @($vs | ForEach-Object { @($_.game_versions) } | Where-Object { $_ } | Select-Object -Unique | Sort-Object -Descending) -join ', '
        Show-PackInfo ([pscustomobject]@{
            Id = $projectId
            Title = $proj.title
            Author = $null
            Downloads = $proj.downloads
            Updated = (Short-Date $proj.updated)
            Link = "https://modrinth.com/modpack/$($proj.slug)"
            Desc = $proj.description
            Loaders = $loaders
            McVersions = $mcs
        }) 'Modrinth'
    }

    # Show all versions, newest first as returned by Modrinth.
    $list = @($vs)
    $labels = @($list | ForEach-Object {
        $verNum = if ($_.version_number -is [array]) { ($_.version_number -join ', ') } else { "$($_.version_number)" }
        $loaderLabel = if ($_.loaders -is [array]) { (@($_.loaders) | Select-Object -Unique) -join '/' } else { "$($_.loaders)" }
        $mcList = if ($_.game_versions -is [array]) { (@($_.game_versions) | Select-Object -Last 3) -join ', ' } else { "$($_.game_versions)" }
        $badge = ''
        if ($_.version_type -and "$($_.version_type)" -ne 'release') { $badge = " [$($_.version_type)]" }
        $date = ''
        if ($_.date_published) { try { $date = ([datetime]$_.date_published).ToString('yyyy-MM-dd') } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } } }
        '{0}{1}  |  {2}  |  MC {3}  |  {4}' -f $verNum, $badge, $loaderLabel, $mcList, $date
    })
    if ($labels.Count -gt 0) { $labels[0] = $labels[0] + '   <- newest' }
    $i = Menu "Select version '$title'" $labels
    if ($i -lt 0) { return $null }
    return (Download-ModrinthVersion $list[$i] $title)
}

function Download-ModrinthVersion($v, $title) {
    $vFiles = @($v.files)
    $file = $vFiles | Where-Object { $_.primary } | Select-Object -First 1
    if (-not $file) { $file = $vFiles | Select-Object -First 1 }
    if (-not $file) { Write-Host '  [!] No files.' -ForegroundColor Yellow; return $null }

    $verLabel = if ($v.version_number -is [array]) { ($v.version_number -join ', ') } else { "$($v.version_number)" }
    Write-Host "`nDownloading '$title' $verLabel ..." -ForegroundColor Cyan
    Write-Host ("  Minecraft : {0}" -f (($v.game_versions | Select-Object -Last 1))) -ForegroundColor DarkGray
    Write-Host ("  Loaders   : {0}" -f ((@($v.loaders)) -join ', ')) -ForegroundColor DarkGray
    $dest = New-TempPath '.mrpack'
    Download $file.url $dest
    Confirm-Artifact $dest $file.hashes.sha1
    $script:packRef=@{path=$dest;id=$v.project_id;icon=$(if($script:selectedPackImage.id -ceq [string]$v.project_id){$script:selectedPackImage.icon});version=$v.id;label=$v.version_number}
    return $dest
}

# ================================================================ MODPACKS: CurseForge
function Save-CfKeyFile($key) {
    try {
        if ($Config.CfKeyPlaintext) {
            Write-Utf8NoBom $CfKeyFile $key
        } else {
            $enc = ConvertTo-SecureString -String $key -AsPlainText -Force | ConvertFrom-SecureString
            Write-Utf8NoBom $CfKeyFile $enc
        }
        # Harden ACL: current user only
        try {
            $acl = Get-Acl $CfKeyFile
            $acl.SetAccessRuleProtection($true, $false)
            $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($user, 'FullControl', 'Allow')
            $acl.SetAccessRule($rule)
            Set-Acl $CfKeyFile $acl
        } catch { Write-Log 'WARN' "CfKey ACL hardening failed: $($_.Exception.Message)" }
        return $true
    } catch {
        Write-Err "Failed to save CfKey: $($_.Exception.Message)"
        return $false
    }
}

function Test-CfKey($k) {
    if (-not $k) { return $false }
    if ($script:CfKeyValid -and $script:CfKeyValid.Key -eq $k) {
        $age = ((Get-Date) - $script:CfKeyValid.CheckedAt).TotalMinutes
        if ($age -lt $Config.CfKeyTtlMinutes) { return $script:CfKeyValid.Valid }
    }
    $ok = $false
    try { Get-Json "$CF/games/432" @{ 'x-api-key' = $k; 'Accept' = 'application/json' } | Out-Null; $ok = $true }
    catch { $ok = $false }
    $script:CfKeyValid = [pscustomobject]@{ Key = $k; Valid = $ok; CheckedAt = Get-Date }
    return $ok
}

function Read-CfKeyFile {
    if (-not (Test-Path $CfKeyFile)) { return $null }
    try {
        $raw = (Get-Content $CfKeyFile -Raw).Trim()
        if (-not $raw) { return $null }

        # F3: Windows DPAPI blobs start with this marker. If decryption fails,
        # do not reinterpret the encrypted blob as a plaintext API key.
        if ($raw -match '^01000000d08c9ddf') {
            try {
                $sec = ConvertTo-SecureString $raw
                $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
                try {
                    return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
                } finally {
                    [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
                }
            } catch {
                Write-Log 'WARN' "CfKey DPAPI decrypt failed; key must be entered again"
                return $null
            }
        }

        # Legacy: plaintext (pre-F3 file format)
        if ($raw -match '^[A-Za-z0-9-]{20,}$') {
            Write-Host '  [note] Upgrading plaintext CfKey to DPAPI-encrypted...' -ForegroundColor DarkGray
            [void](Save-CfKeyFile $raw)
            return $raw
        }
    } catch {
        Write-Log 'WARN' "CfKey read failed: $($_.Exception.Message)"
    }
    return $null
}

function Ensure-CfKey {
    if (-not $script:CfKey) { $script:CfKey = Read-CfKeyFile }
    if ($script:CfKey -and (Test-CfKey $script:CfKey)) { return $script:CfKey }
    Write-Host ''
    Write-Host '  CurseForge needs a FREE API key.' -ForegroundColor Yellow
    Write-Host '  1) Open https://console.curseforge.com/ and sign in' -ForegroundColor Yellow
    Write-Host '  2) Go to "API keys" and copy your key' -ForegroundColor Yellow
    Write-Host '  (saved locally in curseforge-api-key.txt)' -ForegroundColor DarkGray
    $secret = Read-Host 'CurseForge API key' -AsSecureString
    $k = ([Net.NetworkCredential]::new('', $secret)).Password.Trim()
    if (-not $k) { return $null }
    if (-not (Test-CfKey $k)) { Write-Host '  [!] Key rejected.' -ForegroundColor Red; return $null }
    if (-not (Save-CfKeyFile $k)) { return $null }
    $script:CfKey = $k
    $script:CfKeyValid = [pscustomobject]@{ Key = $k; Valid = $true; CheckedAt = Get-Date }
    return $k
}

function Cf-Get($path) { Get-Json "$CF$path" @{ 'x-api-key' = $script:CfKey; 'Accept' = 'application/json' } }

function Cf-Search($query, $mcv, $limit, $slug) {
    $u = "/mods/search?gameId=432&classId=4471&pageSize=$limit&sortOrder=desc"
    if ($slug) { $u += '&slug=' + [uri]::EscapeDataString($slug) }
    elseif ($query) { $u += '&sortField=1&searchFilter=' + [uri]::EscapeDataString($query) }
    else { $u += '&sortField=2' }
    if ($mcv) { $u += "&gameVersion=$mcv" }
    $r = Cf-Get $u
    foreach ($m in $r.data) {
        $info = ''
        $lf = @($m.latestFiles | Sort-Object { [datetime]$_.fileDate } -Descending) | Select-Object -First 1
        if ($lf) {
            $label = "$($lf.displayName)"; if ($label.Length -gt 38) { $label = $label.Substring(0, 38) }
            $mcv1 = @($lf.gameVersions | Where-Object { $_ -match '^\d+\.\d+' }) | Select-Object -First 1
            $parts = @($label)
            if ($mcv1) { $parts += "MC $mcv1" }
            $info = ($parts -join ' | ')
        }
        [pscustomobject]@{ Source = 'CurseForge'; Id = $m.id; Icon=$(if($m.logo.thumbnailUrl){$m.logo.thumbnailUrl}else{$m.logo.url}); Summary=$m.summary; Score=$m.rating; Slug = $m.slug; Title = $m.name; Downloads = [long]$m.downloadCount; Info = $info }
    }
}

function Get-CfDownloadUrl($modId, $f) {
    if ($f.downloadUrl) { return $f.downloadUrl }
    $id = [long]$f.id
    return ('https://mediafilez.forgecdn.net/files/{0}/{1}/{2}' -f [math]::Floor($id / 1000), ($id % 1000), $f.fileName)
}

function Get-CfArchive($modId, $title, $fileId) {
    # Fetch full project metadata for the information panel.
    $proj = $null
    try { $proj = (Cf-Get "/mods/$modId").data } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }

    # Fetch recent files and sort newest first. Keep fileId support for automatic dependencies.
    $files = @()
    try {
        $allFiles=@()
        do {
            $offset=$allFiles.Count
            $page=Cf-Get "/mods/$modId/files?pageSize=50&index=$offset"
            if(!$page.data -or ($offset -and $page.data[0].id -in $allFiles.id)){break}
            $allFiles+=@($page.data)
        }while($allFiles.Count -lt [int]$page.pagination.totalCount -and !$fileId)
        $response=@{data=$allFiles}
        $files = @($response.data | Sort-Object { try { [datetime]$_.fileDate } catch { [datetime]::MinValue } } -Descending)
    } catch {
        Write-Host ("  [!] Could not load CurseForge files: {0}" -f $_.Exception.Message) -ForegroundColor Yellow
        return $null
    }
    if ($files.Count -eq 0) { Write-Host '  No files.' -ForegroundColor Yellow; return $null }

    # A specified file ID is used by automatic dependency installation; do not show a picker.
    if ($fileId) {
        $f = $files | Where-Object { "$($_.id)" -eq "$fileId" } | Select-Object -First 1
        if (-not $f) {
            try { $f = (Cf-Get "/mods/$modId/files/$fileId").data } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
        }
        if ($f) { return (Download-CfVersion $modId $f $title) }
    }

    # Display project details before asking the user to choose a file version.
    if ($proj) {
        $allMc = @($files | ForEach-Object { @($_.gameVersions) } | ForEach-Object { $_ } |
            Where-Object { $_ -match '^\d+\.\d+' } | Select-Object -Unique | Sort-Object -Descending)
        $author = @($proj.authors | Select-Object -First 1 | ForEach-Object { $_.name }) -join ', '
        Show-PackInfo ([pscustomobject]@{
            Id = $modId
            Title = $proj.name
            Author = $author
            Downloads = $proj.downloadCount
            Updated = (Short-Date $proj.dateModified)
            Link = $proj.links.websiteUrl
            Desc = $proj.summary
            McVersions = $allMc
        }) 'CurseForge'
    }

    # Build a readable picker with all returned releases.
    $list = @($files)
    $labels = @($list | ForEach-Object {
        $type = switch ([int]$_.releaseType) { 1 {'RELEASE'} 2 {'BETA'} 3 {'ALPHA'} default {'?'} }
        $date = if ($_.fileDate) { try { ([datetime]$_.fileDate).ToString('yyyy-MM-dd') } catch { '?' } } else { '?' }
        $mcs = (@($_.gameVersions | Where-Object { $_ -match '^\d+\.\d+' } | Select-Object -First 3) -join ', ')
        $name = [string]$_.displayName
        if ($name.Length -gt 40) { $name = $name.Substring(0,37) + '...' }
        '{0}  |  [{1}]  |  MC {2}  |  {3}' -f $name, $type, $mcs, $date
    })
    if ($labels.Count -gt 0) { $labels[0] = $labels[0] + '   <- newest' }
    $i = Menu "Select version '$title'" $labels
    if ($i -lt 0) { return $null }
    return (Download-CfVersion $modId $list[$i] $title)
}

function Download-CfVersion($modId, $f, $title) {
    if (-not $f) { Write-Host '  [!] No file selected.' -ForegroundColor Yellow; return $null }
    Write-Host "`nDownloading '$title' $($f.displayName) ..." -ForegroundColor Cyan
    $mcVersions = @($f.gameVersions | Where-Object { $_ -match '^\d+\.\d+' } | Select-Object -First 3)
    Write-Host ("  Minecraft : {0}" -f ($mcVersions -join ', ')) -ForegroundColor DarkGray
    $dest = New-TempPath '.zip'
    try {
        $url = Get-CfDownloadUrl $modId $f
        if (-not $url) { throw 'CurseForge did not provide a download URL.' }
        Download $url $dest
        Confirm-Artifact $dest ($f.hashes | Where-Object algo -eq 1 | Select-Object -First 1).value
        $script:packRef=@{path=$dest;id=$modId;icon=$(if($script:selectedPackImage.id -ceq [string]$modId){$script:selectedPackImage.icon});version=$f.id;label=$f.displayName}
        return $dest
    } catch {
        if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue }
        Write-Host ("  [!] Download failed: {0}" -f $_.Exception.Message) -ForegroundColor Red
        return $null
    }
}

# ================================================================ MODPACK PICKERS
function Show-PackInfo($project, $source) {
    # Enrich the selected search result with full project metadata when possible.
    try {
        if ($source -eq 'Modrinth' -and $project.Id) {
            $details = Get-Json "$MR/project/$($project.Id)"
            if ($details) {
                $project.Updated = Short-Date $details.updated
                $project.Link = "https://modrinth.com/modpack/$($details.slug)"
                $project.Desc = $details.description
                try {
                    $team = Get-Json "$MR/team/$($details.team)"
                    $owners = @($team | Where-Object { $_.role -eq 'Owner' } | ForEach-Object { $_.user.username })
                    if ($owners.Count -gt 0) { $project.Author = $owners -join ', ' }
                } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
                try {
                    $versions = @(Get-Json "$MR/project/$($project.Id)/version")
                    $project.McVersions = @($versions | ForEach-Object { $_.game_versions } | ForEach-Object { $_ } | Where-Object { $_ } | Select-Object -Unique)
                    $project.Loaders = @($versions | ForEach-Object { $_.loaders } | ForEach-Object { $_ } | Where-Object { $_ } | Select-Object -Unique | ForEach-Object { Fmt-Loader $_ })
                } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
            }
        } elseif ($source -eq 'CurseForge' -and $project.Id) {
            $details = (Cf-Get "/mods/$($project.Id)").data
            if ($details) {
                $project.Author = (@($details.authors | ForEach-Object { $_.name } | Where-Object { $_ }) -join ', ')
                $project.Updated = Short-Date $details.dateModified
                $project.Link = $details.links.websiteUrl
                $project.Desc = $details.summary
                $files = @($details.latestFiles)
                $project.McVersions = @($files | ForEach-Object { $_.gameVersions } | ForEach-Object { $_ } | Where-Object { $_ -match '^\d+\.\d+(\.\d+)?$' } | Select-Object -Unique)
                $project.Loaders = @($files | ForEach-Object { $_.gameVersions } | ForEach-Object { $_ } | Where-Object { $_ -match '^(Forge|Fabric|NeoForge|Quilt)$' } | Select-Object -Unique)
            }
        }
    } catch { Write-Log 'WARN' "Could not load full modpack info for '$($project.Title)': $($_.Exception.Message)" }

    Write-Host ''
    Write-Host ('  ===== {0} [{1}] =====' -f $project.Title, $source) -ForegroundColor Yellow
    if ($project.Author)       { Write-Host "  Author     : $($project.Author)" }
    if ($project.Downloads -gt 0) { Write-Host ('  Downloads  : {0}' -f (Fmt-Num $project.Downloads)) }
    if ($project.Updated)      { Write-Host "  Updated    : $($project.Updated)" }
    if ($project.Link)         { Write-Host "  Page       : $($project.Link)" }
    if ($project.Desc)         { Write-Host "  About      : $($project.Desc)" -ForegroundColor Gray }
    if ($project.Loaders)      { Write-Host "  Loaders    : $(@($project.Loaders) -join ', ')" }
    if ($project.McVersions)   { Write-Host "  MC support : $(@($project.McVersions) -join ', ')" }
    Write-Host ''
}

function Format-Hit($h) {
    $info = if ($h.Info) { "  -  $($h.Info)" } else { '' }
    '{0,-12} {1}{2}   ({3} downloads)' -f "[$($h.Source)]", $h.Title, $info, (Fmt-Num $h.Downloads)
}

function Show-Art($hit){
  $icon=$hit.Icon
  if(!$icon){$icon=$hit.icon_url}
  if(!$icon){$icon=$hit.logo.thumbnailUrl}
  if(!$icon){$icon=$hit.logo.url}
  if(!$icon){$icon=$hit.avatarUrl}
  $name=if($hit.Title){$hit.Title}else{$hit.name}
  $script:selectedPackImage=@{id=[string]$hit.Id;icon=[string]$icon}
  if($Bridge){
   $Bridge.art=@{Icon=[string]$icon;Title=[string]$name;Source=[string]$hit.Source}
 }
}
function Get-PackArchive($hit) {
    Show-Art $hit
    Show-PackInfo $hit $hit.Source
    if ($hit.Source -eq 'Modrinth') { return (Get-ModrinthArchive $hit.Id $hit.Title $null) }
    return (Get-CfArchive $hit.Id $hit.Title $null)
}

function Browse-Modrinth {
    try {
        $hits = @(Mr-Search '' '' 20)
        if ($hits.Count -eq 0) { Write-Host 'No modpacks.' -ForegroundColor Yellow; return $null }
        if($Bridge){$Bridge.art=$null;$script:cards=@($hits|Select-Object Icon,Summary,Downloads,Score)}
        $i = Menu 'Modrinth - most downloaded modpacks' ($hits | ForEach-Object { Format-Hit $_ })
        if ($i -lt 0) { return $null }
        return (Get-PackArchive $hits[$i])
    } catch { Write-Host "  [!] $($_.Exception.Message)" -ForegroundColor Red; return $null }
}

function Browse-CurseForge {
    try {
        if (-not (Ensure-CfKey)) { return $null }
        $hits = @(Cf-Search '' '' 20 $null)
        if ($hits.Count -eq 0) { Write-Host 'No modpacks.' -ForegroundColor Yellow; return $null }
        if($Bridge){$Bridge.art=$null;$script:cards=@($hits|Select-Object Icon,Summary,Downloads,Score)}
        $i = Menu 'CurseForge - popular modpacks' ($hits | ForEach-Object { Format-Hit $_ })
        if ($i -lt 0) { return $null }
        return (Get-PackArchive $hits[$i])
    } catch { Write-Host "  [!] $($_.Exception.Message)" -ForegroundColor Red; return $null }
}

function Search-Packs {
    $q = ([string](Ask 'Modpack name to search' '')).Trim()
    if (-not $q) { return $null }
    $res = @()
    try { $res += @(Mr-Search $q '' 10) } catch { Write-Host "  [!] Modrinth: $($_.Exception.Message)" -ForegroundColor Yellow }
    if (-not $script:CfKey) { $script:CfKey = Read-CfKeyFile }
    if ($script:CfKey) {
        try { $res += @(Cf-Search $q '' 10 $null) } catch { Write-Host "  [!] CurseForge: $($_.Exception.Message)" -ForegroundColor Yellow }
    } else { Write-Host '  (CurseForge skipped - no API key)' -ForegroundColor DarkGray }
    $slug=Get-SearchSlug $q
    if($script:CfKey -and $slug -and !($res | Where-Object {$_.Source -eq 'CurseForge' -and $_.Slug -eq $slug})){
        try { $res+=@(Cf-Search '' '' 1 $slug) } catch { Write-Verbose 'Exact pack lookup unavailable' }
    }
    $res=@(Sort-ProjectHits $res $q)
    if ($res.Count -eq 0) { Write-Host "Nothing found for '$q'." -ForegroundColor Yellow; return $null }
        if($Bridge){$Bridge.art=$null;$script:cards=@($res|Select-Object Icon,Summary,Downloads,Score)}
    $i = Menu "Results for '$q'" ($res | ForEach-Object { Format-Hit $_ })
    if ($i -lt 0) { return $null }
    try { return (Get-PackArchive $res[$i]) } catch { Write-Host "  [!] $($_.Exception.Message)" -ForegroundColor Red; return $null }
}

function Resolve-PackLink {
    $in = (Read-Host "`nPaste a modpack link, direct .mrpack/.zip URL, or local file path").Trim().Trim('"')
    if (-not $in) { return $null }
    try {
        if (Test-Path -LiteralPath $in -PathType Leaf) { return $in }
        if ($in -match 'modrinth\.com/modpack/([^/?#]+)(?:/version/([^/?#]+))?') {
            $slug = $Matches[1]; $ver = $Matches[2]
            $p = Get-Json "$MR/project/$slug"
            Show-Art $p; return (Get-ModrinthArchive $p.id $p.title $ver)
        }
        if ($in -match 'curseforge\.com/minecraft/modpacks/([^/?#]+)') {
            $slug = $Matches[1]; $fid = $null; if ($in -match '/files/(\d+)') { $fid = $Matches[1] }
            if (-not (Ensure-CfKey)) { return $null }
            $hit = @(Cf-Search '' '' 1 $slug) | Select-Object -First 1
            if (-not $hit) { Write-Host "  Not found on CurseForge." -ForegroundColor Red; return $null }
            Show-Art $hit; return (Get-CfArchive $hit.Id $hit.Title $fid)
        }
        if ($in -match '^https?://') {
            $ext = if ($in -match '\.mrpack($|\?)') { '.mrpack' } else { '.zip' }
            $dest = New-TempPath $ext
            Download $in $dest
            Confirm-Artifact $dest $null
            return $dest
        }
    } catch { Write-Host "  [!] $($_.Exception.Message)" -ForegroundColor Red }
    return $null
}

# ================================================================ MODPACK INSTALL
function Read-PackInfo($x) {
    $mrFile = Join-Path $x 'modrinth.index.json'
    $cfFile = Join-Path $x 'manifest.json'
    if (Test-Path $mrFile) {
        try { $j = Get-Content $mrFile -Raw -Encoding UTF8 | ConvertFrom-Json }
        catch { Write-Err "Corrupt modrinth.index.json: $mrFile"; return $null }
        $d = $j.dependencies
        $loader = $null; $lv = $null
        if ($d.'fabric-loader') { $loader = 'fabric'; $lv = $d.'fabric-loader' }
        elseif ($d.neoforge) { $loader = 'neoforge'; $lv = $d.neoforge }
        elseif ($d.forge) { $loader = 'forge'; $lv = $d.forge }
        elseif ($d.'quilt-loader') { $loader = 'quilt'; $lv = $d.'quilt-loader' }
        return [pscustomobject]@{ Kind = 'modrinth'; Name = $j.name; Mc = $d.minecraft; Loader = $loader; LoaderVer = $lv; Json = $j; Overrides = @('overrides', 'server-overrides') }
    }
    if (Test-Path $cfFile) {
        try { $j = Get-Content $cfFile -Raw -Encoding UTF8 | ConvertFrom-Json }
        catch { Write-Err "Corrupt manifest.json: $cfFile"; return $null }
        if (-not $j.minecraft) { return $null }
        $ml = @($j.minecraft.modLoaders) | Where-Object { $_.primary } | Select-Object -First 1
        if (-not $ml) { $ml = @($j.minecraft.modLoaders) | Select-Object -First 1 }
        $loader = $null; $lv = $null
        if ($ml -and $ml.id -match '^([a-z]+)-(.+)$') { $loader = $Matches[1]; $lv = $Matches[2] }
        $ov = if ($j.overrides) { $j.overrides } else { 'overrides' }
        return [pscustomobject]@{ Kind = 'curseforge'; Name = $j.name; Mc = $j.minecraft.version; Loader = $loader; LoaderVer = $lv; Json = $j; Overrides = @($ov) }
    }
    return $null
}

function Copy-Overrides($src, $dir) {
    if (-not (Test-Path $src)) { return }
    $skip = 'resourcepacks','shaderpacks','options.txt','optionsof.txt','optionsshaders.txt','servers.dat'
    Get-ChildItem $src -Force | Where-Object { $skip -notcontains $_.Name } | ForEach-Object { Copy-Item $_.FullName $dir -Recurse -Force }
}

# Phase 3.1: pre-filter client-focused mods (server=optional + client=required)
function Install-ModrinthFiles($info, $dir) {
    $all = @($info.Json.files)
    $files = @($all | Where-Object {
        $env = $_.env
        if ($env) {
            if ($env.server -eq 'unsupported') { return $false }
            if ($env.client -eq 'required' -and $env.server -ne 'required') { return $false }
        }
        $_.path -notmatch '^(resourcepacks|shaderpacks)/'
    })
    $failed = @()
    $root = [IO.Path]::GetFullPath($dir).TrimEnd('\') + '\'
    $queue = @(); $idx = 0; $cacheHits = 0; $cacheBytesSaved = 0L; $rejected = 0
    Write-Host "`nChecking cache for $($files.Count) files..." -ForegroundColor DarkGray
    $checked = 0
    foreach ($f in $files) {
        $checked++
        if ($checked % 100 -eq 0) { Write-Progress -Activity 'Cache pre-check' -Status "$checked / $($files.Count)" -PercentComplete (100 * $checked / [math]::Max(1,$files.Count)) }
        $full = [IO.Path]::GetFullPath((Join-Path $dir ($f.path -replace '/', '\')))
        if (-not $full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { $failed += $f.path; $rejected++; Write-Log 'WARN' "Rejected Modrinth pack path traversal: $($f.path)"; continue }
        $filename = Split-Path $full -Leaf
        $sha1 = [string]$f.hashes.sha1
        if ($sha1 -match '^[0-9a-fA-F]{40}$') {
            $cachePath = Join-Path $CacheFiles "$($sha1.ToLowerInvariant())\$filename"
            if (Test-Path -LiteralPath $cachePath) {
                try {
                    if ((Get-FileHash -LiteralPath $cachePath -Algorithm SHA1 -ErrorAction Stop).Hash.ToLowerInvariant() -eq $sha1.ToLowerInvariant()) {
                        Link-CachedFile $cachePath $full
                        $cacheHits++; $cacheBytesSaved += (Get-Item -LiteralPath $cachePath).Length
                        continue
                    }
                } catch { Write-Log 'WARN' "Modrinth cache validation '$filename': $($_.Exception.Message)" }
                Remove-Item -LiteralPath $cachePath -Force -ErrorAction SilentlyContinue
            }
        }
        $idx++
        $queue += @{ Index=$idx; Url=@($f.downloads)[0]; Sha1=$sha1; Filename=$filename; Full=$full; Path=$f.path; Data=$f }
    }
    Write-Progress -Activity 'Cache pre-check' -Completed
    Write-Host ("  Cache hit: {0}/{1} ({2:N1} MB saved)." -f $cacheHits, ($files.Count - $rejected), ($cacheBytesSaved / 1MB)) -ForegroundColor Green
    Write-Host "`nDownloading $($queue.Count) server-side files ($($all.Count - $files.Count) client-only/focused skipped) ..." -ForegroundColor Cyan
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $results = if ($queue.Count) { @(Invoke-BulkDownload $queue $Config.ParallelDownloads) } else { @() }
    $done = 0
    foreach ($r in $results) {
        $item = $queue | Where-Object { $_.Index -eq $r.Index } | Select-Object -First 1
        if (-not $r.Ok) { $failed += "$($item.Path): $($r.Err)"; Remove-Item $r.Tmp -Force -EA SilentlyContinue; continue }
        try {
            $actual = (Get-FileHash -LiteralPath $r.Tmp -Algorithm SHA1).Hash.ToLowerInvariant()
            if ($item.Sha1 -notmatch '^[0-9a-fA-F]{40}$' -or !$item.Sha1) { Confirm-Artifact $r.Tmp $null }
            if ($item.Sha1 -and $actual -ne $item.Sha1.ToLowerInvariant()) { throw "hash mismatch (expected $($item.Sha1), got $actual)" }
            $cachePath = Join-Path $CacheFiles "$actual\$($item.Filename)"
            New-Item -ItemType Directory -Force (Split-Path $cachePath) | Out-Null
            $valid = $false
            if (Test-Path -LiteralPath $cachePath) { try { $valid = ((Get-FileHash -LiteralPath $cachePath -Algorithm SHA1).Hash.ToLowerInvariant() -eq $actual) } catch { Write-Log 'WARN' "Modrinth post-download cache validation: $($_.Exception.Message)" } }
            if (-not $valid) { Remove-Item $cachePath -Force -EA SilentlyContinue; Move-Item $r.Tmp $cachePath -Force } else { Remove-Item $r.Tmp -Force -EA SilentlyContinue }
            Link-CachedFile $cachePath $item.Full; $done++
        } catch { $failed += "$($item.Path): $($_.Exception.Message)"; Remove-Item $item.Full,$r.Tmp -Force -EA SilentlyContinue }
    }
    $sw.Stop()
    $attempted = $files.Count - $rejected
    if ($attempted -eq 0 -and $rejected -gt 0) {
        Write-Host ("  All {0} file(s) rejected by path-traversal guard; nothing downloaded." -f $rejected) -ForegroundColor Yellow
    } elseif ($rejected -gt 0) {
        Write-Host ("  Downloaded {0}/{1} ({2} from cache, {3} rejected) in {4:N1}s." -f $done, $attempted, $cacheHits, $rejected, $sw.Elapsed.TotalSeconds) -ForegroundColor Green
    } else {
        Write-Host ("  Downloaded {0}/{1} ({2} from cache) in {3:N1}s." -f $done, $attempted, $cacheHits, $sw.Elapsed.TotalSeconds) -ForegroundColor Green
    }
    try {
        @{ installed=@($files | ForEach-Object { @{path=$_.path; sha1=$_.hashes.sha1} }); skipped=@($all | Where-Object { $files -notcontains $_ } | ForEach-Object { @{path=$_.path; env=$_.env; reason=if ($_.env.server -eq 'unsupported') {'server-unsupported'} else {'client-focused'} } }) } |
            ConvertTo-Json -Depth 10 | Set-Content (Join-Path $dir '.pack-manifest.json') -Encoding UTF8
    } catch { Write-Log 'WARN' "Writing Modrinth pack manifest failed: $($_.Exception.Message)" }
    return $failed
}

function Test-CfClientOnly($f) {
    # Use CurseForge metadata and local JAR inspection independently.

    $gv = @($f.gameVersions)
    if (($gv -contains 'Client') -and ($gv -notcontains 'Server')) { return $true }
    return $false
}

function Get-BatchClientOnlyMap {
    param([array]$Files)
    $map = @{}   # sha1(lowercase) → bool (true=client-only, false=server-ok)
    $hashes = @()
    foreach ($f in $Files) {
        if ($f.hashes) {
            $sha1 = ($f.hashes | Where-Object { $_.algo -eq 1 } | Select-Object -First 1).value
            if ($sha1) { $hashes += $sha1.ToLower() }
        }
    }
    if ($hashes.Count -eq 0) { return $map }
    $hashes = @($hashes | Select-Object -Unique)
    $projOfHash = @{}
    try {
        for ($i = 0; $i -lt $hashes.Count; $i += $Config.HashBatchSize) {
            $chunk = @($hashes[$i..([math]::Min($i + $Config.HashBatchSize - 1, $hashes.Count - 1))])
            $body = @{ hashes = $chunk; algorithm = 'sha1' } | ConvertTo-Json
            $r = Invoke-RestMethod -Method Post -Uri "$MR/version_files" -Body $body -ContentType 'application/json' -UserAgent $UA -TimeoutSec $Config.ApiTimeoutSec
            foreach ($p in $r.PSObject.Properties) { $projOfHash[$p.Name] = $p.Value.project_id }
        }
        $projIds = @($projOfHash.Values | Select-Object -Unique)
        $sideS = @{}; $sideC = @{}
        for ($i = 0; $i -lt $projIds.Count; $i += 100) {
            $chunk = @($projIds[$i..([math]::Min($i + 99, $projIds.Count - 1))])
            $ids = '[' + (($chunk | ForEach-Object { '"' + $_ + '"' }) -join ',') + ']'
            foreach ($p in @(Get-Json "$MR/projects?ids=$([uri]::EscapeDataString($ids))")) {
                $sideS[$p.id] = $p.server_side; $sideC[$p.id] = $p.client_side
            }
        }
        foreach ($h in $hashes) {
            $proj = $projOfHash[$h]
            if ($proj -and $sideS[$proj]) {
                $map[$h] = -not (Test-ServerSideEnv $sideC[$proj] $sideS[$proj])
            }
        }
    } catch {
        Write-Log 'WARN' "Get-BatchClientOnlyMap: $($_.Exception.Message)"
    }
    return $map
}

function Invoke-BulkDownload {
    param([array]$Items, [int]$Throttle = 4)
    if (-not $Items -or $Items.Count -eq 0) { return @() }
    foreach ($it in $Items) {
        if (-not $it.Tmp) {
            $ext = [IO.Path]::GetExtension($it.Filename); if (-not $ext) { $ext = '.bin' }
            $it.Tmp = New-TempPath $ext
        }
    }
    if ($IsPS7 -and $Items.Count -gt 1 -and $Throttle -gt 1) {
        $Throttle = [math]::Max(1, [math]::Min($Throttle, $Items.Count))
        Write-Host "  Parallel download: $($Items.Count) files, $Throttle concurrent" -ForegroundColor DarkGray
        $queue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
        $pool = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspacePool(1, $Throttle)
        $pool.Open()
        $jobs = @(); $results = @(); $done = 0; $totalBytes = 0L; $lastFile = 'starting'
        $script:BulkProgressBytes = @{}; $script:BulkProgressTotal = 0L
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $lineY = $null
        try { $lineY = [Console]::CursorTop } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
        $worker = {
            param($it,$events,$retries,$userAgent,$Config,$proxyAddr)
            $ErrorActionPreference='Stop'
            $lastErr = 'Download failed'; $ok = $false; $bytes = 0L
            $events.Enqueue(@{Type='start';Index=$it.Index;File=$it.Filename;Bytes=0L;Total=0L})
            # Reuse this client across retries for this download. Cross-file pooling would require
            # sharing a client through InitialSessionState/static runspace state and is out of scope.
            $handler=[Net.Http.HttpClientHandler]::new()
            if ($proxyAddr) { $handler.Proxy=[Net.WebProxy]::new($proxyAddr) }
            $http=[Net.Http.HttpClient]::new($handler)
            $http.Timeout = [TimeSpan]::FromSeconds($Config.HttpTimeoutSeconds)
            [void]$http.DefaultRequestHeaders.TryAddWithoutValidation('User-Agent',$userAgent)
            try {
                for ($attempt=1; $attempt -le $retries; $attempt++) {
                    $resp=$null; $inputStream=$null; $outputStream=$null
                    try {
                    $resp = $http.GetAsync([string]$it.Url,[System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
                    if (-not $resp.IsSuccessStatusCode) { throw "HTTP $([int]$resp.StatusCode)" }
                    $total = if ($resp.Content.Headers.ContentLength) { [long]$resp.Content.Headers.ContentLength } else { 0L }
                    $inputStream = $resp.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
                    $outputStream = [IO.File]::Open([string]$it.Tmp,[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::None)
                    $buffer = New-Object byte[] 65536; $lastEmit = [Diagnostics.Stopwatch]::StartNew(); $bytes = 0L
                    while ($true) {
                        $pending=$inputStream.ReadAsync($buffer,0,$buffer.Length)
                        if (!$pending.Wait(1000*$Config.HttpTimeoutSeconds)) { throw 'Read timeout' }
                        $n=$pending.Result
                        if (!$n) { break }
                        $outputStream.Write($buffer,0,$n); $bytes += $n
                        if ($lastEmit.ElapsedMilliseconds -ge $Config.PollIntervalMs) {
                            $events.Enqueue(@{Type='progress';Index=$it.Index;File=$it.Filename;Bytes=$bytes;Total=$total}); $lastEmit.Restart()
                        }
                    }
                    $outputStream.Flush(); $ok = $true
                    $events.Enqueue(@{Type='progress';Index=$it.Index;File=$it.Filename;Bytes=$bytes;Total=$total})
                    break
                } catch {
                    $lastErr = $_.Exception.Message
                    if ($attempt -lt $retries) { Start-Sleep -Milliseconds ([int](500 * [math]::Pow(2,$attempt-1))) }
                    } finally {
                        if ($outputStream) { $outputStream.Dispose() }; if ($inputStream) { $inputStream.Dispose() }
                        if ($resp) { $resp.Dispose() }
                    }
                }
            } finally { $http.Dispose() }
            if ($ok) { return @{Index=$it.Index;Ok=$true;Tmp=$it.Tmp;Bytes=$bytes} }
            return @{Index=$it.Index;Ok=$false;Err=$lastErr;Tmp=$it.Tmp;Bytes=$bytes}
        }
        try {
            foreach ($it in $Items) {
                $ps = [System.Management.Automation.PowerShell]::Create(); $ps.RunspacePool = $pool
                [void]$ps.AddScript($worker.ToString()).AddArgument($it).AddArgument($queue).AddArgument([int]$Config.DownloadRetries).AddArgument([string]$UA).AddArgument($Config).AddArgument($options.proxy)
                $handle = $ps.BeginInvoke()
                $jobs += @{PowerShell=$ps;Handle=$handle;Item=$it;Collected=$false}
            }
            while (@($jobs | Where-Object { -not $_.Collected }).Count -gt 0) {
                $ev = $null
                while ($queue.TryDequeue([ref]$ev)) {
                    if ($ev.Type -eq 'start' -or $ev.Type -eq 'progress') {
                        $lastFile = [string]$ev.File
                        # Delta-update the running total; a retry may reset one file's byte count.
                        $idxProgress = [int]$ev.Index
                        $prevBytes = if ($script:BulkProgressBytes.ContainsKey($idxProgress)) { [long]$script:BulkProgressBytes[$idxProgress] } else { 0L }
                        $nowBytes = [long]$ev.Bytes
                        $script:BulkProgressBytes[$idxProgress] = $nowBytes
                        $script:BulkProgressTotal += ($nowBytes - $prevBytes)
                        $totalBytes = [long]$script:BulkProgressTotal
                    }
                    $ev = $null
                }
                foreach ($j in $jobs) {
                    if (-not $j.Collected -and $j.Handle.IsCompleted) {
                        try {
                            $out = @($j.PowerShell.EndInvoke($j.Handle))
                            if ($out.Count -gt 0) { $results += $out[-1] }
                            else { $results += @{Index=$j.Item.Index;Ok=$false;Err='Worker returned no result';Tmp=$j.Item.Tmp} }
                        } catch { $results += @{Index=$j.Item.Index;Ok=$false;Err=$_.Exception.Message;Tmp=$j.Item.Tmp} }
                        $j.Collected = $true; $done++
                        try { $j.PowerShell.Dispose() } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
                    }
                }
                $elapsed = [math]::Max($sw.Elapsed.TotalSeconds,0.001); $rate = ($totalBytes / 1MB) / $elapsed
                $line = ('  [{0}/{1}] {2}... ({3:N1} MB/s)' -f $done,$Items.Count,$lastFile,$rate)
                if ([Console]::IsOutputRedirected) {
                    $pct = [int][math]::Floor(100 * $done / [math]::Max(1,$Items.Count))
                    Write-Progress -Activity 'Parallel downloads' -Status $line -PercentComplete $pct
                } else {
                    try {
                        if ($null -ne $lineY -and $lineY -lt [Console]::BufferHeight) {
                            [Console]::SetCursorPosition(0,$lineY)
                            [Console]::Write((' ' * [math]::Max(1,[Console]::WindowWidth-1)))
                            [Console]::SetCursorPosition(0,$lineY)
                            [Console]::Write($line.Substring(0,[math]::Min($line.Length,[math]::Max(1,[Console]::WindowWidth-1))))
                        } else { Write-Progress -Activity 'Parallel downloads' -Status $line -PercentComplete ([int][math]::Floor(100 * $done / [math]::Max(1,$Items.Count))) }
                    } catch { Write-Progress -Activity 'Parallel downloads' -Status $line -PercentComplete ([int][math]::Floor(100 * $done / [math]::Max(1,$Items.Count))) }
                }
                Start-Sleep -Milliseconds $Config.PollIntervalMs
            }
        } finally {
            $sw.Stop()
            $elapsedFinal = [math]::Max($sw.Elapsed.TotalSeconds, 0.001)
            $rateFinal = ([long]$script:BulkProgressTotal / 1MB) / $elapsedFinal
            $finalLine = ('  [{0}/{1}] {2}... ({3:N1} MB/s)' -f $done,$Items.Count,$lastFile,$rateFinal)
            # Always emit a durable completion line, including when stdout is redirected.
            Write-Host $finalLine
            Write-Progress -Activity 'Parallel downloads' -Completed -ErrorAction SilentlyContinue
            try {
                if ($null -ne $lineY -and $lineY -lt [Console]::BufferHeight) {
                    [Console]::SetCursorPosition(0,$lineY)
                    [Console]::Write((' ' * [math]::Max(1,[Console]::WindowWidth-1)))
                    [Console]::SetCursorPosition(0,$lineY)
                    [Console]::WriteLine('')
                }
            } catch { Write-Host '' }
            if ($null -eq $lineY) { Write-Host '' }
            foreach ($j in $jobs) { try { if (-not $j.Collected) { $j.PowerShell.Stop(); $j.PowerShell.Dispose() } } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } } }
            try { $pool.Close(); $pool.Dispose() } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
            Remove-Variable -Name BulkProgressBytes -Scope Script -ErrorAction SilentlyContinue
            Remove-Variable -Name BulkProgressTotal -Scope Script -ErrorAction SilentlyContinue
        }
        return @($results | Sort-Object Index)
    }
    # PS 5.1 fallback deliberately retains Download's per-file progress output.
    $out = @()
    foreach ($it in $Items) {
        try { Download $it.Url $it.Tmp; $out += @{Index=$it.Index;Ok=$true;Tmp=$it.Tmp} }
        catch { $out += @{Index=$it.Index;Ok=$false;Err=$_.Exception.Message;Tmp=$it.Tmp} }
    }
    return $out
}

function Install-CurseForgeFiles($info, $dir) {
    $ids = @($info.Json.files | ForEach-Object { [long]$_.fileID })
    $data = @()
    for ($i = 0; $i -lt $ids.Count; $i += 100) {
        $chunk = @($ids[$i..([math]::Min($i + 99, $ids.Count - 1))])
        $body = @{ fileIds = $chunk } | ConvertTo-Json
        $r = Invoke-RestMethod -Method Post -Uri "$CF/mods/files" -Body $body -ContentType 'application/json' -UserAgent $UA -TimeoutSec $Config.ApiTimeoutSec -Headers @{ 'x-api-key' = $script:CfKey; 'Accept' = 'application/json' }
        $data += @($r.data)
    }
    $got = @($data | ForEach-Object { [long]$_.id })
    $failed = @($ids | Where-Object { $got -notcontains $_ } | ForEach-Object { "fileID $_" })
    $allJars = @($data | Where-Object { $_.fileName -match '\.jar$' })
    Write-Host "`nFiltering client-only mods (CurseForge metadata)..." -ForegroundColor DarkGray
    $hashFilter = @{}
    $jars = @($allJars | Where-Object {
        $h = $null
        if ($_.hashes) { $h = ($_.hashes | Where-Object { $_.algo -eq 1 } | Select-Object -First 1).value }
        if ($h -and $hashFilter.ContainsKey($h.ToLower())) { return -not $hashFilter[$h.ToLower()] }
        return -not (Test-CfClientOnly $_)
    })
    $modsDir = Join-Path $dir $Config.ModsDir; New-Item -ItemType Directory -Force $modsDir | Out-Null
    $queue = @(); $idx = 0; $cacheHits = 0; $cacheBytesSaved = 0L; $rejected = 0
    $modsRoot = [IO.Path]::GetFullPath($modsDir).TrimEnd('\') + '\'
    Write-Host "Checking cache for $($jars.Count) files..." -ForegroundColor DarkGray
    $checked = 0
    foreach ($f in $jars) {
        $checked++
        if ($checked % 100 -eq 0) { Write-Progress -Activity 'Cache pre-check' -Status "$checked / $($jars.Count)" -PercentComplete (100 * $checked / [math]::Max(1,$jars.Count)) }
        $safeName = ($f.fileName -replace '[^A-Za-z0-9._-]+', '-').Trim('-')
        if (-not $safeName) { $safeName = "cf-$($f.id).jar" }
        if ($safeName -notmatch '\.jar$') { $safeName += '.jar' }
        $sha1 = $null
        if ($f.hashes) { $sha1 = ($f.hashes | Where-Object { $_.algo -eq 1 } | Select-Object -First 1).value }
        $full = [IO.Path]::GetFullPath((Join-Path $modsDir $safeName))
        if (-not $full.StartsWith($modsRoot, [StringComparison]::OrdinalIgnoreCase)) {
            $failed += $safeName; $rejected++
            Write-Log 'WARN' "Rejected CurseForge pack path traversal: $safeName"
            continue
        }
        if ($sha1 -match '^[0-9a-fA-F]{40}$') {
            $cachePath = Join-Path $CacheFiles "$($sha1.ToLowerInvariant())\$safeName"
            if (Test-Path -LiteralPath $cachePath) {
                try {
                    if ((Get-FileHash -LiteralPath $cachePath -Algorithm SHA1 -ErrorAction Stop).Hash.ToLowerInvariant() -eq $sha1.ToLowerInvariant()) {
                        Link-CachedFile $cachePath $full; $cacheHits++; $cacheBytesSaved += (Get-Item -LiteralPath $cachePath).Length; continue
                    }
                } catch { Write-Log 'WARN' "CurseForge cache validation '$safeName': $($_.Exception.Message)" }
                Remove-Item -LiteralPath $cachePath -Force -ErrorAction SilentlyContinue
            }
        }
        $idx++
        $queue += @{ Index=$idx; Url=(Get-CfDownloadUrl $f.modId $f); Sha1=$sha1; Filename=$safeName; Full=$full; File=$f }
    }
    Write-Progress -Activity 'Cache pre-check' -Completed
    Write-Host ("  Cache hit: {0}/{1} ({2:N1} MB saved)." -f $cacheHits, ($jars.Count - $rejected), ($cacheBytesSaved / 1MB)) -ForegroundColor Green
    Write-Host "Downloading $($queue.Count) server-side mods from CurseForge ($($allJars.Count - $jars.Count) client-only skipped)..." -ForegroundColor Cyan
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $results = if ($queue.Count) { @(Invoke-BulkDownload $queue $Config.ParallelDownloads) } else { @() }
    $done = 0
    foreach ($r in $results) {
        $item = $queue | Where-Object { $_.Index -eq $r.Index } | Select-Object -First 1
        if (-not $r.Ok) { $failed += "$($item.Filename): $($r.Err)"; Remove-Item $r.Tmp -Force -EA SilentlyContinue; continue }
        try {
            $actual = (Get-FileHash -LiteralPath $r.Tmp -Algorithm SHA1).Hash.ToLowerInvariant()
            if ($item.Sha1 -notmatch '^[0-9a-fA-F]{40}$' -or !$item.Sha1) { Confirm-Artifact $r.Tmp $null }
            if ($item.Sha1 -and $actual -ne $item.Sha1.ToLowerInvariant()) { throw "hash mismatch (expected $($item.Sha1), got $actual)" }
            $cachePath = Join-Path $CacheFiles "$actual\$($item.Filename)"
            New-Item -ItemType Directory -Force (Split-Path $cachePath) | Out-Null
            $valid = $false
            if (Test-Path -LiteralPath $cachePath) { try { $valid = ((Get-FileHash -LiteralPath $cachePath -Algorithm SHA1).Hash.ToLowerInvariant() -eq $actual) } catch { Write-Log 'WARN' "CurseForge post-download cache validation: $($_.Exception.Message)" } }
            if (-not $valid) { Remove-Item $cachePath -Force -EA SilentlyContinue; Move-Item $r.Tmp $cachePath -Force } else { Remove-Item $r.Tmp -Force -EA SilentlyContinue }
            Link-CachedFile $cachePath $item.Full; $done++
        } catch { $failed += "$($item.Filename): $($_.Exception.Message)"; Remove-Item $item.Full,$r.Tmp -Force -EA SilentlyContinue }
    }
    $sw.Stop()
    $attempted = $jars.Count - $rejected
    if ($attempted -eq 0 -and $rejected -gt 0) {
        Write-Host ("  All {0} file(s) rejected by path-traversal guard; nothing downloaded." -f $rejected) -ForegroundColor Yellow
    } elseif ($rejected -gt 0) {
        Write-Host ("  Downloaded {0}/{1} ({2} from cache, {3} rejected) in {4:N1}s." -f $done, $attempted, $cacheHits, $rejected, $sw.Elapsed.TotalSeconds) -ForegroundColor Green
    } else {
        Write-Host ("  Downloaded {0}/{1} ({2} from cache) in {3:N1}s." -f $done, $attempted, $cacheHits, $sw.Elapsed.TotalSeconds) -ForegroundColor Green
    }
    return $failed
}

function Get-VersionsFor {
    param(
        [ValidateSet('Modrinth','CurseForge','Hangar','Datapack')]
        [string]$Source,
        [Parameter(Mandatory)] [string]$ProjectId,
        [string]$Mc = '',
        [string]$Loader = '',
        [switch]$AnyVersion
    )
    $versions = @()
    switch ($Source) {
        { $_ -eq 'Modrinth' -or $_ -eq 'Datapack' } {
            if ($Source -eq 'Datapack' -or $Loader -eq 'datapack') { $loaderJson = '["datapack"]' }
            elseif ($Loader -eq 'plugin') { $loaderJson = $PluginLoadersJson }
            else { $loaderJson = '["' + $Loader + '"]' }
            $l = [uri]::EscapeDataString($loaderJson)
            $u = "$MR/project/$ProjectId/version?loaders=$l"
            if ($Mc -and -not $AnyVersion) { $u += '&game_versions=' + [uri]::EscapeDataString('["' + $Mc + '"]') }
            $versions = @(Get-Json $u)
            break
        }
        'CurseForge' {
            if (-not (Ensure-CfKey)) { return @() }
            $q = 'pageSize=50'
            if ($Mc -and -not $AnyVersion) { $q += '&gameVersion=' + [uri]::EscapeDataString([string]$Mc) }
            $lt = Get-CfLoaderType $Loader
            if ($lt -gt 0) { $q += "&modLoaderType=$lt" }
            $versions = @((Cf-Get "/mods/$ProjectId/files?$q").data)
            break
        }
        'Hangar' {
            $u = "$HANGAR/projects/$ProjectId/versions?limit=20&offset=0&platform=PAPER"
            if ($Mc -and -not $AnyVersion) { $u += "&platformVersion=$Mc" }
            $versions = @((Get-Json $u).result)
            break
        }
    }
    if ($Source -eq 'CurseForge') { return @($versions | Sort-Object { [datetime]$_.fileDate } -Descending) }
    if ($Source -eq 'Hangar') { return @($versions | Sort-Object { [datetime]$_.createdAt } -Descending) }
    return @($versions | Sort-Object { [datetime]$_.date_published } -Descending)
}
function Read-ZipEntryText($entry) {
    $sr = [IO.StreamReader]::new($entry.Open())
    try { return $sr.ReadToEnd() } finally { $sr.Dispose() }
}

function Test-JarClientOnly($jar) {
    try {
        $z = [IO.Compression.ZipFile]::OpenRead($jar)
        try {
            $e = $z.GetEntry('fabric.mod.json')
            if ($e) { try { if ((Read-ZipEntryText $e | ConvertFrom-Json).environment -eq 'client') { return $true } } catch { Write-Log 'WARN' "Test-JarClientOnly: fabric.mod.json parse failed: $($_.Exception.Message)" } }
            $e = $z.GetEntry('quilt.mod.json')
            if ($e) { try { if ((Read-ZipEntryText $e | ConvertFrom-Json).minecraft.environment -eq 'client') { return $true } } catch { Write-Log 'WARN' "Test-JarClientOnly: quilt.mod.json parse failed: $($_.Exception.Message)" } }
            foreach ($name in 'META-INF/neoforge.mods.toml', 'META-INF/mods.toml') {
                $e = $z.GetEntry($name)
                if (-not $e) { continue }
                $t = Read-ZipEntryText $e
                $sides = @()
                foreach ($m in [regex]::Matches($t, '(?s)\[\[dependencies\.[^\]]+\]\](.*?)(?=\[\[|\z)')) {
                    $blk = $m.Groups[1].Value
                    if ($blk -match '(?im)^\s*modId\s*=\s*"(minecraft|forge|neoforge)"') {
                        if ($blk -match '(?im)^\s*side\s*=\s*"(\w+)"') { $sides += $Matches[1].ToUpper() }
                    }
                }
                if ($sides.Count -gt 0 -and @($sides | Where-Object { $_ -ne 'CLIENT' }).Count -eq 0) { return $true }
            }
        } finally { $z.Dispose() }
    } catch { Write-Log 'WARN' "Test-JarClientOnly: $($_.Exception.Message)" }
    return $false
}

function Remove-ClientMods($dir) {
    $modsDir = Join-Path $dir $Config.ModsDir
    $jars = @(Get-ChildItem $modsDir -Filter *.jar -File -ErrorAction SilentlyContinue)
    if ($jars.Count -eq 0) { return }
    $allowFile = Join-Path $dir 'mods-client-only\ALLOW.json'
    $allowed = @{}
    if (Test-Path $allowFile) {
        try {
            $arr = Get-Content $allowFile -Raw | ConvertFrom-Json
            foreach ($n in @($arr)) { $allowed[$n] = $true }
        } catch { Write-Log 'WARN' "Remove-ClientMods: ALLOW.json read failed: $($_.Exception.Message)" }
    }
    Write-Host "`nChecking $($jars.Count) mods - keeping server-side only..." -ForegroundColor Cyan
    $hashOf = @{}
    foreach ($j in $jars) { $hashOf[$j.FullName] = (Get-FileHash $j.FullName -Algorithm SHA1).Hash.ToLower() }
    $projOfHash = @{}; $verOfHash = @{}; $sideS = @{}; $sideC = @{}
    try {
        $hs = @($hashOf.Values | Select-Object -Unique)
        for ($i = 0; $i -lt $hs.Count; $i += $Config.HashBatchSize) {
            $chunk = @($hs[$i..([math]::Min($i + $Config.HashBatchSize - 1, $hs.Count - 1))])
            $body = @{ hashes = $chunk; algorithm = 'sha1' } | ConvertTo-Json
            $r = Invoke-RestMethod -Method Post -Uri "$MR/version_files" -Body $body -ContentType 'application/json' -UserAgent $UA -TimeoutSec $Config.ApiTimeoutSec
            foreach ($p in $r.PSObject.Properties) { $projOfHash[$p.Name] = $p.Value.project_id; $verOfHash[$p.Name] = $p.Value }
        }
        $projIds = @($projOfHash.Values | Select-Object -Unique)
        for ($i = 0; $i -lt $projIds.Count; $i += 100) {
            $chunk = @($projIds[$i..([math]::Min($i + 99, $projIds.Count - 1))])
            $ids = '[' + (($chunk | ForEach-Object { '"' + $_ + '"' }) -join ',') + ']'
            foreach ($p in @(Get-Json "$MR/projects?ids=$([uri]::EscapeDataString($ids))")) { $sideS[$p.id] = $p.server_side; $sideC[$p.id] = $p.client_side }
        }
    } catch { Write-Log 'WARN' "Remove-ClientMods: Modrinth lookup failed: $($_.Exception.Message)"; Write-Host "  [!] Modrinth lookup failed: $($_.Exception.Message)" -ForegroundColor Yellow }
    $hard = @{}; $soft = @{}
    foreach ($j in $jars) {
        if ($allowed.ContainsKey($j.Name)) { continue }
        $projOf = $projOfHash[$hashOf[$j.FullName]]
        if (Test-JarClientOnly $j.FullName) { $hard[$j.FullName] = $true }
        elseif ($projOf) {
            if ($sideS[$projOf] -eq 'unsupported') { $hard[$j.FullName] = $true }
            elseif (-not (Test-ServerSideEnv $sideC[$projOf] $sideS[$projOf])) { $soft[$j.FullName] = $true }
        }
    }
    $changed = $true
    while ($changed -and $soft.Count -gt 0) {
        $changed = $false; $needed = @{}
        foreach ($j in $jars) {
            if ($hard.ContainsKey($j.FullName) -or $soft.ContainsKey($j.FullName)) { continue }
            $ver = $verOfHash[$hashOf[$j.FullName]]
            if (-not $ver) { continue }
            foreach ($d in @($ver.dependencies)) {
                if ($d.dependency_type -eq 'required' -and $d.project_id) { $needed[$d.project_id] = $true }
            }
        }
        foreach ($j in @($soft.Keys)) {
            $projOf = $projOfHash[$hashOf[$j]]
            if (-not $projOf) { $soft.Remove($j); $changed = $true; continue }
            if ($needed.ContainsKey($projOf)) { $soft.Remove($j); $changed = $true }
        }
    }
    $moveDir = Join-Path $dir 'mods-client-only'
    $moved = @()
    foreach ($j in $jars) {
        if ($hard.ContainsKey($j.FullName) -or $soft.ContainsKey($j.FullName)) {
            if ((Ask "Possible client-only: $($j.Name). Move out of mods? (y/n)" 'n') -ne 'y') { continue }
            New-Item -ItemType Directory -Force $moveDir | Out-Null
            Move-Item -LiteralPath $j.FullName -Destination $moveDir -ErrorAction Stop
            $moved += $j.Name
        }
    }
    if ($moved.Count -gt 0) {
        Write-Host "  Moved $($moved.Count) client-side mods to mods-client-only\:" -ForegroundColor Green
        $moved | Select-Object -First 25 | ForEach-Object { Write-Host "    - $_" -ForegroundColor DarkGray }
    } else { Write-Host '  No mods moved.' -ForegroundColor Green }
}

function Install-ModpackServer($archive,[switch]$StageOnly) {
    New-Item -ItemType Directory -Force $TmpDir | Out-Null
    $x = Join-Path $TmpDir ('x-' + [guid]::NewGuid().ToString('N'))
    $dir = $null
    try {
        [IO.Compression.ZipFile]::ExtractToDirectory($archive, $x)
        $info = Read-PackInfo $x
        if (-not $info) { Write-Err 'Not a Modrinth/CurseForge modpack archive.'; return }
        if (-not $info.Loader -or -not $info.Mc) { Write-Err 'Pack does not specify loader/Minecraft version.'; return }
        if ($info.Loader -eq 'quilt') { Write-Err 'Quilt packs not supported.'; return }
    $optimize=Request-Optimization $info.Mc $info.Loader
        if ($info.Kind -eq 'curseforge' -and -not (Ensure-CfKey)) { Write-Err 'CurseForge API key needed.'; return }
        $count = @($info.Json.files).Count
        Write-Host ''
        Write-Host "  Pack      : $($info.Name) [$($info.Kind)]" -ForegroundColor Green
        Write-Host "  Minecraft : $($info.Mc)" -ForegroundColor Green
        Write-Host "  Loader    : $($info.Loader) $($info.LoaderVer)" -ForegroundColor Green
        Write-Host "  Files     : $count" -ForegroundColor Green
        $script:Java = Get-Java $info.Mc
        if (-not $script:Java) { return }
        $s = Get-ServerSettings '6'
        if (-not $s) { return }
        $safe = ($info.Name -replace '[^A-Za-z0-9._-]+', '-').Trim('-')
        if (-not $safe) { $safe = 'pack' }
        $base = "modpack-$safe-$($info.Mc)"
        $dir = Join-Path $ServersDir $base
        $n = 2; while (Test-Path $dir) { $dir = Join-Path $ServersDir "$base-$n"; $n++ }
        New-Item -ItemType Directory -Force $dir | Out-Null
        New-Item -ItemType Directory -Force (Join-Path $dir $Config.ModsDir) | Out-Null
        Write-Host "`nInstalling $($info.Loader) for Minecraft $($info.Mc) ..." -ForegroundColor Cyan
        $lv = Install-Loader $info.Loader $info.Mc $dir $info.LoaderVer
        if ($info.Kind -eq 'modrinth') { $failed = @(Install-ModrinthFiles $info $dir) }
        else { $failed = @(Install-CurseForgeFiles $info $dir) }
        foreach ($o in $info.Overrides) { Copy-Overrides (Join-Path $x $o) $dir }
        Remove-ClientMods $dir
        if ($failed.Count -gt 0) {
            Write-Host "`n[!] $($failed.Count) file(s) failed to download:" -ForegroundColor Yellow
            $failed | Select-Object -First 20 | ForEach-Object { Write-Host "    - $_" -ForegroundColor DarkGray }
            throw 'Incomplete modpack. Fix failed downloads before starting.'
        }
        if ($info.Loader -eq "fabric") { Install-PackFabricApi $dir $info.Mc $lv }
        Complete-Server $dir $info.Loader $info.Mc $lv $s ([ordered]@{ pack = $info.Name; packSource = $info.Kind })
        if($script:packRef.path -eq $archive){
           Update-ServerJson $dir @{packIcon=$script:packRef.icon;packProject=$script:packRef.id;packRelease=$script:packRef.version;packLabel=$script:packRef.label}
        }
    if ($optimize) { Enable-Optimization $dir $info.Mc $info.Loader }
        Write-Host "Players need the SAME modpack version on their client." -ForegroundColor Yellow
        if($StageOnly){Write-Host "New pack staged in $dir";return}
        Read-Host 'Press Enter to start'
        Start-McServer $dir
    } catch { Write-Err "Modpack install failed: $($_.Exception.Message)" }
    finally {
        Remove-Item -Recurse -Force $x -ErrorAction SilentlyContinue
        if ($archive -like "$TmpDir*") { Remove-Item $archive -Force -ErrorAction SilentlyContinue }
    }
}

function New-ModpackServer {
    $items = @('Modrinth          - browse popular modpacks',
               'CurseForge        - browse (needs free API key)',
               'Search by name    - searches both sites',
               'Paste a link      - Modrinth / CurseForge link or file')
    $c = Menu 'Modpack source' $items
    if ($c -lt 0) { return }
    $archive = $null
    switch ($c) {
        0 { $archive = Browse-Modrinth }
        1 { $archive = Browse-CurseForge }
        2 { $archive = Search-Packs }
        3 { $archive = Resolve-PackLink }
    }
    if ($archive) { Install-ModpackServer $archive }
}

# ================================================================ BACKUPS
function Get-WorldFolders($dir) {
    $level = Get-Prop (Join-Path $dir $Config.PropsFile) 'level-name' 'world'
    if ($level -match '[/\\:*?"<>|\[\]]|^\.+$' -or !$level) { throw 'Unsupported world name' }
    foreach ($folder in Get-ChildItem -LiteralPath $dir -Directory -Force) {
        if ($folder.Name -in 'mods','config','libraries','logs','backups','old-server','plugins' -or $folder.Name.StartsWith('.')) { continue }
        if ($folder.Name -eq $level -and !(Test-Path -LiteralPath (Join-Path $folder.FullName 'level.dat')) -and !@(Get-ChildItem -LiteralPath $folder.FullName -Force | Where-Object { $_.Name -ne 'datapacks' }).Count) { continue }
        if ($folder.Name -in @($level,($level+'_nether'),($level+'_the_end')) -or (Test-Path -LiteralPath (Join-Path $folder.FullName 'level.dat') -PathType Leaf)) {
            if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked world requires manual backup' }
            $folder.Name
        }
    }

}

function New-WorldBackup($dir, $label, $onlyIfChanged) {
    $worlds = @(Get-WorldFolders $dir)
    if ($worlds.Count -eq 0) { return $null }
    $bdir = Join-Path $dir 'backups'
    New-Item -ItemType Directory -Force $bdir | Out-Null
    if ($onlyIfChanged) {
        $last = Get-ChildItem $bdir -Filter *.zip -File -EA SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($last) {
            $newest = $null
            foreach ($w in $worlds) {
                $m = Get-ChildItem (Join-Path $dir $w) -Recurse -File -Force -EA SilentlyContinue |
                     Where-Object { $_.Name -ne 'session.lock' } |
                     Measure-Object -Property LastWriteTime -Maximum
                if ($m.Maximum -and (-not $newest -or $m.Maximum -gt $newest)) { $newest = $m.Maximum }
            }
            if ($newest -and $last.LastWriteTime -ge $newest) { Write-Host '  World unchanged - skipping.' -ForegroundColor DarkGray; return $null }
        }
    }
    $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss-fff'
    $name  = if ($label) { "world-$stamp-$label.zip" } else { "world-$stamp.zip" }
    if([IO.File]::GetAttributes($bdir) -band [IO.FileAttributes]::ReparsePoint){throw 'Backup folder cannot be a link.'}
    $final = Join-Path $bdir $name
    $dest = $final+'.'+[guid]::NewGuid().ToString('N')+'.part'
    if (Test-Path -LiteralPath $dest) { throw 'Backup name already exists. Retry in a second.' }
    $t0 = Get-Date
    $zip = $null
    try {
        $zip = [IO.Compression.ZipFile]::Open($dest, 'Create')
        $allFiles = @()
        $allFiles = @(foreach ($w in $worlds) {
            $root = Join-Path $dir $w
            if (!(Test-Path -LiteralPath (Join-Path $root 'level.dat') -PathType Leaf)) { throw "Missing level.dat: $w" }
            Assert-Level $root
            foreach ($item in Get-ChildItem -LiteralPath $root -Recurse -Force -ErrorAction Stop) {
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked world entry: $item" }
                if (!$item.PSIsContainer -and $item.Name -ne 'session.lock') { $item }
            }
        })
        $total = $allFiles.Count
        $idx = 0
        foreach ($f in $allFiles) {
            $rel = $f.FullName.Substring(([IO.Path]::GetFullPath($dir).TrimEnd('\','/')).Length + 1).Replace('\','/')
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $f.FullName, $rel, 'Fastest')

            $idx++
            if ($idx % 200 -eq 0 -and $total -gt 0) {
                Write-Progress -Activity 'Backing up world' -Status "$idx / $total" -PercentComplete (100 * $idx / $total)
            }
        }
    } catch {
        if ($zip) { $zip.Dispose(); $zip = $null }
        Remove-Item $dest -Force -EA SilentlyContinue
        Write-Progress -Activity 'Backing up world' -Completed
        throw
    } finally {
        if ($zip) { $zip.Dispose() }
        Write-Progress -Activity 'Backing up world' -Completed
    }
    try{
        $digest=(Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash
        [IO.File]::WriteAllText(($dest+'.sha256'),$digest)
        [IO.File]::Move(($dest+'.sha256'),($final+'.sha256'))
        [IO.File]::Move($dest,$final)
    }finally{
        foreach($tmp in $dest,($dest+'.sha256')){if([IO.File]::Exists($tmp)){[IO.File]::Delete($tmp)}}
    }
    $dest=$final
    $elapsed = ((Get-Date) - $t0).TotalSeconds
    $mb = '{0:N1}' -f ((Get-Item $dest).Length / 1MB)
    Write-Host ("  Saved: backups\{0}  ({1} MB in {2:N1}s)" -f $name, $mb, $elapsed) -ForegroundColor Green

    # C5: separate auto/labeled retention
    $cfg = Get-Cfg $dir
    $keepAuto    = [int](Get-CfgFlag $cfg 'backupKeep' $Config.BackupKeepAuto)
    $keepLabeled = [int](Get-CfgFlag $cfg 'backupKeepLabeled' $Config.BackupKeepLabeled)
    if ($keepAuto -lt 1) { $keepAuto = 1 }
    if ($keepLabeled -lt 1) { $keepLabeled = 1 }
    $all = @(Get-ChildItem $bdir -Filter 'world-*.zip' -File -EA SilentlyContinue | Where-Object { $_.FullName -ne $dest -and $_.Name -match '^world-\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d-\d{3}(-[a-zA-Z0-9._-]+)?\.zip$' -and [IO.File]::Exists($_.FullName+'.sha256') } | Sort-Object LastWriteTime -Descending)
    $autoRe = '^world-\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d(?:-\d{3})?\.zip$'
    $autoBk    = @($all | Where-Object { $_.Name -match $autoRe })
    $labeledBk = @($all | Where-Object { $_.Name -notmatch $autoRe })
    if($name -match $autoRe){$keepAuto--}else{$keepLabeled--}
    $toDelete = @()
    if ($autoBk.Count    -gt $keepAuto)    { $toDelete += @($autoBk    | Select-Object -Skip $keepAuto) }
    if ($labeledBk.Count -gt $keepLabeled) { $toDelete += @($labeledBk | Select-Object -Skip $keepLabeled) }
    foreach ($o in $toDelete) { if($o.Name -notlike "world-*"){continue}; Remove-Item -LiteralPath ($o.FullName+".sha256") -EA SilentlyContinue; Remove-Item $o.FullName -Force -EA SilentlyContinue }
    return $dest
}

function Restore-WorldBackup($dir) {
    $bdir = Join-Path $dir 'backups'
    $files = @(Get-ChildItem $bdir -Filter *.zip -File -EA SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($files.Count -eq 0) { Write-Host '  No backups.' -ForegroundColor Yellow; return }
    $rows = @($files | ForEach-Object { '{0}   ({1:N1} MB)' -f $_.Name, ($_.Length / 1MB) }) + '<< Back'
    $i = Menu 'Restore which backup?' $rows
    if ($i -lt 0 -or $i -ge $files.Count) { return }
    $f = $files[$i]
    Check-Archive $f.FullName
    Write-Host "  This REPLACES the current world with: $($f.Name)" -ForegroundColor Yellow
    if ((Ask 'Continue? (current world backed up first) (y/n)' 'n') -ne 'y') { return }
    $existing = @(Get-WorldFolders $dir)
    $stage = Join-Path $dir ('.restore-'+[guid]::NewGuid())
    $old = "$stage-old"
    $moved = @(); $installed = @()
    try {
        [IO.Compression.ZipFile]::ExtractToDirectory($f.FullName,$stage)
        $incoming = @(Get-ChildItem -LiteralPath $stage -Force)
        if (!$incoming.Count) { throw 'Empty backup' }
        foreach ($name in $existing) { if ($name -notin $incoming.Name) { throw "Incomplete backup: missing $name" } }
        $main=Get-Prop (Join-Path $dir $Config.PropsFile) 'level-name' 'world'
        if ($main -notin $incoming.Name) { throw "Backup missing primary world $main" }
        foreach ($w in $incoming) {
            if($w.Name -match '^\.|^(mods|plugins|logs|libraries|backups|settings-history|config|old-server|versions|runtime|exports)$'){throw 'Protected destination in world backup.'}
            if (!$w.PSIsContainer -or !(Test-Path -LiteralPath (Join-Path $w.FullName 'level.dat') -PathType Leaf)) { throw 'Invalid world layout' }
            Assert-Level $w.FullName
            if ((Test-Path -LiteralPath (Join-Path $dir $w.Name)) -and $w.Name -notin $existing) { throw 'Destination is not a world' }
            foreach ($legacy in 'nether/level.dat','the_end/level.dat') {
                if (Test-Path -LiteralPath (Join-Path $w.FullName $legacy)) { throw 'Legacy broken dimension layout. Restore manually.' }
            }
        }
        if ($existing.Count -and !(New-WorldBackup $dir 'before-restore' $false)) { throw 'Safety backup failed' }
        [void][IO.Directory]::CreateDirectory($old)
        foreach ($w in $incoming) {
            $dst = Join-Path $dir $w.Name
            if ($w.Name -in $existing) { [IO.Directory]::Move($dst,(Join-Path $old $w.Name)); $moved += $w.Name }
            [IO.Directory]::Move($w.FullName,$dst); $installed += $w.Name
        }
    } catch {
        foreach ($n in $installed) { [IO.Directory]::Move((Join-Path $dir $n),(Join-Path $stage $n)) }
        foreach ($n in $moved) { [IO.Directory]::Move((Join-Path $old $n),(Join-Path $dir $n)) }
        throw
    }
    Remove-Item -LiteralPath $stage,$old -Force -Recurse

    Toast 'World restored' $f.Name
}

function Show-BackupMenu($dir) {
    $sel = 0
    while ($true) {
        $cfg = Get-Cfg $dir
        $auto = [bool](Get-CfgFlag $cfg 'autoBackup' $true)
        $keep = [int](Get-CfgFlag $cfg 'backupKeep' 10)
        $count = @(Get-ChildItem (Join-Path $dir 'backups') -Filter *.zip -File -EA SilentlyContinue).Count
        $onoff = if ($auto) { 'ON' } else { 'OFF' }
        $items = @('Backup world now',
                   "Restore a backup   ($count saved)",
                   "Fresh backup before every start: $onoff",
                   "How many backups to keep: $keep",
                   'Open backups folder',
                   '<< Back')
        $c = Menu 'World backups' $items $sel
        if ($c -lt 0 -or $c -ge 5) { return }
        $sel = $c
        switch ($c) {
            0 { $b = New-WorldBackup $dir $null $false; if ($b) { Toast 'Backup saved' (Split-Path $b -Leaf) } else { Write-Host '  No world yet.' -ForegroundColor Yellow } }
            1 { Restore-WorldBackup $dir }
            2 { Update-ServerJson $dir ([ordered]@{ autoBackup = (-not $auto) }) }
            3 { $n = Ask 'How many backups to keep' "$keep"; if ($n -match '^\d+$' -and [int]$n -ge 1) { Update-ServerJson $dir ([ordered]@{ backupKeep = [int]$n }) } }
            4 { New-Item -ItemType Directory -Force (Join-Path $dir 'backups') | Out-Null; Start-Process (Join-Path $dir 'backups') }
        }
    }
}

# ================================================================ SERVER RUN
function Get-LanIP {
    if ($script:LanIPDone) { return $script:LanIPCache }
    $script:LanIPDone = $true
    try {
        $cfg = Get-NetIPConfiguration -EA SilentlyContinue |
               Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } |
               Sort-Object { $_.NetIPInterface.InterfaceMetric } |
               Select-Object -First 1
        if ($cfg -and $cfg.IPv4Address) {
            $script:LanIPCache = ($cfg.IPv4Address | Select-Object -First 1).IPAddress
        } else {
            $script:LanIPCache = (Get-NetIPAddress -AddressFamily IPv4 |
                                  Where-Object { $_.IPAddress -notmatch '^(127|169\.254)' -and $_.PrefixOrigin -ne 'WellKnown' } |
                                  Select-Object -First 1).IPAddress
        }
    } catch {
        Write-Log 'WARN' "Get-LanIP failed: $($_.Exception.Message)"
        $script:LanIPCache = $null
    }
    return $script:LanIPCache
}

function Wait-RestartCountdown($sec) {
    if ($Bridge) {
        return ((Ask 'Restart this server after the crash? (yes/no)' 'no') -match '^(y|yes)$')
    }
    $interactive = Test-Interactive
    if ($interactive) { while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) } }
    Write-Host "  Restarting in $sec seconds... (press any key to cancel)" -ForegroundColor Yellow
    if (-not $interactive) { Start-Sleep -Seconds $sec; return $true }
    # E8: poll 500ms instead of 100ms — negligible latency, 5x less CPU
    $iterations = $sec * 2
    for ($i = 0; $i -lt $iterations; $i++) {
        if ([Console]::KeyAvailable) {
            [void][Console]::ReadKey($true)
            return $false
        }
        Start-Sleep -Milliseconds 500
    }
    return $true
}

function Get-JvmFlags([int]$ramGB, [int]$javaMajor) {
    $flags = @(
        "-Xms1G", "-Xmx${ramGB}G"
        '-XX:+UseG1GC', '-XX:+ParallelRefProcEnabled', '-XX:MaxGCPauseMillis=200',
        '-XX:+UnlockExperimentalVMOptions', '-XX:+DisableExplicitGC',
        '-XX:G1NewSizePercent=30', '-XX:G1MaxNewSizePercent=40',
        '-XX:G1HeapRegionSize=8M', '-XX:G1ReservePercent=20', '-XX:G1HeapWastePercent=5',
        '-XX:G1MixedGCCountTarget=4', '-XX:InitiatingHeapOccupancyPercent=15',
        '-XX:G1MixedGCLiveThresholdPercent=90', '-XX:G1RSetUpdatingPauseTimePercent=5',
        '-XX:SurvivorRatio=32', '-XX:+PerfDisableSharedMem', '-XX:MaxTenuringThreshold=1',
        '-Dusing.aikars.flags=https://mcflags.emc.gs', '-Daikars.new.flags=true',
        '-Dfile.encoding=UTF-8'
    )
    if ($ramGB -ge 12) {
        $flags = $flags | Where-Object { $_ -notmatch 'G1NewSizePercent|G1MaxNewSizePercent' }
        $flags += @('-XX:G1NewSizePercent=40', '-XX:G1MaxNewSizePercent=50', '-XX:G1HeapRegionSize=16M', '-XX:G1ReservePercent=15')
    }
    if ($javaMajor -ge 17) { $flags += '-XX:+UseStringDeduplication' }
    return $flags
}

function Initialize-RateLimit {
    if ('ServerRate' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.ComponentModel;
public static class ServerRate {
    [StructLayout(LayoutKind.Sequential)] struct Rate { public uint Flags, Value; }
    [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr CreateJobObject(IntPtr attr, string name);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool SetInformationJobObject(IntPtr job,int kind,ref Rate value,uint size);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool AssignProcessToJobObject(IntPtr job,IntPtr process);
    [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr handle);
    public static IntPtr Configure(uint percent) {
        if(percent<1 || percent>100) throw new ArgumentOutOfRangeException("percent");
        IntPtr job=CreateJobObject(IntPtr.Zero,null);
        if(job==IntPtr.Zero) throw new Win32Exception();
        Rate r=new Rate{Flags=5,Value=percent*100};
        if(!SetInformationJobObject(job,15,ref r,8)) {
            var e=new Win32Exception();CloseHandle(job);throw e;
        }
        return job;
    }
    public static void Apply(IntPtr job,IntPtr process) {
        if(!AssignProcessToJobObject(job,process)) throw new Win32Exception();
    }
}
'@
}
function Run-ServerJava($exe,$arguments,$cfg,$dir) {
    $jobHandle=[IntPtr]::Zero
    $proc=[Diagnostics.Process]::new()
    $proc.StartInfo.FileName=$exe
    $proc.StartInfo.WorkingDirectory=$dir
    $proc.StartInfo.UseShellExecute=$false
    if ($Bridge) { $proc.StartInfo.RedirectStandardInput=$true }
    $proc.StartInfo.Arguments=(@($arguments | ForEach-Object { '"'+$_+'"' }) -join ' ')
    $title=$null
    try {
        if ([int]$cfg.cpuLimit -gt 0) {
            Initialize-RateLimit
            $jobHandle=[ServerRate]::Configure([uint32]$cfg.cpuLimit)
        }
        . (Join-Path $Root 'monitor.ps1') -LibraryOnly
        $latest=Join-Path $dir 'logs/latest.log'
        $oldLog=Get-Item -LiteralPath $latest -ErrorAction SilentlyContinue
        $meter=@{offset=[long]$oldLog.Length;created=$oldLog.CreationTimeUtc;partial=''}
        if (!$proc.Start()) { throw 'Java failed to start' }
        if ($jobHandle -ne [IntPtr]::Zero) {
            try { [ServerRate]::Apply($jobHandle,$proc.Handle) }
            catch { Write-Warning "CPU cap could not be applied. Server running without limit: $_" }
        }
        if ($Bridge) {
            $Bridge.current=Split-Path $dir -Leaf
            $Bridge.commands=[System.Collections.Concurrent.ConcurrentQueue[string]]::new()
            $Bridge.telemetry=$null; $Bridge.tickProbe=$false
            $Bridge.startedAt=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            $Bridge.instance=[guid]::NewGuid().ToString('N')
            $Bridge.stop=$false; $Bridge.stopping=$false
            $interval=[int]$cfg.liveBackup
            $nextCopy=(Get-Date).AddMinutes([Math]::Max(5,$interval))
            $Bridge.later=$null;$Bridge.copyNow=$false;$Bridge.backupNote=''
            $Bridge.running=$true
        }
        $last=0; $clock=[Diagnostics.Stopwatch]::StartNew()
        if ($cfg.monitor) { try { $title=$host.UI.RawUI.WindowTitle } catch { Write-Log WARN "$_" } }
        while (!$proc.WaitForExit($(if ($Bridge) {250} else {1500}))) {
            if ($Bridge -and !$Bridge.stop) {
                if($Bridge.copyNow -or ($interval -ge 5 -and (Get-Date) -ge $nextCopy)){
                    $Bridge.copyNow=$false
                    Invoke-LiveBackup $dir $proc
                    $nextCopy=(Get-Date).AddMinutes([Math]::Max(5,$interval))
                }
                $later=$Bridge.later
                if($later -and (Get-Date) -ge $later.at){$Bridge.later=$null;$Bridge.commands.Enqueue($later.command)}
                [string]$line=''
                while (!$Bridge.stop -and $Bridge.commands.TryDequeue([ref]$line)) {
                    try { $proc.StandardInput.WriteLine($line); $proc.StandardInput.Flush() }
                    catch { $Bridge.issue='Could not write to the server console.'; break }
                }
            }
            if ($Bridge -and $Bridge.stop -and !$Bridge.stopping) {
                try { $proc.StandardInput.WriteLine('stop'); $proc.StandardInput.Flush(); $Bridge.stopping=$true }
                catch { $Bridge.stop=$false; Write-Warning $_ }
            }
            $seconds=$clock.Elapsed.TotalSeconds
            if (($cfg.monitor -or $Bridge) -and $seconds-$last -ge 1) {
                $last=$seconds
                try { $m=Measure-JavaProcess $proc $meter $seconds } catch { $m=@{} }
                try { Read-TickLog $meter $latest $seconds } catch { }
                if ($null -ne $meter.lagAt -and $seconds-$meter.lagAt -lt 30) {
                    $m.lagMs=$meter.lagMs; $m.lagTicks=$meter.lagTicks
                }
                if ($Bridge) {
                    if ($Bridge.tickProbe -and !$Bridge.stop) {
                        if ($seconds -ge $meter.nextProbe) {
                            $meter.nextProbe=$seconds+10
                            try {
                                $proc.StandardInput.WriteLine('time query gametime')
                                $proc.StandardInput.Flush()
                                $meter.sent=$seconds
                            } catch { $Bridge.tickProbe=$false; $Bridge.issue='Could not write to the server console.' }
                        }
                        if ($null -ne $meter.measured -and $seconds-$meter.measured -lt 20) { $m.estimatedTps=$meter.estimate }
                    } else {
                        $meter.sent=$null; $meter.previous=$null; $meter.measured=$null; $meter.nextProbe=0
                    }
                    $m.at=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                    $Bridge.telemetry=$m
                } else {
                    $label=if ($m.javaPid) {"Java PID $($m.javaPid) | RAM $($m.ram) MiB"} else {'Java | ...'}
                    if ($null -ne $m.cpu) { $label+=" | CPU $($m.cpu)%" }
                    if ($m.lagMs) { $label+=" | Lag $($m.lagMs) ms / $($m.lagTicks) ticks" }
                    try { $host.UI.RawUI.WindowTitle=$label } catch { }
                }
            }
        }
        $script:LastExit=$proc.ExitCode
    } finally {
        if ($jobHandle -ne [IntPtr]::Zero) { [void][ServerRate]::CloseHandle($jobHandle) }
        if ($Bridge) { $Bridge.running=$false; $Bridge.telemetry=$null; $Bridge.tickProbe=$false; $Bridge.address='' }
        $proc.Dispose()
        if ($null -ne $title) { try { $host.UI.RawUI.WindowTitle=$title } catch { Write-Log WARN "$_" } }
    }
}

function Invoke-ServerProcess($dir, $cfg, $java, $ram) {
    $script:LastExit = -1
    $global:LASTEXITCODE = -1
    Push-Location $dir
    try {
        $javaMajor = Get-JavaMajorOf $java
        $jvmFlags = @(Get-JvmFlags ([int]$ram) $javaMajor)
        if($cfg.sample){
            $agent=Join-Path $Root 'Sample.jar'
            if((Get-FileHash -LiteralPath $agent).Hash -ne 'fa44d3b5ff753633dbaa9881b13c858d3d98056f89b320ccc10338bbeb12397e'){throw 'Invalid sampling agent.'}
            $jvmFlags+="-javaagent:$agent"
        }
        if ($javaMajor -ge 11 -and [int]$cfg.cpuCount -gt 0) { $jvmFlags += "-XX:ActiveProcessorCount=$([int]$cfg.cpuCount)" }
        if ($cfg.loader -in @('vanilla','fabric','paper')) {
            Run-ServerJava $java ($jvmFlags+@("-jar",$Config.ServerJar,"nogui")) $cfg $dir
        } else {
            $argsFile = Get-LoaderArguments $dir $cfg
            if ($argsFile) {

                $rel = (Resolve-Path $argsFile.FullName -Relative) -replace '^\.\\', '' -replace '\\', '/'
                Run-ServerJava $java ($jvmFlags+@("@$rel",'nogui')) $cfg $dir
            } else {
                $jar = Get-ChildItem -File | Where-Object { $_.Name -match '^(forge|neoforge)-.*\.jar$' -and $_.Name -notmatch 'installer' } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
                if (-not $jar) { throw 'Forge server jar missing.' }
                Run-ServerJava $java ($jvmFlags+@("-jar",$jar.Name,"nogui")) $cfg $dir
            }
        }

    } finally { Pop-Location }
}

function Test-CleanStop($dir, $code, $started) {
    if ($code -eq 0) { return $true }
    if ($code -eq -1073741510) { return $true }

    return $false
}

function Save-CrashLog($dir,$since=[datetime]::MinValue) {
    $cdir = Join-Path $dir 'crash-logs'
    New-Item -ItemType Directory -Force $cdir | Out-Null
    $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss-fff'
    $saved = @()
    try {
        # only save latest.log if there was a real crash
        $cr = Get-ChildItem (Join-Path $dir 'crash-reports') -Filter *.txt -File -EA SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        $log = Join-Path $dir 'logs/latest.log'
        if ((Test-Path $log) -and (Get-Item $log).LastWriteTime -ge $since) { Copy-Item $log (Join-Path $cdir "crash-$stamp.log"); $saved += "crash-logs/crash-$stamp.log" }
        if ($cr -and $cr.LastWriteTime -ge $since) {

            Copy-Item $cr.FullName (Join-Path $cdir "crash-$stamp-report.txt") -Force
            $saved += "crash-logs\crash-$stamp-report.txt"
        }
        Get-ChildItem $cdir -File | Sort-Object LastWriteTime -Descending | Select-Object -Skip 30 | ForEach-Object { Remove-Item $_.FullName -Force -EA SilentlyContinue }
    } catch {
        Write-Log 'WARN' "Save-CrashLog failed: $($_.Exception.Message)"
    }
    return $saved
}

function Start-McServer($dir) {
    if((Get-Cfg $dir).packDisabled){throw 'This pack is disabled. Enable it from Add-ons.'}
    $cfg = Get-Content (Join-Path $dir 'server.json') -Raw | ConvertFrom-Json
    if($Bridge){
     $warnings=@(Find-Warnings $dir)
     if($warnings.Count){
       foreach($warning in $warnings){Push-Line "Review: $warning"}
       if((Ask 'JAR warnings. Review log. Trust these files and continue? (yes/no)' 'no') -notmatch '^(y|yes)$'){return}
     }
    }
    if ($cfg.javaPath -and ($cfg.javaPath -notmatch '[/\\]java\.exe$' -or !(Test-Path -LiteralPath $cfg.javaPath -PathType Leaf))) { throw 'Invalid Java path' }
    $java = if ($cfg.javaPath) { $cfg.javaPath } else { Get-Java $cfg.mc }
    if ($cfg.javaPath -and ((Get-JavaMajorOf $java) -lt (Get-RequiredJava $cfg.mc) -or ((Get-RequiredJava $cfg.mc) -eq 8 -and (Get-JavaMajorOf $java) -ne 8))) { throw 'Check Java path/version in Tools' }
    if (-not $java) { return }
    $checks=@(Get-HealthRows $dir $cfg $java)
    foreach($check in $checks){Write-Host $check}
    if($checks -match '^FAIL'){throw (($checks -match '^FAIL') -join [Environment]::NewLine)}
    if(($checks -match '^WARN') -and (Ask 'Startup warnings. Review log and continue? (yes/no)' 'no') -notmatch '^(y|yes)$'){return}
    $port = [int]$Config.ServerPort
    $props = Join-Path $dir $Config.PropsFile
    if (Test-Path $props) {
        $line = Get-Content $props | Where-Object { $_ -match '^server-port=(\d+)' } | Select-Object -First 1
        if ($line -match '(\d+)$') { $port = $Matches[1] }
    }
    $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Any,[int]$port)
    try { $listener.Start() } catch { throw "Port $port unavailable: $_" } finally { $listener.Stop() }
    $ip = Get-LanIP
    $shownIp = if ($ip) { $ip } else { '<your-LAN-IP>' }
    Write-Host ''
    if ($Bridge) { $Bridge.address="${shownIp}:$port"; $Bridge.stop=$false; $Bridge.stopping=$false }
    Toast 'Server starting...' "LAN join: ${shownIp}:$port"
    if (!$Bridge) { Write-Host "Type 'stop' (not 'exit') in this window to shut down cleanly." -ForegroundColor DarkGray }

    $ram = $cfg.ramGB
    $autoRestart = [bool](Get-CfgFlag $cfg 'autoRestart' $true)
    if ([bool](Get-CfgFlag $cfg 'autoBackup' $true)) {
        try {
            $worldFolders = @(Get-WorldFolders $dir)
            $backup = New-WorldBackup $dir $null $false
            if ($worldFolders.Count -gt 0 -and -not $backup) {
                Write-Err 'World exists but backup failed - start cancelled.'
                return
            }
        } catch { Write-Err "Backup failed: $($_.Exception.Message)"; return }
    }

    $packHost = $null
    if ($cfg.resourcePackFile) { $packHost = Start-LocalPack $dir $cfg $ip }
    $crashes=@()
    $observer=$null
    try {
    try { $observer=Start-Observer $dir $cfg } catch { Write-Log WARN "Monitor unavailable: $_" }
    while ($true) {
        $started = Get-Date
        $script:LastExit = -1
        try {
            Invoke-ServerProcess $dir $cfg $java $ram
            $code = $script:LastExit
        } catch {
            Write-Host "  [!] Server process failed: $($_.Exception.Message)" -ForegroundColor Red
            $code = -1
        }
        if (Test-CleanStop $dir $code $started) { break }
        if($Bridge -and $Bridge.stopping){$autoRestart=$false; $Bridge.issue="Server exited with code $code during shutdown. Check logs before restarting."}
        $saved = @(Save-CrashLog $dir $started)
        $sig = Get-CrashSignature $dir $started
        Write-Log ERROR "Server exit $code"

        $diag = Get-CrashDiagnosis $sig $cfg
        try {
            Update-ServerJson $dir ([ordered]@{
                lastRunAt = (Get-Date).ToString('o'); lastExitCode = $code
                lastCrashAt = (Get-Date).ToString('o')
                lastCrashDiagnosis = if ($diag) { $diag.Tag } else { 'unknown' }
                lastCrashSummary = if ($diag) { $diag.Cause } else { "Exit $code" }
            })
        } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
        foreach ($f in $saved) { Write-Host "  Log saved: $f" -ForegroundColor Yellow }
        Show-CrashDiagnosis $dir $code $diag $cfg
        if (-not $autoRestart) { if($Bridge -and !$Bridge.issue){$Bridge.issue="Unexpected exit $code. Check crash-logs."};break }
        $now = Get-Date
        $crashes = @($crashes | Where-Object { ($now - $_).TotalMinutes -lt 10 }) + $now
        if ($crashes.Count -ge 4) { Write-Host '  Crashed 4x in 10 min - not restarting.' -ForegroundColor Red; break }
        if (-not (Wait-RestartCountdown 10)) { Write-Host '  Restart cancelled.' -ForegroundColor Yellow; break }
    }
    } finally {
        if ($observer -and !$observer.HasExited) { $observer.Kill() }
        Stop-PackHost $packHost
    }
}
# ================================================================ PHASE 7: IMPORT
function Detect-ImportType($path) {
    $ext = [IO.Path]::GetExtension($path).ToLower()
    if ($ext -eq '.jar') {
        try {
            $z = [IO.Compression.ZipFile]::OpenRead($path)
            try {
                $names = @($z.Entries | ForEach-Object { $_.FullName })
                $isFabric = $names -contains 'fabric.mod.json'
                $isForge  = ($names -contains 'META-INF/mods.toml') -or ($names -contains 'META-INF/neoforge.mods.toml')
                $isBukkit = ($names -contains 'plugin.yml') -or ($names -contains 'paper-plugin.yml')
                $isProxy  = ($names -contains 'bungee.yml') -or ($names -contains 'velocity-plugin.json')
                if ($isProxy)  { return @{ Kind = 'unknown'; Reason = 'Proxy plugin (Bungee/Velocity), not for a Minecraft server.' } }
                if ($isBukkit) { return @{ Kind = 'plugin'; Loader = 'paper' } }
                if ($isFabric) { return @{ Kind = 'mod'; Loader = 'fabric' } }
                if ($isForge)  { return @{ Kind = 'mod'; Loader = 'forge' } }
                return @{ Kind = 'unknown'; Reason = 'JAR is not a recognized mod/plugin.' }
            } finally { $z.Dispose() }
        } catch { return @{ Kind = 'unknown'; Reason = 'Cannot open JAR.' } }
    }
    if ($ext -eq '.zip') {
        try {
            $z = [IO.Compression.ZipFile]::OpenRead($path)
            try {
                $names = @($z.Entries | ForEach-Object { $_.FullName })
                $hasMeta   = $names -contains 'pack.mcmeta'
                $hasAssets = @($names | Where-Object { $_ -like 'assets/*' }).Count -gt 0
                $hasData   = @($names | Where-Object { $_ -like 'data/*' }).Count -gt 0
                if (-not $hasMeta) { return @{ Kind = 'unknown'; Reason = 'ZIP has no pack.mcmeta.' } }
                if ($hasData -and -not $hasAssets) { return @{ Kind = 'datapack' } }
                if ($hasAssets -and -not $hasData) { return @{ Kind = 'resourcepack' } }
                if ($hasAssets) { return @{ Kind = 'resourcepack' } }
                return @{ Kind = 'unknown'; Reason = 'ZIP has pack.mcmeta but no data/ or assets/.' }
            } finally { $z.Dispose() }
        } catch { return @{ Kind = 'unknown'; Reason = 'Cannot open ZIP.' } }
    }
    if ($ext -in @('.properties','.cfg','.conf','.toml','.yaml','.yml','.json','.txt')) {
        try {
            $head = (Get-Content $path -TotalCount 60 -EA Stop) -join "`n"
            if ($ext -eq '.json') { try { $null = $head | ConvertFrom-Json; return @{ Kind = 'config' } } catch { return @{ Kind = 'unknown'; Reason = 'Invalid JSON.' } } }
            if ($head -match '(?m)^\s*[\w.-]+\s*[:=]') { return @{ Kind = 'config' } }
            return @{ Kind = 'unknown'; Reason = 'Not a config file (no key=value lines).' }
        } catch { return @{ Kind = 'unknown'; Reason = 'Cannot read file.' } }
    }
    return @{ Kind = 'unknown'; Reason = "Unsupported extension '$ext'." }
}

function Import-ScanFolder($folder, [bool]$recursive = $false) {
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
        Write-Err "Not a folder: $folder"; return @()
    }
    $files = @(Get-ChildItem -LiteralPath $folder -File -Recurse:$recursive -EA SilentlyContinue |
        Where-Object { $_.Extension -in @('.jar','.zip','.properties','.json','.toml','.yaml','.yml','.cfg','.conf','.txt') })
    if ($files.Count -eq 0) { Write-Host '  No importable files.' -ForegroundColor Yellow; return @() }
    $out = @()
    foreach ($f in $files) {
        $t = Detect-ImportType $f.FullName
        $out += [pscustomobject]@{ Path = $f.FullName; Name = $f.Name; Size = $f.Length; Kind = $t.Kind; Loader = $t.Loader; Reason = $t.Reason }
    }
    return $out
}

function Import-PlaceFile($file, $dir, $cfg) {
    $t = Detect-ImportType $file.FullName
    $serverLoader = $cfg.loader
    $mc = $cfg.mc

    if ($t.Kind -eq 'mod') {
        if ($serverLoader -eq 'paper' -or $serverLoader -eq 'vanilla') {
            Write-Err "'$($file.Name)' is a MOD, server is '$serverLoader' (mods need Fabric/Forge/NeoForge)."; return $false
        }
        if ($t.Loader -and $t.Loader -ne $serverLoader) {
            Write-Host "  [!] Mod for $($t.Loader), server is $serverLoader." -ForegroundColor Yellow
            if ((Ask 'Add anyway? (y/n)' 'n') -ne 'y') { return $false }
        }
        if (Test-JarClientOnly $file.FullName) {
            Write-Host "  [!] Client-only mod. Adding it can crash the server." -ForegroundColor Yellow
            if ((Ask 'Still add? (y/n)' 'n') -ne 'y') { return $false }
        }
        $dest = Join-Path (Join-Path $dir $Config.ModsDir) $file.Name
        New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
        if (Test-Path -LiteralPath $dest) { throw 'File already exists. Use Update.' }
        Assert-ModSet $dir @($file.FullName)
        Link-CachedFile $file.FullName $dest
        Write-Host "  Added: mods\$($file.Name)" -ForegroundColor Green
        return $true
    }
    if ($t.Kind -eq 'plugin') {
        if ($serverLoader -ne 'paper') { Write-Err "'$($file.Name)' is a plugin, server is '$serverLoader' (plugins need Paper)."; return $false }
        $dest = Join-Path (Join-Path $dir $Config.PluginsDir) $file.Name
        New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
        Copy-Item -LiteralPath $file.FullName $dest -Force
        Write-Host "  Added: plugins\$($file.Name)" -ForegroundColor Green
        return $true
    }
    if ($t.Kind -eq 'resourcepack') {
        $isRequired = (Ask 'Force this pack on all players? (y/n)' 'n') -eq 'y'
        $dest = Join-Path (Join-Path $dir 'resourcepacks') $file.Name
        New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
        Copy-Item -LiteralPath $file.FullName $dest -Force
        $script:PackCandidates += [pscustomobject]@{ Path = $dest; Url = $null; Label = $file.Name; Plugin = 'imported'; Sha1 = (Get-FileHash $dest -Algorithm SHA1).Hash.ToLower() }
        if ($isRequired) { Apply-ResourcePack $dir }
        else { Write-Host "  Added: resourcepacks\$($file.Name) (not forced)" -ForegroundColor Green }
        return $true
    }
    if ($t.Kind -eq 'datapack') {
        $dest = Join-Path (Join-Path (Join-Path $dir 'world') 'datapacks') $file.Name
        New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
        Copy-Item -LiteralPath $file.FullName $dest -Force
        Write-Host "  Added: world\datapacks\$($file.Name)" -ForegroundColor Green
        return $true
    }
    if ($t.Kind -eq 'config') {
        $targets = @("$($Config.ConfigDir)\                (mod / global configs)", "$($Config.ConfigDir)\<sub>\      (subfolder of your choice)", "$($Config.PluginsDir)\<sub>\  (plugin configs)", "$($Config.PropsFile) (overwrite - NOT recommended)", '<< Cancel')
        $i = Menu "Where should '$($file.Name)' go?" $targets
        if ($i -lt 0 -or $i -ge 4) { return $false }
        $name = $file.Name
        switch ($i) {
            0 { $base = Join-Path $dir $Config.ConfigDir }
            1 { $sub = Ask 'Subfolder in config' ([IO.Path]::GetFileNameWithoutExtension($file.Name)); $base = Join-Path $dir (Join-Path $Config.ConfigDir $sub) }
            2 { $sub = Ask 'Plugin folder name' ''; if (-not $sub) { return $false }; $base = Join-Path $dir (Join-Path $Config.PluginsDir $sub) }
            3 { if ((Ask "Overwrite $($Config.PropsFile)? (y/n)" 'n') -ne 'y') { return $false }; $base = $dir; $name = $Config.PropsFile }
        }
        New-Item -ItemType Directory -Force $base | Out-Null
        $dest = Join-Path $base $name
        if (Test-Path $dest) { $bak = "$dest.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')"; Copy-Item $dest $bak -Force; Write-Host "  Backup: $(Split-Path $bak -Leaf)" -ForegroundColor DarkGray }
        Copy-Item -LiteralPath $file.FullName $dest -Force
        Write-Host "  Added: $dest" -ForegroundColor Green
        return $true
    }
    Write-Err "$($file.Name): $($t.Reason)"
    return $false
}

function Import-FromPath($dir, $cfg) {
    $in = (Read-Host "`nPaste FILE or FOLDER path to import").Trim().Trim('"')
    if (-not $in) { return }
    if (-not (Test-Path -LiteralPath $in)) { Write-Err 'Path does not exist.'; return }
    if (Test-Path -LiteralPath $in -PathType Leaf) {
        $t = Detect-ImportType $in
        if ($t.Kind -eq 'unknown') { Write-Err "Cannot import: $($t.Reason)"; return }
        [void](Import-PlaceFile (Get-Item -LiteralPath $in) $dir $cfg)
        return
    }
    Write-Host "`nScanning '$in' ..." -ForegroundColor DarkGray
    $items = @(Import-ScanFolder $in $false)
    if ($items.Count -eq 0) { return }
    while ($true) {
        $rows = @($items | ForEach-Object {
            $tag = switch ($_.Kind) { 'mod' {"[mod/$($_.Loader)]"} 'plugin' {'[plugin]'} 'resourcepack' {'[resourcepack]'} 'datapack' {'[datapack]'} 'config' {'[config]'} default {'[skip]'} }
            '{0,-14} {1,-50} ({2,8:N0} KB)' -f $tag, $_.Name, ($_.Size / 1KB)
        })
        $rows += '<< Done'
        $sel = Menu "Pick a file (Enter = show options)" $rows
        if ($sel -lt 0 -or $sel -ge $items.Count) { return }
        $choice = (Read-Host "Add '$($items[$sel].Name)'? 'a'=just this, 'all'=everything compatible, or '1 3 5'=numbers, 'n'=cancel").Trim().ToLower()
        $toAdd = @()
        switch ($choice) {
            'all' { $toAdd = @($items | Where-Object { $_.Kind -ne 'unknown' }) }
            'a'   { $toAdd = @($items[$sel]) }
            default {
                $nums = @([regex]::Matches($choice, '\d+') | ForEach-Object { [int]$_.Value })
                if ($nums.Count -gt 0) { $toAdd = @($nums | Where-Object { $_ -ge 1 -and $_ -le $items.Count } | ForEach-Object { $items[$_ - 1] }) }
                else { continue }
            }
        }
        $added = 0; $skipped = 0
        foreach ($it in $toAdd) {
            if ($it.Kind -eq 'unknown') { $skipped++; continue }
            if (Import-PlaceFile (Get-Item -LiteralPath $it.Path) $dir $cfg) { $added++ } else { $skipped++ }
        }
        Toast 'Import finished' "$added added, $skipped skipped"
        if ($choice -ne 'all') { return }
    }
}

# ================================================================ PHASE 8: CONFIG EDITOR
function Find-ConfigFiles($dir) {
    $out = @()
    foreach ($base in @((Join-Path $dir $Config.ConfigDir), (Join-Path $dir $Config.PluginsDir))) {
        if (-not (Test-Path $base)) { continue }
        $out += @(Get-ChildItem $base -Recurse -File -EA SilentlyContinue |
            Where-Object { $_.Extension -in @('.properties','.json','.toml','.yaml','.yml','.cfg','.conf') -and $_.FullName -notmatch '\\(cache|logs?|data)\\' })
    }
    return $out | Sort-Object FullName
}

function Read-JsonPreservingOrder($path) {
    if ($IsPS7) {
        try { return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop) }
        catch { throw "Invalid JSON in '$path': $($_.Exception.Message)" }
    }
    try {
        Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue
        $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $js.MaxJsonLength = [int]::MaxValue
        $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        # Validate through JavaScriptSerializer, then retain source property order from PS 5.1's ordered PSCustomObject view.
        [void]$js.DeserializeObject($raw)
        $orderedRoot = $raw | ConvertFrom-Json -ErrorAction Stop
        return (ConvertTo-OrderedJsonValue $orderedRoot)
    } catch { throw "Invalid JSON in '$path': $($_.Exception.Message)" }
}

function ConvertTo-OrderedJsonValue($value) {
    if ($null -eq $value) { return $null }
    if ($value -is [System.Collections.IDictionary]) {
        $ordered = [ordered]@{}
        foreach ($key in $value.Keys) { $ordered[[string]$key] = ConvertTo-OrderedJsonValue $value[$key] }
        return $ordered
    }
    if ($value -is [pscustomobject]) {
        $ordered = [ordered]@{}
        foreach ($property in $value.PSObject.Properties) { $ordered[$property.Name] = ConvertTo-OrderedJsonValue $property.Value }
        return $ordered
    }
    if ($value -is [System.Collections.IEnumerable] -and $value -isnot [string]) {
        $items = @()
        foreach ($item in $value) { $items += ,(ConvertTo-OrderedJsonValue $item) }
        return ,$items
    }
    return $value
}

function Write-JsonPreservingOrder($path, $obj) {
    if ($IsPS7) { $json = $obj | ConvertTo-Json -Depth 20 -ErrorAction Stop }
    else {
        Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue
        $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $js.MaxJsonLength = [int]::MaxValue
        $json = $js.Serialize($obj)
    }
    Write-Utf8NoBom $path $json
}

function Read-ConfigEntries($path) {
    $ext = [IO.Path]::GetExtension($path).ToLower()
    $entries = @()
    if ($ext -eq '.json') {
        try { $obj = Read-JsonPreservingOrder $path } catch { Write-Log 'WARN' "Read-ConfigEntries JSON '$path': $($_.Exception.Message)"; Write-Host "  [!] Invalid JSON in '$path': $($_.Exception.Message)" -ForegroundColor Yellow; return $null }
        $script:__flat = @()
        function Flatten($o, $prefix) {
            if ($null -eq $o) { return }
            if ($o -is [System.Collections.IDictionary]) {
                foreach ($key in $o.Keys) {
                    $k = if ($prefix) { "$prefix.$key" } else { [string]$key }
                    Flatten $o[$key] $k
                }
            } elseif ($o -is [pscustomobject]) {
                foreach ($prop in $o.PSObject.Properties) {
                    $k = if ($prefix) { "$prefix.$($prop.Name)" } else { $prop.Name }
                    Flatten $prop.Value $k
                }
            } elseif ($o -is [System.Collections.IEnumerable] -and $o -isnot [string]) {
                $idx = 0
                foreach ($item in $o) { Flatten $item "$prefix[$idx]"; $idx++ }
            } else {
                $script:__flat += [pscustomobject]@{ Key = $prefix; Display = $prefix; LineNo = 0; Format = 'json'; Value = "$o" }
            }
        }
        Flatten $obj ''
        return $script:__flat
    }
    $lines = @(Get-Content -LiteralPath $path -Encoding UTF8)
    $section = ''
    $yamlStack = @()
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $raw = $lines[$i]
        $line = $raw.TrimStart()
        if ($line -match '^\s*$') { continue }
        if ($line -match '^[#;]' -or $line -match '^//') { continue }
        if ($ext -eq '.toml' -and $line -match '^\[([^\]]+)\]') { $section = $Matches[1]; continue }
        if ($ext -in @('.yaml', '.yml')) {
            if ($raw -match '^(\s*)([\w.\-]+)\s*:\s*(.*)$') {
                $indent = $Matches[1].Length; $k = $Matches[2]; $v = $Matches[3].TrimEnd()
                while ($yamlStack.Count -gt 0 -and $yamlStack[-1].indent -ge $indent) {
                    if ($yamlStack.Count -eq 1) { $yamlStack = @() } else { $yamlStack = $yamlStack[0..($yamlStack.Count - 2)] }
                }
                $parentPrefix = (@($yamlStack | ForEach-Object { $_.key }) -join '.')
                $display = if ($parentPrefix) { "$parentPrefix.$k" } else { $k }
                if (-not [string]::IsNullOrWhiteSpace($v)) {
                    $entries += [pscustomobject]@{ Key = $display; Display = $display; LineNo = ($i + 1); Format = 'yaml'; Value = $v; Indent = $indent }
                }
                $yamlStack += @{ indent = $indent; key = $k }
            }
            continue
        }
        if ($line -match '^([^=]+?)\s*[=:]\s*(.*)$') {
            $k = $Matches[1].Trim(); $v = $Matches[2].Trim()
            $display = if ($section) { "$section.$k" } else { $k }
            $fmt = if ($ext -eq '.toml') { 'toml' } else { 'prop' }
            $entries += [pscustomobject]@{ Key = $display; Display = $display; LineNo = ($i + 1); Format = $fmt; Value = $v }
        }
    }
    return $entries
}

function Write-ConfigEntryValue($path, $entry, $newValue) {
    $bak = "$path.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    Copy-Item $path $bak -Force
    if ($entry.Format -eq 'json') {
        $obj = Read-JsonPreservingOrder $path
        $parts = @()
        foreach ($seg in $entry.Key -split '\.') {
            if ($seg -match '^([^\[]+)((?:\[\d+\])+)$') {
                $parts += $Matches[1]
                foreach ($m in [regex]::Matches($Matches[2], '\[(\d+)\]')) { $parts += [int]$m.Groups[1].Value }
            } else { $parts += $seg }
        }
        $cur = $obj
        for ($p = 0; $p -lt $parts.Count - 1; $p++) {
            $seg = $parts[$p]
            if ($seg -is [int]) { $cur = $cur[$seg] }
            elseif ($cur -is [System.Collections.IDictionary]) {
                if (-not $cur.Contains($seg) -or $null -eq $cur[$seg]) { $cur[$seg] = [ordered]@{} }
                $cur = $cur[$seg]
            } else {
                if ($null -eq $cur.$seg) { $cur | Add-Member -NotePropertyName $seg -NotePropertyValue ([pscustomobject]@{}) -Force }
                $cur = $cur.$seg
            }
        }
        $last = $parts[-1]
        if ($last -is [int]) { $cur[$last] = $newValue }
        elseif ($cur -is [System.Collections.IDictionary]) { $cur[$last] = $newValue }
        else { $cur | Add-Member -NotePropertyName $last -NotePropertyValue $newValue -Force }
        Write-JsonPreservingOrder $path $obj
        return $bak
    }
    $lines = @(Get-Content -LiteralPath $path -Encoding UTF8)
    $idx = $entry.LineNo - 1
    if ($idx -lt 0 -or $idx -ge $lines.Count) { throw 'Line moved - abort.' }
    if ($entry.Format -eq 'yaml') {
        # Reconstruct the full path at write time so stale leaf-name matches cannot target siblings.
        $stack = @(); $foundLine = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '^(\s*)([\w.\-]+)\s*:\s*(.*)$') {
                $indent = $Matches[1].Length; $key = $Matches[2]
                while ($stack.Count -gt 0 -and $stack[-1].indent -ge $indent) {
                    if ($stack.Count -eq 1) { $stack = @() } else { $stack = $stack[0..($stack.Count - 2)] }
                }
                $prefix = (@($stack | ForEach-Object { $_.key }) -join '.')
                $full = if ($prefix) { "$prefix.$key" } else { $key }
                if ($full -eq $entry.Key -and $i -eq $idx) { $foundLine = $i }
                if (-not [string]::IsNullOrWhiteSpace($Matches[3])) { $stack += @{ indent = $indent; key = $key } }
                else { $stack += @{ indent = $indent; key = $key } }
            }
        }
        if ($foundLine -lt 0) { throw "YAML path '$($entry.Key)' moved or changed; abort." }
    }
    $raw = $lines[$idx]; $body = $raw.TrimEnd(); $trailComment = ''
    if ($body -match '^(.*?)(\s+[#;].*)$') { $body = $Matches[1]; $trailComment = $Matches[2] }
    switch ($entry.Format) {
        'yaml' { if ($body -match '^(\s*[\w.\-]+\s*:\s*)(.*)$') { $newLine = $Matches[1] + $newValue + $trailComment } else { throw 'Bad YAML line - abort.' } }
        'toml' { if ($body -match '^(\s*[\w.\-"]+\s*=\s*)(.*)$') { $newLine = $Matches[1] + $newValue + $trailComment } else { throw 'Bad TOML line - abort.' } }
        default { if ($body -match '^(\s*[^=:]+?\s*[=:]\s*)(.*)$') { $newLine = $Matches[1] + $newValue + $trailComment } else { throw 'Bad line - abort.' } }
    }
    $lines[$idx] = $newLine
    [IO.File]::WriteAllLines($path, [string[]]$lines, [Text.UTF8Encoding]::new($false))
    return $bak
}

function Edit-ConfigFile($path) {
    $entries = @(Read-ConfigEntries $path)
    if (-not $entries -or $entries.Count -eq 0) { Write-Host "  No editable entries in '$path'." -ForegroundColor Yellow; return }
    while ($true) {
        $entries = @(Read-ConfigEntries $path)
        $rows = @($entries | ForEach-Object {
            $v = $_.Value; if ($v.Length -gt 60) { $v = $v.Substring(0, 57) + '...' }
            '{0,-45} = {1}' -f $_.Display, $v
        })
        $rows += '<< Back'
        $i = Menu "Config: $(Split-Path $path -Leaf)   (Enter = edit)" $rows
        if ($i -lt 0 -or $i -ge $entries.Count) { return }
        $e = $entries[$i]
        Write-Host ''
        Write-Host "  Key    : $($e.Display)" -ForegroundColor Yellow
        Write-Host "  Current: $($e.Value)" -ForegroundColor White
        Write-Host '  Enter a new value, or "." = keep, "-" = empty string' -ForegroundColor DarkGray
        $nv = Read-Host '  New value'
        if ($nv -eq '.') { continue }
        if ($nv -eq '-') { $nv = '' }
        if ($e.Value -match '^"(.*)"$' -and $nv -notmatch '^".*"$') { $nv = '"' + $nv + '"' }
        if ($e.Value -match "^'(.*)'$" -and $nv -notmatch "^'.*'$") { $nv = "'" + $nv + "'" }
        try { $bak = Write-ConfigEntryValue $path $e $nv; Write-Host "  Saved. Backup: $(Split-Path $bak -Leaf)" -ForegroundColor Green }
        catch { Write-Err "Save failed: $($_.Exception.Message)" }
    }
}

function Edit-ServerConfigs($dir) {
    $configs = @(Find-ConfigFiles $dir)
    if ($configs.Count -eq 0) { Write-Host '  No config files yet (start the server once first).' -ForegroundColor Yellow; return }
    $i = Menu 'Which config file?' @($configs | ForEach-Object { $rel = $_.FullName.Substring($dir.Length + 1); '{0}   ({1:N0} KB)' -f $rel, ($_.Length / 1KB) })
    if ($i -lt 0) { return }
    Edit-ConfigFile $configs[$i].FullName
}

# ================================================================ MODS INSTALLER
function Get-CfLoaderType($loader) {
    switch ($loader) { 'forge' { return 1 } 'fabric' { return 4 } 'neoforge' { return 6 } 'quilt' { return 5 } }
    return 0
}

function Test-ClientOnlyJar($jar) {
    return (Test-JarClientOnly $jar)

}

function Save-ModJar($url, $dir, $baseName, $sha1, $checkSide) {
    $mods = Join-Path $dir $Config.ModsDir
    New-Item -ItemType Directory -Force $mods | Out-Null
    $safe = ("$baseName" -replace '[^A-Za-z0-9._-]+', '-').Trim('-')
    if (-not $safe) { $safe = 'mod' }
    if ($safe -notmatch '\.jar$') { $safe += '.jar' }
    $cached = $null
    try {
        if (!$sha1) {
            $expected = Ask 'No publisher hash. Enter trusted SHA256 or type TRUST to accept unverified file' ''
            if ($expected -ne 'TRUST' -and $expected -notmatch '^[a-f0-9]{64}$') { throw 'Cancelled' }
        }
        $cached = Get-CachedFile $url $sha1 $safe
        if (!$sha1 -and $expected -ne 'TRUST' -and (Get-FileHash -LiteralPath $cached).Hash -ne $expected) { throw 'SHA256 mismatch' }
        if (-not (Test-ZipFile $cached)) {
            Write-Err 'Not a valid .jar.'
            if ($cached -like "$TmpDir*") { Remove-Item $cached -Force -EA SilentlyContinue }
            return $null
        }
        if ($checkSide -and (Test-ClientOnlyJar $cached)) {
            Write-Host "  [!] '$baseName' is client-only - skipped." -ForegroundColor Yellow
            if ($cached -like "$TmpDir*") { Remove-Item $cached -Force -EA SilentlyContinue }
            return $null
        }
        $dest = Join-Path $mods $safe
        if (Test-Path -LiteralPath $dest) { throw "Filename collision: $safe" }
        Assert-NewMod $cached $mods
        if (!$Staging) { Assert-ModSet $dir @($cached) }
        Link-CachedFile $cached $dest
        Write-Host "  Installed: mods\$safe" -ForegroundColor Green
        try { Scan-JarForPack $dest $dir }
        catch { Write-Log 'WARN' "Scan-JarForPack failed: $($_.Exception.Message)" }
        return $dest
    } finally {
        if ($cached -and (Split-Path $cached -Parent) -eq $TmpDir) { Remove-Item -LiteralPath $cached -Force -EA SilentlyContinue }
    }

}

function Request-Optimization($mc,$loader) {
    Write-Host "Minecraft $mc / $loader" -ForegroundColor Cyan
    if ($loader -in 'fabric','forge','neoforge') {
        Write-Host 'Install compatible stable server mods from Modrinth (Lithium, FerriteCore, ModernFix).'
    } else {
        Write-Host 'This server cannot load mods. Use view distance up to 8 and simulation distance up to 6 instead.'
    }
    return ((Ask 'Do you want to optimize this server? (yes/no)' 'no') -match '^(y|yes)$')
}
function Enable-Optimization($dir,$mc,$loader) {
    if ($loader -notin 'fabric','forge','neoforge') {
        $path=Join-Path $dir $Config.PropsFile
        $patch=@{'view-distance'=[math]::Min(8,[int](Get-Prop $path 'view-distance' 10))}
        if ($mc -match '^1\.(\d+)' -and [int]$Matches[1] -lt 18) { Write-Host 'Legacy settings' }
        else { $patch['simulation-distance']=[math]::Min(6,[int](Get-Prop $path 'simulation-distance' 10)) }
        Set-Props $path $patch
        Write-Host 'Applied server distance settings.' -ForegroundColor Green
        return
    }
    $catalog=[ordered]@{gvQqBUqZ='Lithium';uXXizFIs='FerriteCore';nmDcB62a='ModernFix'}
    $applied=@()
    foreach ($project in $catalog.Keys) {
        $title=$catalog[$project]
        try {
            Write-Host "Checking $title for $mc / $loader ..."
            if (Install-ModHit @{Source='Modrinth';Id=$project;Title=$title} $dir $mc $loader -Automatic) {
                $applied+=$title
                Write-Host "$title ready." -ForegroundColor Green
            }
        } catch {
            Write-Host "Skipped $title - $($_.Exception.Message)" -ForegroundColor Yellow
            Write-Log WARN "Optimization: $title $_"
            if ("$_" -match 'User cancelled') { break }
        }
    }
    if (!$applied.Count) { Write-Warning 'No optimization mod was added. Check installed mods and available releases.' }
    else { Write-Host "Ready for server start: $($applied -join ', ')" }
}

function Select-ModBuild($source,$project,$mc,$loader,$pin,$installed,$dependency=$false) {
    $mrSource = $source -eq 'Modrinth'
    if ($mrSource) {
        if ($Automatic) {
            $builds=@(Get-VersionsFor -Source Modrinth -ProjectId $project -Mc $mc -Loader $loader | Where-Object { $_.version_type -eq 'release' })
        } else { $builds = @(Get-JsonCached "$MR/project/$project/version" 5) }
    } else {
        $offset = 0
        $ids = @{}
        $builds = @(while ($true) {
            Write-Progress -Activity 'Loading CurseForge builds' -Status "$offset files"
            $page = Get-JsonCached "$CF/mods/$project/files?pageSize=50&index=$offset" 5 @{'x-api-key'=$script:CfKey}
            Write-Progress -Activity 'Loading CurseForge builds' -Completed
            $batch = @($page.data | Where-Object { $_ -and $_.id })
            if (!$batch.Count) { break }
            $before = $ids.Count
            foreach ($file in $batch) {
                if (!$ids.ContainsKey($file.id)) {
                    $ids[$file.id] = $true
                    if ($file.fileName -match '\.jar$' -and !$file.isServerPack) { $file }
                }
            }
            $offset += $batch.Count
            if ($ids.Count -eq $before) { Write-Host 'Repeated API page; list may be incomplete.'; break }
            if ($null -ne $page.pagination.totalCount) {
                if ($offset -ge $page.pagination.totalCount) { break }
            } elseif ($batch.Count -lt 50) { break }
        })
    }
    $rows = @(foreach ($b in $builds) {
        if ($mrSource) {
            if (!($b.files | Where-Object { $_.filename -match '\.jar$' })) { continue }
            $games = @($b.game_versions)
            $loaders = @($b.loaders)
            $name = $b.version_number
            $date = $b.date_published
            $kind = $b.version_type
        } else {
            $games = @($b.gameVersions | Where-Object { $_ -match '^\d' })
            $loaders = @($b.gameVersions | Where-Object { $_ -match '^(forge|fabric|quilt|neoforge|rift|liteloader)$' })
            $name = $b.fileName
            $date = $b.fileDate
            $kind = switch ($b.releaseType) { 1 {'release'} 2 {'beta'} 3 {'alpha'} default {'?'} }
        }
        $match = $games -contains $mc -and $loaders -contains $loader
        $tag=if ($match) { 'MC+Loader' } elseif (($games.Count -and $mc -notin $games) -or ($loaders.Count -and $loader -notin $loaders)) { 'Mismatch' } else { 'Unknown' }
        $when = try { [datetime]$date } catch { [datetime]::MinValue }
        $jar = if ($mrSource) { $b.files | Where-Object { $_.filename -match '\.jar$' } | Sort-Object primary -Descending | Select-Object -First 1 } else { $b }
        $size = if ($mrSource) { $jar.size } else { $b.fileLength }
        $sha = if ($mrSource) { $jar.hashes.sha1 } else { ($b.hashes | Where-Object algo -eq 1 | Select-Object -First 1).value }
        $mark = if ($sha -and $installed -contains $sha) { 'Installed ' } else { '' }
        $label = "$mark[$tag] $name | $kind | $($loaders -join '/') | MC $($games -join ',') | $($when.ToString('yyyy-MM-dd')) | $($b.id)"
        if ($size) { $label += ' | {0:N2} MB' -f ($size/1MB) }
        $pinned = $pin -and ("$($b.id)" -ceq "$pin" -or $name -eq $pin)
        [pscustomobject]@{Build=$b; Fits=$match; Stable=($kind -eq 'release'); Kind=$kind; Date=$when; Label=$label; Pin=$pinned}
    })
    $all = @($rows | Sort-Object Pin,Fits,Stable,Date -Descending)
    if (!$all.Count) { throw 'No JAR builds available' }
    if ($dependency) {
        $best = $all | Where-Object { $_.Fits -and (!$pin -or $_.Pin) } | Select-Object -First 1
        if (!$best) { throw "No compatible dependency $project $pin" }
        return $best.Build
    }
    if ($pin -and !$all[0].Pin) { Write-Host "Version $pin unavailable. Choose a different build." -ForegroundColor Yellow }
    $term=''; $channel=''; $index=0
    while ($true) {
        $rows = @($all | Where-Object { (!$channel -or $_.Kind -eq $channel) -and $_.Label.IndexOf($term,[StringComparison]::OrdinalIgnoreCase) -ge 0 })
        $labels = @($rows | ForEach-Object { if ($_.Pin) { "LINK $($_.Label)" } else { $_.Label } })
        $index = Menu "$source $project | $mc $loader | $($rows.Count) builds" ($labels + @('Search versions','Release / Beta / Alpha','Reset filters')) $index
        if ($null -eq $index -or $index -lt 0) { return $null }
        if ($index -ge $rows.Count) {
            switch ($index-$rows.Count) {
                0 { $term = Ask 'Version, date, MC, loader or ID' '' }
                1 { $k = Menu 'Channel' @('All','Release','Beta','Alpha'); if ($k -ge 0) { $channel=@('','release','beta','alpha')[$k] } }
                2 { $channel=''; $term='' }
            }
            $index=0; continue
        }
        $row=$rows[$index]
        Write-Host $row.Label -ForegroundColor Cyan
        if (!$row.Fits) {
            if ($filterMc -or $filterLoader -or $filterSide -or $row.Label -notmatch '\[Unknown\]') { Write-Warning 'Not compatible. For incomplete metadata use Show all.'; continue }
            if ((Ask 'Missing compatibility metadata. Type INSTALL to proceed at your own risk' '') -ne 'INSTALL') { continue }
        }
        $action=Menu 'MC and loader match only' @('Download selected version','Changelog','Back')
        if ($action -eq 0) { return $row.Build }
        if ($action -eq 1) {
            try {
                if ($mrSource) { Write-Host $row.Build.changelog }
                else { Write-Host ((Cf-Get "/mods/$project/files/$($row.Build.id)/changelog").data -replace '<[^>]+>',' ') }
            } catch { Write-Err "$_" }
            [void](Read-Host 'Enter')
        }
    }

}

function Edit-Filters {
    while ($true) {
        $n=Menu 'Search filters' @("Minecraft: $filterMc","Loader: $filterLoader","Hide client-only: $filterSide","Sort: $order",'Show all','Back')
        switch ($n) {
            0 { $script:filterMc=!$filterMc }
            1 { $script:filterLoader=!$filterLoader }
            2 { $script:filterSide=!$filterSide }
            3 { $k=Menu 'Order' @('Relevance','Downloads','Updated','Published'); if ($k -ge 0) { $script:order=@('relevance','downloads','updated','newest')[$k] } }
            4 { $script:filterMc=$script:filterLoader=$script:filterSide=$false }
            default { return }
        }
        foreach ($key in 'filterMc','filterLoader','filterSide','order') {
            $options | Add-Member -NotePropertyName $key -NotePropertyValue (Get-Variable -Name $key -Scope Script -ValueOnly) -Force
        }
        Save-Preferences
    }
}
function Find-ModPage($q,$mc,$loader,$page,$mode) {
    $query=[uri]::EscapeDataString($q)
    $offset=25*$page
    $script:more=$false
    if ($mode -ne 1) {
        try {
            $facets=@('["project_type:mod"]')
            if ($filterMc) { $facets+='["versions:'+$mc+'"]' }
            if ($filterLoader) { $facets+='["categories:'+$loader+'"]' }
            $filters=[uri]::EscapeDataString('['+($facets -join ',')+']')
            $idx=if (!$q -and $order -eq 'relevance') {'downloads'} else {$order}
            $res=Get-JsonCached "$MR/search?query=$query&index=$idx&limit=25&offset=$offset&facets=$filters" 5
            if ($res.total_hits -gt ($offset+25)) { $script:more=$true }
            $rows=@($res.hits)
            if($q -and !$page -and $idx -ne 'relevance'){
                try {
                    $best=Get-JsonCached "$MR/search?query=$query&index=relevance&limit=10&offset=0&facets=$filters" 5
                    $rows+=@($best.hits | Where-Object {(Get-SearchRank $_ (Get-SearchName $q)) -le 1})
                } catch { Write-Verbose 'Relevance lookup unavailable' }
            }
            foreach ($m in $rows) {
                if ($filterSide -and $m.server_side -eq 'unsupported') { continue }
                $side=switch ($m.server_side) { 'unsupported' {'Client only'} 'optional' {'Server OK'} 'required' {'Server OK'} default {'Unknown'} }
                [pscustomobject]@{Source='Modrinth';Id=$m.project_id;Slug=$m.slug;Icon=$m.icon_url;Summary=$m.description;Title=$m.title;Downloads=$m.downloads;Updated=$m.date_modified;Published=$m.date_created;Side=$side;Url="https://modrinth.com/mod/$($m.slug)"}
            }
        } catch { Write-Err "Modrinth: $_" }
    }
    if ($mode -ne 0) {
        try {
            if (!$script:CfKey) { $script:CfKey=Read-CfKeyFile }
            if (!$script:CfKey -and $mode -eq 1) { [void](Ensure-CfKey) }
            if (!$script:CfKey) { Write-Host 'CurseForge skipped (no key)'; return }
            $field=@{relevance=1;downloads=6;updated=3;newest=11}[$order]
            $u="/mods/search?gameId=432&classId=6&pageSize=25&index=$offset&sortField=$field&sortOrder=desc&searchFilter=$query"
            if ($filterMc) { $u+="&gameVersion=$mc" }
            $lt=Get-CfLoaderType $loader
            if ($filterLoader -and $lt) { $u+="&modLoaderType=$lt" }
            $res=Cf-Get $u
            if ($res.pagination.totalCount -gt ($offset+25)) { $script:more=$true }
            $rows=@($res.data)
            $slug=Get-SearchSlug $q
            if(!$page -and $slug -and $slug -notin $rows.slug){
                $exact=($u -replace 'searchFilter=[^&]*',("slug="+$slug))
                try { $rows+=@((Cf-Get $exact).data | Where-Object {$_.slug -eq $slug}) }
                catch { Write-Verbose 'Exact mod lookup unavailable' }
            }
            foreach ($m in $rows) {
                $side='Unknown'
                if ($m.latestFiles -and !@($m.latestFiles | Where-Object { !(Test-CfClientOnly $_) }).Count) { $side='Client only' }
                if ($filterSide -and $side -eq 'Client only') { continue }
                [pscustomobject]@{Source='CurseForge';Id=$m.id;Slug=$m.slug;Icon=$(if($m.logo.thumbnailUrl){$m.logo.thumbnailUrl}else{$m.logo.url});Summary=$m.summary;Score=$m.rating;Title=$m.name;Downloads=$m.downloadCount;Updated=$m.dateModified;Published=$m.dateReleased;Side=$side;Url=$m.links.websiteUrl}
            }
        } catch { Write-Err "CurseForge: $_" }
    }
}
function Search-Mods($dir,$mc,$loader,$mode) {
    $q=([string](Ask 'Search (blank = browse)' '')).Trim()
    $page=0; $queue=@(); $added=$false
    while ($true) {
        $hits=@(Find-ModPage $q $mc $loader $page $mode)
        if ($order -ne 'relevance') {
            $sort=@{downloads='Downloads';updated='Updated';newest='Published'}[$order]
            if ($order -eq 'downloads') { $hits=@($hits | Sort-Object { [double]$_.Downloads } -Descending) }
            else { $hits=@($hits | Sort-Object { try { [datetime]$_.$sort } catch { [datetime]::MinValue } } -Descending) }
        }
        $hits=@(Sort-ProjectHits $hits $q ($order -eq 'relevance'))
        $groups=@($hits | ForEach-Object { [pscustomobject]@{Name=$_.Title;Group=@($_)} })
        $labels=@($groups | ForEach-Object { "[$($_.Group[0].Side)] $($_.Name) #$($_.Group[0].Id) | $($_.Group.Source -join ' / ') | $($_.Group[0].Downloads)" })
        if($Bridge){$Bridge.art=$null;$script:cards=@($hits|Select-Object Icon,Summary,Downloads,Score)}
        $sel=Menu "$q | Page $($page+1) | $order" ($labels+@('Next','Previous','Filters',"Install queue ($($queue.Count))",'Remove from queue','Back'))
        if ($sel -lt 0) { return $added }
        if ($sel -ge $groups.Count) {
            switch ($sel-$groups.Count) {
                0 { if ($script:more) { $page++ } else { Write-Host 'Last page' } }
                1 { if ($page) { $page-- } }
                2 { Edit-Filters; $page=0 }
                3 {
                    foreach ($h in $queue) {
                        try { if (Install-ModHit $h $dir $mc $loader) { $added=$true } } catch { Write-Err "$_" }
                    }
                    $queue=@()
                }
                4 {
                    if ($queue.Count) {
                        $remove=Menu 'Remove from queue' @($queue|ForEach-Object { "$($_.Source) / $($_.Title)" })
                        if ($remove -ge 0) { $queue=@(for ($j=0;$j -lt $queue.Count;$j++) { if ($j -ne $remove) { $queue[$j] } }) }
                    }
                }
                default { return $added }
            }
            continue
        }
        $g=$groups[$sel].Group; $i=0
        if ($g.Count -gt 1) { $i=Menu 'Choose provider' @($g|ForEach-Object { "$($_.Source) $($_.Id)" }); if ($i -lt 0) { continue } }
        $hit=$g[$i];Show-Art $hit
        while ($true) {
            $a=Menu "$($hit.Title) | $($hit.Side)" @('Choose version','Add to queue','Full description and images (browser)','Back')
            if ($a -eq 2) { if ($hit.Url -match '^https://(www\.)?(modrinth|curseforge)\.com/') { Start-Process $hit.Url }; continue }
            if ($a -eq 1 -and !@($queue|Where-Object { $_.Id -eq $hit.Id -and $_.Source -eq $hit.Source }).Count) { $queue+=$hit }
            if ($a -eq 0) { if (Install-ModHit $hit $dir $mc $loader) { return $true } }
            break
        }
    }
}
function Get-JarIds($path) {
    $z=[IO.Compression.ZipFile]::OpenRead($path)
    try {
        foreach ($name in 'fabric.mod.json','quilt.mod.json','META-INF/mods.toml','META-INF/neoforge.mods.toml','mcmod.info') {
            $entry=$z.GetEntry($name)
            if (!$entry) { continue }
            $raw=Read-ZipEntryText $entry
            if ($name -like '*.toml') {
                foreach ($part in ($raw -split '(?m)^\s*\[\[mods\]\]' | Select-Object -Skip 1)) {
                    if (($part -split '(?m)^\s*\[')[0] -match '(?m)^\s*modId\s*=\s*["'']([^"'']+)') { $Matches[1] }
                }
            } elseif ($name -eq 'mcmod.info') {
                if ($raw -match '"modid"\s*:\s*"([^"]+)"') { $Matches[1] }
            } else {
                $data=$raw | ConvertFrom-Json
                if ($data.id) { $data.id } elseif ($data.quilt_loader.id) { $data.quilt_loader.id }
            }
        }
    } finally { $z.Dispose() }
}

function Install-ModHit($hit,$dir,$mc,$loader,$version='',[switch]$Automatic) {
    Show-Art $hit
    $source=$hit.Source; $mrMode=$source -eq 'Modrinth'
    $mods=Join-Path $dir $Config.ModsDir
    [void][IO.Directory]::CreateDirectory($mods)
    $installed=@(Get-ChildItem -LiteralPath $mods -File -Filter '*.jar' | ForEach-Object { (Read-ModRecord $_.FullName).Sha })
    $plan=@{}; $blocked=@{}; $known=@{}
    $registry=Join-Path $dir 'mod-sources.json'
    if (Test-Path $registry) {
        foreach ($rec in @(Get-Content $registry -Raw | ConvertFrom-Json)) {
            if ($rec.sha -in $installed) { $known["$($rec.source)/$($rec.id)"]=$rec }
        }
    }
    $todo=New-Object System.Collections.Queue
    $todo.Enqueue(@{id=$hit.Id;pin=$version;root=$true})
    while ($todo.Count) {
        $job=$todo.Dequeue(); $id=$job.id; $pin=$job.pin
        if (!$id) { throw 'Dependency without ID' }
        $key="$source/$id"

        if ($plan[$key] -or $known[$key]) {
            $chosen=if ($plan[$key]) { $plan[$key].build.id } else { $known[$key].version }
            if (!$job.root -and ($pin -and "$chosen" -cne "$pin")) { throw "Already installed or conflicting version: $key ($chosen). Remove first or use Update." }
            if (!$job.root) { continue }
        }
        if ($mrMode) {
            $p=Get-Json "$MR/project/$id"
            if ($p.server_side -eq 'unsupported') { throw "Client only: $($p.title)" }
            if ($p.server_side -notin 'optional','required') { Write-Host "Unknown server support: $($p.title)" -ForegroundColor Yellow }
        }
        $b=Select-ModBuild $source $id $mc $loader $pin $installed ($Automatic -or !$job.root)
        if (!$b) { return $false }
        if ($Automatic -and ($p.server_side -notin 'required','optional' -or $p.client_side -eq 'required')) { throw 'Not confirmed for server-only use' }
        if ($job.root -and $known[$key] -and "$chosen" -ne "$($b.id)") { throw 'Remove installed build first or use Update.' }
        if ($mrMode) {
            $jar=$b.files | Where-Object { $_.filename -match '\.jar$' } | Sort-Object primary -Descending | Select-Object -First 1
            $sha=$jar.hashes.sha1; $url=$jar.url; $file=$jar.filename
        } else {
            if (Test-CfClientOnly $b) { throw 'Client only' }
            $sha=($b.hashes | Where-Object algo -eq 1 | Select-Object -First 1).value
            $url=Get-CfDownloadUrl $id $b; $file=$b.fileName
        }
        if ($Automatic -and (!$sha -or $sha -notmatch '^[a-f0-9]{40}$' -or $url -notmatch '^https://cdn[.]modrinth[.]com/')) { throw 'Missing trusted file metadata' }
        $plan[$key]=@{build=$b;url=$url;file=$file;sha=$sha;id=$id}
        foreach ($d in $b.dependencies) {
            if ($mrMode) {
                $rel=$d.dependency_type; $dep=$d.project_id; $pinId=$d.version_id
                if (!$dep -and $pinId) { $dep=(Get-Json "$MR/version/$pinId").project_id }
            } else {
                $dep=$d.modId; $pinId=''
                $rel=switch ($d.relationType) { 3 {'required'} 2 {'optional'} 5 {'incompatible'} default {'ignore'} }
            }
            if ($rel -eq 'incompatible') {
                if ($dep) {
                    $bad="$source/$dep"
                    $blocked[$bad]=@($blocked[$bad] | Where-Object {$_}) + @(if ($pinId) { "$pinId" } else { '*' })
                }

            }
            if ($rel -eq 'optional') {
                if ($Automatic) { continue }
                try { $label=if ($mrMode) { (Get-Json "$MR/project/$dep").title } else { (Cf-Get "/mods/$dep").data.name } }
                catch { $label='Unknown project' }
                if ((Ask "Install optional $label ($dep) for $file? (y/n)" 'n') -notmatch '^(y|yes)$') { continue }
            }
            if ($rel -in 'required','optional') {
                if (!$dep) { throw "Missing dependency metadata: $file" }
                Write-Host "$rel | $dep $pinId"
                $todo.Enqueue(@{id=$dep;pin=$pinId;root=$false})
            }
        }
    }
    $stage=Join-Path $dir ('.mods-'+[guid]::NewGuid())
    foreach ($k in $blocked.Keys) {
        $other=if ($plan[$k]) { $plan[$k].build.id } else { $known[$k].version }
        if ($other -and ('*' -in $blocked[$k] -or $blocked[$k] -ccontains "$other")) { throw "Incompatible project: $k version $other" }
    }
    $Staging=$true
    $placed=@(); $prior=@($script:PackCandidates)
    try {
        foreach ($entry in $plan.Values) {
            if ($entry.sha -and $entry.sha -in $installed) { $digest=$entry.sha }
            else {
                $name=[IO.Path]::GetFileNameWithoutExtension($entry.file)
                $path=Save-ModJar $entry.url $stage $name $entry.sha $true
                if (!$path) { throw "Installation failed: $name" }
                Assert-NewMod $path $mods
                $digest=(Read-ModRecord $path).Sha
            }
            $known["$source/$($entry.id)"]=@{source=$source;id=$entry.id;version=$entry.build.id;sha=$digest}
        }
        $proposed=@(Get-ChildItem -LiteralPath (Join-Path $stage $Config.ModsDir) -File -Filter '*.jar' -EA SilentlyContinue | ForEach-Object {$_.FullName})
        Assert-ModSet $dir $proposed
        foreach ($item in Get-ChildItem -LiteralPath (Join-Path $stage $Config.ModsDir) -File -Filter '*.jar' -EA SilentlyContinue) {
            $dst=Join-Path $mods $item.Name
            [IO.File]::Move($item.FullName,$dst); $placed+=$dst
        }
        [void][IO.Directory]::CreateDirectory($stage)
        $meta=Join-Path $stage 'sources.json'
        Write-Utf8NoBom $meta (ConvertTo-Json -InputObject @($known.Values) -Depth 6)
        Link-CachedFile $meta $registry
    } catch {
        foreach ($item in $placed) { Remove-Item -LiteralPath $item -Force }
        throw
    } finally {
        $script:PackCandidates=$prior
        Remove-Item -LiteralPath $stage -Recurse -Force -EA SilentlyContinue
    }
    foreach ($item in $placed) { Scan-JarForPack $item $dir }
    return $true
}

function Resolve-ModLink($dir, $mc, $loader) {
    $in = (Read-Host "`nModrinth/CurseForge link, direct .jar URL, or local .jar path").Trim().Trim('"')
    if (-not $in) { return $false }
    $seen = @{}
    try {
        if (Test-Path -LiteralPath $in -PathType Leaf) {
            if (Test-ClientOnlyJar $in) { Write-Host '  [!] Client-only mod - not installed.' -ForegroundColor Yellow; return $false }
            $mods = Join-Path $dir $Config.ModsDir; New-Item -ItemType Directory -Force $mods | Out-Null
            if (!(Test-ZipFile $in) -or $in -notmatch '\.jar$') { throw 'Invalid JAR' }
            Assert-NewMod $in $mods
            if (Test-Path -LiteralPath (Join-Path $mods (Split-Path $in -Leaf))) { throw 'File already exists' }
            Assert-ModSet $dir @($in)
            Link-CachedFile $in (Join-Path $mods (Split-Path $in -Leaf))
            Write-Host "  Installed: mods\$(Split-Path $in -Leaf)" -ForegroundColor Green
            return $true
        }
        if ($in -match 'modrinth\.com/(?:mod|project)/([^/?#]+)(?:/version/([^/?#]+))?') {
            $slug=$Matches[1]; $pin=[uri]::UnescapeDataString([string]$Matches[2])
            $p=Get-Json "$MR/project/$slug"
            return Install-ModHit @{Source='Modrinth';Id=$p.id;Title=$p.title;Icon=$p.icon_url} $dir $mc $loader $pin
        }
        if ($in -match 'curseforge\.com/minecraft/mc-mods/([^/?#]+)(?:/(?:files|download)/(\d+))?') {
            $slug = $Matches[1]; $pin=$Matches[2]

            if (-not (Ensure-CfKey)) { return $false }
            $hit = @((Cf-Get "/mods/search?gameId=432&classId=6&slug=$([uri]::EscapeDataString($slug))").data) | Select-Object -First 1
            if (-not $hit) { Write-Err "Mod '$slug' not found."; return $false }
            return Install-ModHit @{Source='CurseForge';Id=$hit.id;Title=$hit.name;Icon=$(if($hit.logo.url){$hit.logo.url}else{$hit.logo.thumbnailUrl})} $dir $mc $loader $pin
        }
        if ($in -match '^https?://') {
            $name = [uri]::UnescapeDataString(($in -replace '[?#].*$', '').Split('/')[-1]); if (-not $name) { $name = 'mod' }
            $p = Save-ModJar $in $dir ([IO.Path]::GetFileNameWithoutExtension($name)) $null $true
            return [bool]$p
        }
        Write-Err 'Not a link or existing file.'
    } catch { Write-Err $_.Exception.Message }
    return $false
}

function Add-Mods($dir, $mc, $loader) {
    $script:PackCandidates = @()
    $items = @('Modrinth','CurseForge','Search both','Link or JAR','Done','Filters / Sort')
    $added = $false
    while ($true) {
        $n = @(Get-ChildItem (Join-Path $dir $Config.ModsDir) -Filter *.jar -EA SilentlyContinue).Count
        $c = Menu "Mods for $loader $mc ($n installed)" $items
        if ($c -lt 0 -or $c -eq 4) { break }
        try {
            $ok = $false
            switch ($c) {
                { $_ -in 0,1,2 } { $ok = Search-Mods $dir $mc $loader $c }
                5 { Edit-Filters }

                3 { $ok = Resolve-ModLink $dir $mc $loader }
            }
            if ($ok -eq $true) { $added = $true; Toast 'Achievement get!' 'Mod installed' }
        } catch { Write-Err $_.Exception.Message }
    }
    if ($added) {
        Remove-ClientMods $dir
        if ($script:PackCandidates.Count -gt 0) { Apply-ResourcePack $dir }
        Write-Host 'Note: mods also required on the client must be installed by every player too.' -ForegroundColor DarkGray
    }
}

# ================================================================ PLUGINS
function New-PluginHit($source, $id, $title, $downloads, $info, $author, $updated, $desc, $link, $mcs, $art=$null) {
    $info = ("$info" -replace '\s+', ' ').Trim(); if ($info.Length -gt 60) { $info = $info.Substring(0, 57) + '...' }
    $desc = ("$desc" -replace '\s+', ' ').Trim(); if ($desc.Length -gt 600) { $desc = $desc.Substring(0, 597) + '...' }
    [pscustomobject]@{ Source = $source; Id = $id; Title = ("$title").Trim(); Downloads = [long]$downloads; Icon=$art;Summary=$desc;Info = $info
                       Author = $author; Updated = $updated; Desc = $desc; Link = $link; Mcs = $mcs; Extra = ''; Enriched = $false }
}

function Add-PackCandidate($path, $url, $label, $plugin) {
    $sha = (Get-FileHash $path -Algorithm SHA1).Hash.ToLower()
    if (@($script:PackCandidates | Where-Object { $_.Sha1 -eq $sha }).Count -gt 0) { return }
    $script:PackCandidates += [pscustomobject]@{ Path = $path; Url = $url; Sha1 = $sha; Label = $label; Plugin = $plugin }
    Write-Host "  Resource pack found: $label" -ForegroundColor Cyan
}

function Scan-JarForPack($jar, $dir) {
    $plugin = [IO.Path]::GetFileNameWithoutExtension($jar)
    try {
        $z = [IO.Compression.ZipFile]::OpenRead($jar)
        try {
            foreach ($e in @($z.Entries)) {
                if ($e.FullName -notmatch '\.zip$' -or $e.Length -lt 1024) { continue }
                $tmp = New-TempPath '.zip'
                try {
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $tmp, $true)
                    $isPack = $false
                    try { $zz = [IO.Compression.ZipFile]::OpenRead($tmp); try { $isPack = ($null -ne $zz.GetEntry('pack.mcmeta')) } finally { $zz.Dispose() } } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
                    if ($isPack) {
                        $rp = Join-Path $dir 'resourcepacks'; New-Item -ItemType Directory -Force $rp | Out-Null
                        $leaf = ([IO.Path]::GetFileName($e.FullName) -replace '[^A-Za-z0-9._-]+', '-')
                        $dest = Join-Path $rp $leaf; Move-Item $tmp $dest -Force
                        Add-PackCandidate $dest $null $leaf $plugin
                    }
                } finally {
                    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
                }
            }
        } finally { $z.Dispose() }
    } catch {
        Write-Log 'WARN' "Scan-JarForPack failed for '$jar': $($_.Exception.Message)"
    }
}

function Start-PackHost($root, $port) {
    $ps = [powershell]::Create()
    [void]$ps.AddScript({
        param($root, $port, $logFile)
        function Write-Log($Level, $Message) {
            try { $record = @{t=(Get-Date).ToString('o');lvl=$Level;msg='Pack host request failed';data=@{}} | ConvertTo-Json -Compress
            [IO.File]::AppendAllText($logFile,$record+[Environment]::NewLine,[Text.UTF8Encoding]::new($false)) } catch { [Diagnostics.Debug]::WriteLine($_.Exception.Message) }
        }
        $l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Any, [int]$port)
        $l.Start()
        try {
            while ($true) {
                if (-not $l.Pending()) { Start-Sleep -Milliseconds 40; continue }
                $c = $l.AcceptTcpClient()
                try {
                    $c.ReceiveTimeout = 5000; $st = $c.GetStream(); $buf = [byte[]]::new(4096)
                    $n = $st.Read($buf, 0, $buf.Length); $req = [Text.Encoding]::ASCII.GetString($buf, 0, $n)
                    $m = [regex]::Match($req, '^(GET|HEAD) /([^ ?]*)'); $file = $null
                    if ($m.Success) {
                        $name = [uri]::UnescapeDataString($m.Groups[2].Value)
                        if ($name -and $name -notmatch '[\\/]' -and $name -notmatch '\.\.') {
                            $p = Join-Path $root $name; if (Test-Path -LiteralPath $p -PathType Leaf) { $file = $p }
                        }
                    }
                    if ($file) {
                        $len = (Get-Item -LiteralPath $file).Length
                        $hd = "HTTP/1.1 200 OK`r`nContent-Type: application/zip`r`nContent-Length: $len`r`nConnection: close`r`n`r`n"
                        $hb = [Text.Encoding]::ASCII.GetBytes($hd); $st.Write($hb, 0, $hb.Length)
                        if ($m.Groups[1].Value -eq 'GET') { $fs = [IO.File]::OpenRead($file); try { $fs.CopyTo($st) } finally { $fs.Dispose() } }
                    } else {
                        $hb = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 404 Not Found`r`nContent-Length: 0`r`nConnection: close`r`n`r`n"); $st.Write($hb, 0, $hb.Length)
                    }
                    $st.Flush()
                } catch { Write-Log 'WARN' "Start-PackHost: $($_.Exception.Message)" } finally { $c.Close() }
            }
        } finally { $l.Stop() }
    }).AddArgument($root).AddArgument($port).AddArgument($LogFile)
    $handle = $ps.BeginInvoke()
    return [pscustomobject]@{ Ps = $ps; Handle = $handle }
}

function Stop-PackHost($h) {
    if (-not $h) { return }
    try { $h.Ps.Stop() } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    Start-Sleep -Milliseconds 200
    try { $h.Ps.Dispose() } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
}

function Start-LocalPack($dir, $cfg, $ip) {
    $file = Join-Path $dir ('resourcepacks\' + $cfg.resourcePackFile)
    if (-not (Test-Path -LiteralPath $file)) { Write-Host "  [!] Missing pack file: $file" -ForegroundColor Yellow; return $null }
    $ports = if ($cfg.resourcePackPort) { @([int]$cfg.resourcePackPort) + $Config.PackPortRange } else { $Config.PackPortRange }
    $ports = @($ports | Select-Object -Unique)
    $h = $null; $chosen = $null
    foreach ($p in $ports) {
        $h = Start-PackHost (Join-Path $dir 'resourcepacks') $p
        Start-Sleep -Milliseconds 400
        if (-not $h.Handle.IsCompleted) { $chosen = $p; break }
        Stop-PackHost $h; $h = $null
    }
    if (-not $h) {
        Write-Host "  [!] No free port in range $($Config.PackPortRange -join ', ')." -ForegroundColor Yellow
        return $null
    }
    if ($ip) {
        $url = "http://${ip}:$chosen/" + [uri]::EscapeDataString($cfg.resourcePackFile)
        Set-Props (Join-Path $dir $Config.PropsFile) ([ordered]@{ 'resource-pack' = $url })
        Update-ServerJson $dir ([ordered]@{ resourcePackPort = [int]$chosen })
    }
    Write-Host "  Resource pack served on port $chosen" -ForegroundColor Green
    return $h
}

function Merge-ResourcePacks($packs, $dir) {
    New-Item -ItemType Directory -Force $TmpDir | Out-Null
    $x = Join-Path $TmpDir ('merge-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $x | Out-Null
    $tmpZip = New-TempPath '.zip'
    try {
        $rootFull = [IO.Path]::GetFullPath($x).TrimEnd('\') + '\'
        foreach ($p in $packs) {
            $z = $null
            try {
                $z = [IO.Compression.ZipFile]::OpenRead($p.Path)
                foreach ($e in @($z.Entries)) {
                    if ($e.FullName.EndsWith('/')) { continue }
                    $full = [IO.Path]::GetFullPath((Join-Path $x ($e.FullName -replace '/', '\')))
                    if (-not $full.StartsWith($rootFull)) { continue }
                    if ($e.FullName -eq 'pack.mcmeta' -and (Test-Path -LiteralPath $full)) { continue }
                    New-Item -ItemType Directory -Force (Split-Path $full) | Out-Null
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $full, $true)
                }
            } catch { Write-Log 'WARN' "Merge-ResourcePacks: embedded ZIP '$($p.Path)' failed: $($_.Exception.Message)" }
            finally { if ($z) { $z.Dispose() } }
        }
        $zip = [IO.Compression.ZipFile]::Open($tmpZip, 'Create')
        try {
            foreach ($f in @(Get-ChildItem $x -Recurse -File)) {
                $rel = $f.FullName.Substring($rootFull.Length) -replace '\\', '/'
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $f.FullName, $rel)
            }
        } finally { $zip.Dispose() }
        $rp = Join-Path $dir 'resourcepacks'; New-Item -ItemType Directory -Force $rp | Out-Null
        $dest = Join-Path $rp 'combined-resources.zip'
        Move-Item $tmpZip $dest -Force
        return $dest
    } finally {
        Remove-Item -Recurse -Force $x -EA SilentlyContinue
        Remove-Item $tmpZip -Force -EA SilentlyContinue
    }
}

function Apply-ResourcePack($dir) {
    $new = @($script:PackCandidates)
    if ($new.Count -eq 0) { return }
    $rpDir = Join-Path $dir 'resourcepacks'
    $cfgFile = Join-Path $dir 'server.json'
    $cfg = if (Test-Path $cfgFile) { Get-Content $cfgFile -Raw | ConvertFrom-Json } else { $null }
    $all = @($new)
    if ($cfg) {
        foreach ($leaf in @($cfg.packFiles)) {
            if (-not $leaf) { continue }
            $p = Join-Path $rpDir $leaf
            if (-not (Test-Path -LiteralPath $p)) { continue }
            $sha = (Get-FileHash $p -Algorithm SHA1).Hash.ToLower()
            if (@($all | Where-Object { $_.Sha1 -eq $sha }).Count -gt 0) { continue }
            $all += [pscustomobject]@{ Path = $p; Url = $null; Sha1 = $sha; Label = $leaf; Plugin = 'added earlier' }
        }
    }
    Write-Host ''
    Write-Host "  $($new.Count) resource pack(s) came with what you added - players will be REQUIRED to accept them." -ForegroundColor Cyan
    $pick = $all[0]
    if ($all.Count -gt 1) {
        $labels = @("Merge ALL $($all.Count) packs into one - every pack stays required (recommended)")
        $labels += @($all | ForEach-Object { "Use only: $($_.Label) (from $($_.Plugin))" })
        $i = Menu 'Only ONE pack can be forced - what should players get?' $labels
        if ($i -lt 0) { $i = 0 }
        if ($i -eq 0) {
            $m = Merge-ResourcePacks $all $dir
            $pick = [pscustomobject]@{ Path = $m; Url = $null; Sha1 = (Get-FileHash $m -Algorithm SHA1).Hash.ToLower(); Label = 'combined'; Plugin = 'all packs' }
            Write-Host '  (Last pack wins on duplicate files.)' -ForegroundColor DarkGray
        } else { $pick = $all[$i - 1] }
    }
    $props = [ordered]@{ 'resource-pack-sha1' = $pick.Sha1; 'require-resource-pack' = 'true' }
    $kv = [ordered]@{ packFiles = @($all | ForEach-Object { Split-Path $_.Path -Leaf }) }
    if ($pick.Url) {
        $props['resource-pack'] = $pick.Url; $kv['resourcePackFile'] = $null
    } else {
        $port = if ($cfg -and $cfg.resourcePackPort) { [int]$cfg.resourcePackPort } else { $Config.PackPortRange[0] }
        $name = Split-Path $pick.Path -Leaf
        $ip = Get-LanIP
        if (-not $ip) {
            Write-Host ''
            Write-Host '  [!] No LAN IP detected — cannot serve resource pack over network.' -ForegroundColor Yellow
            Write-Host '      Pack installed to resourcepacks\ but NOT forced on players.' -ForegroundColor Yellow
            Set-Props (Join-Path $dir $Config.PropsFile) ([ordered]@{
                'resource-pack' = ''; 'resource-pack-sha1' = ''; 'require-resource-pack' = 'false'
            })
            if ($cfg) { Update-ServerJson $dir ([ordered]@{ packFiles = $kv.packFiles; resourcePackFile = $null }) }
            return
        }
        $props['resource-pack'] = "http://${ip}:$port/" + [uri]::EscapeDataString($name)
        $kv['resourcePackFile'] = $name; $kv['resourcePackPort'] = [int]$port
    }
    Set-Props (Join-Path $dir $Config.PropsFile) $props
    if ($cfg) { Update-ServerJson $dir $kv }
    Toast 'Resource pack REQUIRED' $pick.Label
}

function Save-ValidatedZipFromUrl($url, $sha1, $dest, [string]$CacheKey) {
    $parent = Split-Path -Parent $dest
    New-Item -ItemType Directory -Force $parent | Out-Null
    $filename = Split-Path -Leaf $dest

    # A verified SHA1 cache hit can be validated in place; do not create a staging copy.
    if ($sha1 -match '^[0-9a-fA-F]{40}$') {
        $expected = $sha1.ToLowerInvariant()
        $cachePath = Join-Path $CacheFiles "$expected\$filename"
        if (Test-Path -LiteralPath $cachePath) {
            $cacheHash = $null
            try { $cacheHash = (Get-FileHash -LiteralPath $cachePath -Algorithm SHA1 -ErrorAction Stop).Hash.ToLowerInvariant() }
            catch { Write-Log 'WARN' "Validated ZIP cache hash check '$filename': $($_.Exception.Message)" }
            if ($cacheHash -eq $expected) {
                if (-not (Test-ZipFile $cachePath)) { throw "Cached file is not a valid ZIP/JAR: $filename" }
                Link-CachedFile $cachePath $dest
                return $dest
            }
            Remove-Item -LiteralPath $cachePath -Force -ErrorAction SilentlyContinue
        }
    }

    $stageDir = Join-Path $TmpDir ('validated-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $stageDir | Out-Null
    $stagePath = Join-Path $stageDir $filename
    try {
        if ([string]::IsNullOrWhiteSpace($CacheKey)) {
            Save-FileFromUrl $url $sha1 $stagePath | Out-Null
        } else {
            Save-FileFromUrl $url $sha1 $stagePath -CacheKey $CacheKey | Out-Null
        }
        if (-not (Test-ZipFile $stagePath)) { throw "Downloaded file is not a valid ZIP/JAR: $filename" }
        Link-CachedFile $stagePath $dest
        return $dest
    } finally {
        Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Save-PluginJar($url, $dir, $baseName, $sha1) {
    $plugins = Join-Path $dir $Config.PluginsDir
    New-Item -ItemType Directory -Force $plugins | Out-Null
    $safe = ("$baseName" -replace '[^A-Za-z0-9._-]+', '-').Trim('-')
    if (-not $safe) { $safe = 'plugin' }
    if ($safe -notmatch '\.jar$') { $safe += '.jar' }
    $dest = Join-Path $plugins $safe
    try { Save-ValidatedZipFromUrl $url $sha1 $dest | Out-Null }
    catch { Write-Err "Download failed: $($_.Exception.Message)"; return $null }
    Write-Host "  Installed: plugins\$safe" -ForegroundColor Green
    Scan-JarForPack $dest $dir
    return $dest
}

function Get-PaperVersions {
    $all = @()
    try {
        $p = Get-JsonCached $PAPER3 60
        if ($p.versions -is [System.Array]) { $all = @($p.versions) }
        else { foreach ($g in $p.versions.PSObject.Properties) { $all += @($g.Value) } }
    } catch { $all = @() }
    if ($all.Count -eq 0) { try { $all = @((Get-JsonCached $PAPER2 60).versions) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } } }
    return @(Sort-Versions $all)
}

function Sp-Search($query, $mc, $limit) {
    $mm = Get-McMinor $mc
    $f = 'id,name,tag,downloads,testedVersions,external,premium,file,rating,updateDate'
    if ($query) { $u = "$SPIGET/search/resources/$([uri]::EscapeDataString($query))?field=name&size=100&sort=-downloads&fields=$f" }
    else { $u = "$SPIGET/resources?size=100&sort=-downloads&fields=$f" }
    $all = @(Get-JsonCached $u 30 | Where-Object { -not $_.premium -and -not $_.external -and (-not $_.file.type -or $_.file.type -eq '.jar') })
    $ok = @(); $other = @()
    foreach ($h in $all) { $t = @($h.testedVersions); if ($t -contains $mc -or $t -contains $mm) { $ok += $h } else { $other += $h } }
    foreach ($h in @((@($ok) + @($other)) | Select-Object -First $limit)) {
        $t = @($h.testedVersions); $isOk = ($t -contains $mc -or $t -contains $mm)
        $mark = if ($isOk) { "MC $mm ok" } else { "not tested on $mm" }
        New-PluginHit 'SpigotMC' $h.id $h.name $h.downloads ("$mark | $($h.tag)") $null (Short-Date $h.updateDate) "$($h.tag)" "https://www.spigotmc.org/resources/$($h.id)/" ($t -join ', ') "https://api.spiget.org/v2/resources/$($h.id)/icon"
    }
}

function Sp-Enrich($h) {
    try {
        $r = Get-Json "$SPIGET/resources/$($h.Id)"
        if ($r.description) {
            try {
                $t = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("$($r.description)"))
                $t = [Net.WebUtility]::HtmlDecode(($t -replace '<[^>]+>', ' ')); $t = ($t -replace '\s+', ' ').Trim()
                if ($t.Length -gt 600) { $t = $t.Substring(0, 597) + '...' }
                if ($t) { $h.Desc = $t }
            } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
        }
        if ($r.author.id) { $a = Get-Json "$SPIGET/authors/$($r.author.id)"; if ($a.name) { $h.Author = $a.name } }
        if ($r.rating.average) { $h.Extra = ('{0:N1}/5 ({1} votes)' -f [double]$r.rating.average, $r.rating.count) }
    } catch {
        Write-Log 'WARN' "Sp-Enrich failed for resource $($h.Id): $($_.Exception.Message)"
    }
}

function Install-SpigetPlugin($id, $title, $dir, $mc, $seen, $depth) {
    Write-Host "`nDownloading '$title' from SpigotMC ..." -ForegroundColor Cyan
    $p = Save-PluginJar "$SPIGET/resources/$id/download" $dir $title $null
    if (-not $p) { Write-Host '  Tip: some SpigotMC plugins block downloads.' -ForegroundColor Yellow; return $false }
    return $true
}

function Mr-SearchPlugins($query, $mc, $limit) {
    $f = '["categories:paper","categories:spigot","categories:bukkit","categories:purpur","categories:folia"]'
    if ($mc) { $f += ",[`"versions:$mc`"]" }
    $facets = [uri]::EscapeDataString("[$f]")
    $q = [uri]::EscapeDataString($query)
    $index = if ($query) { 'relevance' } else { 'downloads' }
    $r = Get-JsonCached "$MR/search?query=$q&facets=$facets&limit=$limit&index=$index" 30
    foreach ($h in $r.hits) {
        $vers = (@($h.versions) | Select-Object -Last 5) -join ', '
        New-PluginHit 'Modrinth' $h.project_id $h.title $h.downloads $h.description $h.author (Short-Date $h.date_modified) $h.description "https://modrinth.com/plugin/$($h.slug)" $vers $h.icon_url
    }
}

function Mr-PluginVersion($projectId, $mc, $anyVersion) {
    $vs = @(Get-VersionsFor -Source Modrinth -ProjectId $projectId -Mc $mc -Loader 'plugin' -AnyVersion:([bool]$anyVersion))
    if ($vs.Count -eq 0) { return $null }
    $rel = @($vs | Where-Object { $_.version_type -eq 'release' }) | Select-Object -First 1
    if ($rel) { return $rel }
    return $vs[0]
}
function Install-ModrinthPlugin($projectId, $title, $dir, $mc, $seen, $depth) {
    if ($seen.ContainsKey("mr-$projectId")) { return $true }
    $seen["mr-$projectId"] = $true
    $v = Mr-PluginVersion $projectId $mc $false
    if (-not $v) {
        $v = Mr-PluginVersion $projectId $mc $true
        if (-not $v) { Write-Host "  [!] No Paper/Spigot/Bukkit build for '$title'." -ForegroundColor Yellow; return $false }
        $vm = ($v.game_versions | Select-Object -Last 1)
        if ((Ask "'$title' has no $mc build (newest $vm). Install anyway? (y/n)" 'n') -ne 'y') { return $false }
    }
    $jar = $v.files | Where-Object { $_.filename -match '\.jar$' -and -not $_.file_type } | Sort-Object { -not $_.primary } | Select-Object -First 1
    if (-not $jar) { $jar = $v.files | Select-Object -First 1 }
    if (-not $jar) { Write-Host '  [!] No files.' -ForegroundColor Yellow; return $false }
    Write-Host "`nDownloading '$title' $($v.version_number) from Modrinth ..." -ForegroundColor Cyan
    $p = Save-PluginJar $jar.url $dir $title $jar.hashes.sha1
    if (-not $p) { return $false }
    foreach ($f in @($v.files | Where-Object { $_.file_type -match 'resource-pack' })) {
        try {
            $rp = Join-Path $dir 'resourcepacks'; New-Item -ItemType Directory -Force $rp | Out-Null
            $leaf = ([IO.Path]::GetFileName($f.filename) -replace '[^A-Za-z0-9._-]+', '-')
            $dest = Join-Path $rp $leaf
            Save-ValidatedZipFromUrl $f.url $null $dest $f.url | Out-Null
            Add-PackCandidate $dest $f.url $leaf $title
        } catch { Write-Host "  [!] Pack failed: $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    if ($depth -lt 3) {
        foreach ($d in @($v.dependencies | Where-Object { $_.dependency_type -eq 'required' -and $_.project_id })) {
            try {
                $dp = Get-Json "$MR/project/$($d.project_id)"
                Write-Host "  Required: $($dp.title)" -ForegroundColor Yellow
                [void](Install-ModrinthPlugin $dp.id $dp.title $dir $mc $seen ($depth + 1))
            } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
        }
    }
    return $true
}

function Hg-Search($query, $mc, $limit) {
    $mm = Get-McMinor $mc
    $sorts = if ($query) { @('') } else { @('-downloads', '') }
    $items = @()
    foreach ($pv in @($mc, $mm, '')) {
        foreach ($so in $sorts) {
            $u = "$HANGAR/projects?limit=$limit&offset=0&platform=PAPER"
            if ($pv) { $u += "&version=$pv" }
            if ($so) { $u += "&sort=$so" }
            if ($query) { $u += '&q=' + [uri]::EscapeDataString($query) }
            try { $r = Get-JsonCached $u 30; $items = @($r.result) } catch { $items = @() }
            if ($items.Count -gt 0) { break }
        }
        if ($items.Count -gt 0) { break }
    }
    foreach ($p in $items) {
        $slug = $p.namespace.slug
        $plat = (@($p.supportedPlatforms.PAPER) | Select-Object -Last 3) -join ', '
        New-PluginHit 'Hangar' $slug $p.name $p.stats.downloads $p.description $p.namespace.owner (Short-Date $p.lastUpdated) $p.description "https://hangar.papermc.io/$($p.namespace.owner)/$slug" $plat $p.avatarUrl
    }
}

function Install-HangarPlugin($slug, $title, $dir, $mc, $seen, $depth) {
    if ($seen.ContainsKey("hg-$slug")) { return $true }
    $seen["hg-$slug"] = $true
    $mm = Get-McMinor $mc
    $v = $null; $exact = $true
    foreach ($pv in @($mc, $mm, '')) {
        $u = "$HANGAR/projects/$slug/versions?limit=10&offset=0&platform=PAPER"
        if ($pv) { $u += "&platformVersion=$pv" }
        try { $r = Get-Json $u; $v = @($r.result) | Select-Object -First 1 } catch { $v = $null }
        if ($v) { if (-not $pv) { $exact = $false }; break }
    }
    if (-not $v) { Write-Host "  [!] No Paper version for '$title'." -ForegroundColor Yellow; return $false }
    if (-not $exact -and (Ask "Cannot confirm '$title' supports $mc. Install newest? (y/n)" 'n') -ne 'y') { return $false }
    $dl = $v.downloads.PAPER
    if (-not $dl) { $dl = ($v.downloads.PSObject.Properties | Select-Object -First 1).Value }
    $url = if ($dl.downloadUrl) { $dl.downloadUrl } elseif ($dl.externalUrl) { $dl.externalUrl } else { "$HANGAR/projects/$slug/versions/$([uri]::EscapeDataString($v.name))/PAPER/download" }
    Write-Host "`nDownloading '$title' $($v.name) from Hangar ..." -ForegroundColor Cyan
    $p = Save-PluginJar $url $dir $title $null
    if (-not $p) { return $false }
    foreach ($d in @($v.pluginDependencies.PAPER | Where-Object { $_.required })) {
        $ns = $d.namespace
        if ($ns -and $ns.slug -and $depth -lt 3) {
            Write-Host "  Required: $($d.name)" -ForegroundColor Yellow
            try { [void](Install-HangarPlugin $ns.slug $d.name $dir $mc $seen ($depth + 1)) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
        } elseif ($d.externalUrl) { Write-Host "  [!] Also needs: $($d.name) ($($d.externalUrl))" -ForegroundColor Yellow }
    }
    return $true
}

function Cf-SearchPlugins($query, $mc, $limit) {
    $u = "/mods/search?gameId=432&classId=5&pageSize=$limit&sortOrder=desc"
    if ($query) { $u += '&searchFilter=' + [uri]::EscapeDataString($query) } else { $u += '&sortField=2' }
    if ($mc) { $u += "&gameVersion=$mc" }
    $r = Cf-Get $u
    foreach ($m in @($r.data)) {
        $auth = (@($m.authors) | Select-Object -First 1).name
        New-PluginHit 'CurseForge' $m.id $m.name $m.downloadCount $m.summary $auth (Short-Date $m.dateModified) $m.summary $m.links.websiteUrl '' $(if($m.logo.thumbnailUrl){$m.logo.thumbnailUrl}else{$m.logo.url})
    }
}

function Install-CurseForgePlugin($modId, $title, $dir, $mc, $seen, $depth) {
    if ($seen.ContainsKey("cf-$modId")) { return $true }
    $seen["cf-$modId"] = $true
    if (-not (Ensure-CfKey)) { return $false }
    $files = @((Cf-Get "/mods/$modId/files?gameVersion=$mc&pageSize=30").data | Sort-Object { [datetime]$_.fileDate } -Descending)
    if ($files.Count -eq 0) {
        $files = @((Cf-Get "/mods/$modId/files?pageSize=30").data | Sort-Object { [datetime]$_.fileDate } -Descending)
        if ($files.Count -eq 0) { return $false }
        if ((Ask "'$title' has no $mc file. Install newest? (y/n)" 'n') -ne 'y') { return $false }
    }
    $f = $files | Where-Object { $_.releaseType -eq 1 } | Select-Object -First 1
    if (-not $f) { $f = $files | Select-Object -First 1 }
    Write-Host "`nDownloading '$title' $($f.displayName) from CurseForge ..." -ForegroundColor Cyan
    $sha1 = $null
    if ($f.hashes) {
        $sha1 = ($f.hashes | Where-Object { $_.algo -eq 1 } | Select-Object -First 1).value
    }
    $p = Save-PluginJar (Get-CfDownloadUrl $modId $f) $dir $title $sha1
    if (-not $p) { return $false }
    if ($depth -lt 3) {
        foreach ($d in @($f.dependencies | Where-Object { $_.relationType -eq 3 })) {
            try { $dm = (Cf-Get "/mods/$($d.modId)").data; Write-Host "  Required: $($dm.name)" -ForegroundColor Yellow; [void](Install-CurseForgePlugin $dm.id $dm.name $dir $mc $seen ($depth + 1)) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
        }
    }
    return $true
}

function Install-PluginHit($hit, $dir, $mc) {
    Show-Art $hit
    $seen = @{}
    switch ($hit.Source) {
        'SpigotMC'   { return (Install-SpigetPlugin     $hit.Id $hit.Title $dir $mc $seen 0) }
        'Modrinth'   { return (Install-ModrinthPlugin   $hit.Id $hit.Title $dir $mc $seen 0) }
        'Hangar'     { return (Install-HangarPlugin     $hit.Id $hit.Title $dir $mc $seen 0) }
        'CurseForge' { return (Install-CurseForgePlugin $hit.Id $hit.Title $dir $mc $seen 0) }
    }
    return $false
}

function Show-PluginInfo($h) {
    if ($h.Source -eq 'SpigotMC' -and -not $h.Enriched) { Sp-Enrich $h; $h.Enriched = $true }
    Write-Host ''
    Write-Host ('  ===== {0} [{1}] =====' -f $h.Title, $h.Source) -ForegroundColor Yellow
    if ($h.Author) { Write-Host "  Author    : $($h.Author)" }
    if ($h.Downloads -gt 0) { Write-Host ('  Downloads : {0}' -f (Fmt-Num $h.Downloads)) }
    if ($h.Extra) { Write-Host "  Rating    : $($h.Extra)" }
    if ($h.Updated) { Write-Host "  Updated   : $($h.Updated)" }
    if ($h.Link) { Write-Host "  Page      : $($h.Link)" }
    if ($h.Desc) { Write-Host "  About     : $($h.Desc)" -ForegroundColor Gray }
    Write-Host ''
}

function Browse-Plugins($source, $mc) {
    try {
        $hits = @()
        switch ($source) {
            'SpigotMC'   { $hits = @(Sp-Search '' $mc 25) }
            'Modrinth'   { $hits = @(Mr-SearchPlugins '' $mc 25) }
            'Hangar'     { $hits = @(Hg-Search '' $mc 25) }
            'CurseForge' { if (-not (Ensure-CfKey)) { return $null }; $hits = @(Cf-SearchPlugins '' $mc 25) }
        }
        if ($hits.Count -eq 0) { Write-Host "No plugins on $source for $mc." -ForegroundColor Yellow; return $null }
        if($Bridge){$Bridge.art=$null;$script:cards=@($hits|Select-Object Icon,Summary,Downloads,Score)}
        $i = Menu "$source - popular plugins ($mc)" ($hits | ForEach-Object { Format-Hit $_ })
        if ($i -lt 0) { return $null }
        return $hits[$i]
    } catch { Write-Err "$($_.Exception.Message)"; return $null }
}

function Search-Plugins($mc) {
    $q = Ask 'Plugin name to search' ''
    if (-not $q) { return $null }
    $res = @()
    try { $res += @(Mr-SearchPlugins $q $mc 10) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    try { $res += @(Hg-Search $q $mc 10) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    try { $res += @(Sp-Search $q $mc 10) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    if (-not $script:CfKey) { $script:CfKey = Read-CfKeyFile }
    if ($script:CfKey) { try { $res += @(Cf-SearchPlugins $q $mc 10) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } } }
    if ($res.Count -eq 0) { Write-Host "Nothing for '$q'." -ForegroundColor Yellow; return $null }
        if($Bridge){$Bridge.art=$null;$script:cards=@($res|Select-Object Icon,Summary,Downloads,Score)}
    $i = Menu "Results for '$q'" ($res | ForEach-Object { Format-Hit $_ })
    if ($i -lt 0) { return $null }
    $h = $res[$i]; Show-PluginInfo $h
    if ((Ask 'Install this plugin? (y/n)' 'y') -ne 'y') { return $null }
    return $h
}

function Resolve-PluginLink($dir, $mc) {
    $in = (Read-Host "`nPlugin link (SpigotMC/Modrinth/Hangar/CurseForge), .jar URL, or local .jar path").Trim().Trim('"')
    if (-not $in) { return $false }
    $seen = @{}
    try {
        if (Test-Path -LiteralPath $in -PathType Leaf) {
            $plugins = Join-Path $dir $Config.PluginsDir; New-Item -ItemType Directory -Force $plugins | Out-Null
            $dest = Join-Path $plugins (Split-Path $in -Leaf); Copy-Item -LiteralPath $in $dest -Force
            Write-Host "  Installed: plugins\$(Split-Path $in -Leaf)" -ForegroundColor Green
            Scan-JarForPack $dest $dir; return $true
        }
        if ($in -match 'modrinth\.com/(?:plugin|mod|project)/([^/?#]+)') { $p = Get-Json "$MR/project/$($Matches[1])"; Show-Art $p; if($Bridge -and (Menu 'Review project' @('Install','Cancel')) -ne 0){return $false}; return (Install-ModrinthPlugin $p.id $p.title $dir $mc $seen 0) }
        if ($in -match 'hangar\.papermc\.io/([^/?#]+)/([^/?#]+)') { $p = Get-Json "$HANGAR/projects/$($Matches[2])"; Show-Art $p; return (Install-HangarPlugin $Matches[2] $p.name $dir $mc $seen 0) }
        if ($in -match 'spigotmc\.org/resources/(?:[^/?#]*\.)?(\d+)') {
            $rid = $Matches[1]; $r = Get-Json "$SPIGET/resources/${rid}?fields=name,premium,external"
            if ($r.premium) { Write-Err 'PREMIUM (paid) resource.'; return $false }
            if ($r.external) { Write-Err 'Hosted externally - download manually.'; return $false }
            return (Install-SpigetPlugin $rid $r.name $dir $mc $seen 0)
        }
        if ($in -match 'curseforge\.com/minecraft/bukkit-plugins/([^/?#]+)') {
            $slug = $Matches[1]
            if (-not (Ensure-CfKey)) { return $false }
            $hit = @((Cf-Get "/mods/search?gameId=432&classId=5&slug=$([uri]::EscapeDataString($slug))").data) | Select-Object -First 1
            if (-not $hit) { Write-Err "Not found."; return $false }
            Show-Art $hit; if($Bridge -and (Menu 'Review project' @('Install','Cancel')) -ne 0){return $false}; return (Install-CurseForgePlugin $hit.id $hit.name $dir $mc $seen 0)
        }
        if ($in -match '^https?://') {
            $name = [uri]::UnescapeDataString(($in -replace '[?#].*$', '').Split('/')[-1]); if (-not $name) { $name = 'plugin' }
            $p = Save-PluginJar $in $dir ([IO.Path]::GetFileNameWithoutExtension($name)) $null; return [bool]$p
        }
        Write-Err 'Not a link or file.'
    } catch { Write-Err $_.Exception.Message }
    return $false
}

function Add-Plugins($dir, $mc) {
    $items = @('SpigotMC     - browse popular plugins', 'Modrinth     - browse popular plugins', 'Hangar       - browse popular plugins (PaperMC)', 'CurseForge   - browse popular plugins (needs key)', 'Search       - all sites', 'Paste a link - link, URL or local .jar', 'Done')
    while ($true) {
        $n = @(Get-ChildItem (Join-Path $dir $Config.PluginsDir) -Filter *.jar -EA SilentlyContinue).Count
        $c = Menu "Plugins for Minecraft $mc ($n installed)" $items
        if ($c -lt 0 -or $c -eq 6) { return }
        try {
            $ok = $false
            switch ($c) {
                0 { $h = Browse-Plugins 'SpigotMC' $mc; if ($h) { $ok = Install-PluginHit $h $dir $mc } }
                1 { $h = Browse-Plugins 'Modrinth' $mc; if ($h) { $ok = Install-PluginHit $h $dir $mc } }
                2 { $h = Browse-Plugins 'Hangar' $mc; if ($h) { $ok = Install-PluginHit $h $dir $mc } }
                3 { $h = Browse-Plugins 'CurseForge' $mc; if ($h) { $ok = Install-PluginHit $h $dir $mc } }
                4 { $h = Search-Plugins $mc; if ($h) { $ok = Install-PluginHit $h $dir $mc } }
                5 { $ok = Resolve-PluginLink $dir $mc }
            }
            if ($ok -eq $true) { Toast 'Achievement get!' 'Plugin installed' }
        } catch { Write-Err $_.Exception.Message }
    }
}

# ================================================================ DATA PACKS
function Format-DpHit($h) {
    $info = if ($h.Info) { "  -  $($h.Info)" } else { '' }
    $dl = if ($h.Downloads -gt 0) { "   ($(Fmt-Num $h.Downloads) downloads)" } else { '' }
    '{0,-14} {1}{2}{3}' -f "[$($h.Source)]", $h.Title, $info, $dl
}

function Register-DpResourcePack($path, $dir, $label) {
    $rp = Join-Path $dir 'resourcepacks'; New-Item -ItemType Directory -Force $rp | Out-Null
    $dest = Join-Path $rp ("$label-resources.zip"); Copy-Item -LiteralPath $path $dest -Force
    Add-PackCandidate $dest $null "$label (resources)" $label
}

function Install-DatapackFile($path, $dir, $name, $depth) {
    $dpDir = Join-Path (Join-Path $dir 'world') 'datapacks'
    New-Item -ItemType Directory -Force $dpDir | Out-Null
    $safe = ("$name" -replace '\.zip$', '' -replace '[^A-Za-z0-9._-]+', '-').Trim('-')
    if (-not $safe) { $safe = 'datapack' }
    $names = @()
    try { $z = [IO.Compression.ZipFile]::OpenRead($path); try { foreach ($e in $z.Entries) { $names += $e.FullName } } finally { $z.Dispose() } }
    catch { Write-Err 'Not a valid .zip.'; return 0 }
    $hasRoot = ($names -contains 'pack.mcmeta')
    $hasData = (@($names | Where-Object { $_ -like 'data/*' }).Count -gt 0)
    $hasAssets = (@($names | Where-Object { $_ -like 'assets/*' }).Count -gt 0)
    if ($hasRoot) {
        if ($hasData) {
            Copy-Item -LiteralPath $path (Join-Path $dpDir "$safe.zip") -Force
            Write-Host "  Data pack: world\datapacks\$safe.zip" -ForegroundColor Green
            if ($hasAssets) { Register-DpResourcePack $path $dir $safe }
            return 1
        }
        if ($hasAssets -and -not $hasData) { Register-DpResourcePack $path $dir $safe; return 0 }
    }
    $count = 0; $folders = @()
    foreach ($n in $names) { if ($n -match '^([^/]+)/pack\.mcmeta$') { $folders += $Matches[1] } }
    foreach ($f in $folders) {
        if (@($names | Where-Object { $_ -like "$f/data/*" }).Count -eq 0) { continue }
        $destRoot = Join-Path $dpDir ($f -replace '[^A-Za-z0-9._ -]+', '-')
        $rootFull = [IO.Path]::GetFullPath($destRoot).TrimEnd('\') + '\'
        $z = [IO.Compression.ZipFile]::OpenRead($path)
        try {
            foreach ($e in @($z.Entries)) {
                if (-not $e.FullName.StartsWith("$f/") -or $e.FullName.EndsWith('/')) { continue }
                $rel = $e.FullName.Substring($f.Length + 1)
                $full = [IO.Path]::GetFullPath((Join-Path $destRoot ($rel -replace '/', '\')))
                if (-not $full.StartsWith($rootFull)) { continue }
                New-Item -ItemType Directory -Force (Split-Path $full) | Out-Null
                [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $full, $true)
            }
        } finally { $z.Dispose() }
        Write-Host "  Data pack: world\datapacks\$(Split-Path $destRoot -Leaf)" -ForegroundColor Green
        $count++
    }
    if ($count -gt 0) { return $count }
    if ($depth -lt 2) {
        $z = [IO.Compression.ZipFile]::OpenRead($path)
        try {
            foreach ($e in @($z.Entries)) {
                if ($e.FullName -notmatch '\.zip$' -or $e.Length -lt 1024) { continue }
                $tmp = New-TempPath '.zip'; [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $tmp, $true)
                try { $count += [int](Install-DatapackFile $tmp $dir ([IO.Path]::GetFileName($e.FullName)) ($depth + 1)) }
                finally { Remove-Item $tmp -Force -EA SilentlyContinue }
            }
        } finally { $z.Dispose() }
    }
    if ($count -eq 0 -and $depth -eq 0) { Write-Host '  [!] No data pack (pack.mcmeta) found.' -ForegroundColor Yellow }
    return $count
}

function Save-Datapack($url, $dir, $name, $sha1) {
    $leaf = (($name -replace '[^A-Za-z0-9._-]+', '-') + '.zip')
    $stageDir = Join-Path $TmpDir ('datapack-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $stageDir | Out-Null
    $stagePath = Join-Path $stageDir $leaf
    try {
        Save-ValidatedZipFromUrl $url $sha1 $stagePath $url | Out-Null
        return [int](Install-DatapackFile $stagePath $dir $name 0)
    } catch {
        Write-Err "Download failed: $($_.Exception.Message)"
        return 0
    } finally {
        Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Mr-SearchDatapacks($query, $mc, $limit) {
    $q = [uri]::EscapeDataString($query)
    $index = if ($query) { 'relevance' } else { 'downloads' }
    $r = $null
    foreach ($first in @('"categories:datapack"', '"project_type:datapack"')) {
        $f = "[$first]"; if ($mc) { $f += ",[`"versions:$mc`"]" }
        $facets = [uri]::EscapeDataString("[$f]")
        try { $r = Get-JsonCached "$MR/search?query=$q&facets=$facets&limit=$limit&index=$index" 30 } catch { $r = $null }
        if ($r -and @($r.hits).Count -gt 0) { break }
    }
    if (-not $r) { return }
    foreach ($h in $r.hits) {
        $vers = (@($h.versions) | Select-Object -Last 5) -join ', '
        New-PluginHit 'Modrinth' $h.project_id $h.title $h.downloads $h.description $h.author (Short-Date $h.date_modified) $h.description "https://modrinth.com/datapack/$($h.slug)" $vers $h.icon_url
    }
}

function Mr-DatapackVersion($projectId, $mc, $anyVersion) {
    $vs = @(Get-VersionsFor -Source Datapack -ProjectId $projectId -Mc $mc -Loader 'datapack' -AnyVersion:([bool]$anyVersion))
    if ($vs.Count -eq 0) { return $null }
    $rel = @($vs | Where-Object { $_.version_type -eq 'release' }) | Select-Object -First 1
    if ($rel) { return $rel }
    return $vs[0]
}
function Install-ModrinthDatapack($projectId, $title, $dir, $mc, $seen, $depth) {
    if ($seen.ContainsKey("mr-$projectId")) { return $true }
    $seen["mr-$projectId"] = $true
    $v = Mr-DatapackVersion $projectId $mc $false
    if (-not $v) {
        $v = Mr-DatapackVersion $projectId $mc $true
        if (-not $v) { Write-Host "  [!] No data pack for '$title'." -ForegroundColor Yellow; return $false }
        $vm = ($v.game_versions | Select-Object -Last 1)
        if ((Ask "'$title' has no $mc build (newest $vm). Install anyway? (y/n)" 'n') -ne 'y') { return $false }
    }
    $file = $v.files | Where-Object { -not $_.file_type } | Sort-Object { -not $_.primary } | Select-Object -First 1
    if (-not $file) { return $false }
    Write-Host "`nDownloading '$title' $($v.version_number) from Modrinth ..." -ForegroundColor Cyan
    $n = Save-Datapack $file.url $dir $title $file.hashes.sha1
    if ($n -lt 1) { return $false }
    foreach ($f in @($v.files | Where-Object { $_.file_type -match 'resource-pack' })) {
        try {
            $rp = Join-Path $dir 'resourcepacks'; New-Item -ItemType Directory -Force $rp | Out-Null
            $leaf = ([IO.Path]::GetFileName($f.filename) -replace '[^A-Za-z0-9._-]+', '-')
            $dest = Join-Path $rp $leaf
            Save-ValidatedZipFromUrl $f.url $null $dest $f.url | Out-Null
            Add-PackCandidate $dest $f.url $leaf $title
        } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    }
    if ($depth -lt 3) {
        foreach ($d in @($v.dependencies | Where-Object { $_.dependency_type -eq 'required' -and $_.project_id })) {
            try { $dp = Get-Json "$MR/project/$($d.project_id)"; [void](Install-ModrinthDatapack $dp.id $dp.title $dir $mc $seen ($depth + 1)) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
        }
    }
    return $true
}

function Cf-SearchDatapacks($query, $mc, $limit) {
    $u = "/mods/search?gameId=432&classId=6945&pageSize=$limit&sortOrder=desc"
    if ($query) { $u += '&searchFilter=' + [uri]::EscapeDataString($query) } else { $u += '&sortField=2' }
    if ($mc) { $u += "&gameVersion=$mc" }
    $r = Cf-Get $u
    foreach ($m in @($r.data)) {
        $auth = (@($m.authors) | Select-Object -First 1).name
        New-PluginHit 'CurseForge' $m.id $m.name $m.downloadCount $m.summary $auth (Short-Date $m.dateModified) $m.summary $m.links.websiteUrl '' $(if($m.logo.thumbnailUrl){$m.logo.thumbnailUrl}else{$m.logo.url})
    }
}

function Install-CurseForgeDatapack($modId, $title, $dir, $mc, $seen, $depth) {
    if ($seen.ContainsKey("cf-$modId")) { return $true }
    $seen["cf-$modId"] = $true
    if (-not (Ensure-CfKey)) { return $false }
    $files = @((Cf-Get "/mods/$modId/files?gameVersion=$mc&pageSize=30").data | Sort-Object { [datetime]$_.fileDate } -Descending)
    if ($files.Count -eq 0) {
        $files = @((Cf-Get "/mods/$modId/files?pageSize=30").data | Sort-Object { [datetime]$_.fileDate } -Descending)
        if ($files.Count -eq 0) { return $false }
        if ((Ask "'$title' has no $mc file. Newest? (y/n)" 'n') -ne 'y') { return $false }
    }
    $f = $files | Where-Object { $_.releaseType -eq 1 } | Select-Object -First 1
    if (-not $f) { $f = $files | Select-Object -First 1 }
    Write-Host "`nDownloading '$title' $($f.displayName) from CurseForge ..." -ForegroundColor Cyan
    $sha1 = $null
    if ($f.hashes) {
        $sha1 = ($f.hashes | Where-Object { $_.algo -eq 1 } | Select-Object -First 1).value
    }
    $n = Save-Datapack (Get-CfDownloadUrl $modId $f) $dir $title $sha1
    if ($n -lt 1) { return $false }
    if ($depth -lt 3) {
        foreach ($d in @($f.dependencies | Where-Object { $_.relationType -eq 3 })) {
            try { $dm = (Cf-Get "/mods/$($d.modId)").data; [void](Install-CurseForgeDatapack $dm.id $dm.name $dir $mc $seen ($depth + 1)) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
        }
    }
    return $true
}

function Vt-Categories($mc) {
    $mm = Get-McMinor $mc
    foreach ($v in @($mm, $mc)) {
        try { $r = Get-JsonCached "$VT/assets/resources/json/$v/dpcategories.json" 60; if ($r.categories) { return [pscustomobject]@{ Version = $v; Categories = @($r.categories) } } } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    }
    return $null
}

function Vt-Download($vt, $picked, $dir) {
    $g = @{}
    foreach ($p in $picked) {
        $k = "$($p.cat)".ToLower()
        if (-not $g.ContainsKey($k)) { $g[$k] = [System.Collections.ArrayList]::new() }
        [void]$g[$k].Add("$($p.name)")
    }
    $json = ConvertTo-Json -InputObject $g -Compress
    Write-Host "`nBuilding Vanilla Tweaks pack ($(@($picked).Count) tweaks) ..." -ForegroundColor Cyan
    $r = Invoke-RestMethod -Method Post -Uri "$VT/assets/server/zipdatapacks.php" -Body @{ packs = $json; version = $vt.Version } -UserAgent $UA -TimeoutSec 60
    if ($r -is [string]) { $r = $r | ConvertFrom-Json }
    if ($r.status -ne 'success' -or -not $r.link) { throw "VT refused: $($r.message)" }
    return ((Save-Datapack ($VT + $r.link) $dir 'VanillaTweaks' $null) -gt 0)
}

function Browse-VanillaTweaks($dir, $mc) {
    $vt = Vt-Categories $mc
    if (-not $vt) { Write-Host "  Vanilla Tweaks has no data packs for $mc." -ForegroundColor Yellow; return $false }
    $sel = [ordered]@{}
    $ci = 0
    while ($true) {
        $cats = @($vt.Categories)
        $labels = @($cats | ForEach-Object { '{0}   ({1} tweaks)' -f $_.category, @($_.packs).Count })
        $labels += "DOWNLOAD selection ($($sel.Count) chosen)"
        $i = Menu "Vanilla Tweaks - choose category (Minecraft $($vt.Version))" $labels $ci
        if ($i -lt 0 -or $i -eq $cats.Count) { break }
        $ci = $i
        $cat = $cats[$i]
        $pi = 0
        while ($true) {
            $packs = @($cat.packs)
            $pl = @($packs | ForEach-Object {
                $mark = if ($sel.Contains("$($cat.category)|$($_.name)")) { '[x]' } else { '[ ]' }
                "$mark $($_.display) - $($_.description)"
            })
            $j = Menu "$($cat.category) - Enter=toggle, Esc=back" $pl $pi
            if ($j -lt 0) { break }
            $pi = $j
            $key = "$($cat.category)|$($packs[$j].name)"
            if ($sel.Contains($key)) { $sel.Remove($key) } else { $sel[$key] = @{ cat = $cat.category; name = $packs[$j].name } }
        }
    }
    if ($sel.Count -eq 0) { return $false }
    if ((Ask "Download $($sel.Count) selected tweak(s)? (y/n)" 'y') -ne 'y') { return $false }
    return (Vt-Download $vt @($sel.Values) $dir)
}

function Vt-SearchHits($query, $mc, $limit) {
    $vt = Vt-Categories $mc
    if (-not $vt) { return }
    $n = 0
    foreach ($c in @($vt.Categories)) {
        foreach ($p in @($c.packs)) {
            if ("$($p.display) $($p.description)" -notlike "*$query*") { continue }
            New-PluginHit 'VanillaTweaks' "$($c.category)|$($p.name)" $p.display 0 $p.description $null '' $p.description 'https://vanillatweaks.net/picker/datapacks/' $vt.Version
            $n++; if ($n -ge $limit) { return }
        }
    }
}

function Install-VtHit($hit, $dir, $mc) {
    $vt = Vt-Categories $mc
    if (-not $vt) { return $false }
    $parts = "$($hit.Id)" -split '\|', 2
    return (Vt-Download $vt @(@{ cat = $parts[0]; name = $parts[1] }) $dir)
}

function Pmc-Hits($url, $limit) {
    try { $html = (Invoke-WebRequest -Uri $url -UseBasicParsing -UserAgent $PmcUA -TimeoutSec $Config.ApiTimeoutSec).Content } catch { return @() }
    $done = @{}; $out = @()
    foreach ($m in [regex]::Matches($html, 'href="(?:https://www\.planetminecraft\.com)?/data-pack/([a-z0-9][a-z0-9_\-]*)/?"')) {
        $slug = $m.Groups[1].Value; if ($done.ContainsKey($slug)) { continue }; $done[$slug] = $true
        $title = (Get-Culture).TextInfo.ToTitleCase(($slug -replace '[-_]+', ' '))
        $out += New-PluginHit 'PlanetMC' $slug $title 0 'Planet Minecraft (version not checked)' $null '' '' "$PMC/data-pack/$slug/" ''
        if ($out.Count -ge $limit) { break }
    }
    return $out
}

function Pmc-Search($query, $limit) {
    $u = "$PMC/data-packs/"
    if ($query) { $u += '?keywords=' + [uri]::EscapeDataString($query) }
    return @(Pmc-Hits $u $limit)
}

function Import-FromDownloads($dir, $title) {
    Read-Host '  Click Download in browser, wait for completion, then press Enter' | Out-Null
    $dl = $null
    try { $dl = (New-Object -ComObject Shell.Application).Namespace('shell:Downloads').Self.Path } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    if (-not $dl -or -not (Test-Path $dl)) { $dl = Join-Path $env:USERPROFILE 'Downloads' }
    $f = Get-ChildItem $dl -Filter *.zip -EA SilentlyContinue | Where-Object { $_.LastWriteTime -gt (Get-Date).AddMinutes(-20) } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    $path = $null
    if ($f) {
        $a = Ask "Use '$($f.Name)' from Downloads? (y, or paste path)" 'y'
        if ($a -eq 'y') { $path = $f.FullName } else { $path = $a.Trim('"') }
    } else { $path = (Read-Host '  No new .zip in Downloads. Paste file path (Enter=cancel)').Trim().Trim('"') }
    if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    return ((Install-DatapackFile $path $dir $title 0) -gt 0)
}

function Install-PmcDatapack($slug, $title, $dir) {
    $page = "$PMC/data-pack/$slug/"
    try {
        $html = (Invoke-WebRequest -Uri $page -UseBasicParsing -UserAgent $PmcUA -TimeoutSec $Config.ApiTimeoutSec).Content
        $links = @()
        foreach ($m in [regex]::Matches($html, 'href="([^"]*/data-pack/' + [regex]::Escape($slug) + '/download[^"]*)"')) { $links += $m.Groups[1].Value }
        foreach ($m in [regex]::Matches($html, 'href="(https?://[^"]+\.zip)"')) { $links += $m.Groups[1].Value }
        foreach ($l in @($links | Select-Object -Unique -First 3)) {
            $abs = if ($l -match '^https?://') { $l } else { $PMC + $l }
            if ((Save-Datapack $abs $dir $title $null) -gt 0) { return $true }
        }
    } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    Write-Host '  Planet Minecraft blocks scripts - opening in browser.' -ForegroundColor Yellow
    Start-Process $page
    return (Import-FromDownloads $dir $title)
}

function Install-DatapackHit($hit, $dir, $mc) {
    Show-Art $hit
    $seen = @{}
    switch ($hit.Source) {
        'Modrinth'      { return (Install-ModrinthDatapack   $hit.Id $hit.Title $dir $mc $seen 0) }
        'CurseForge'    { return (Install-CurseForgeDatapack $hit.Id $hit.Title $dir $mc $seen 0) }
        'VanillaTweaks' { return (Install-VtHit $hit $dir $mc) }
        'PlanetMC'      { return (Install-PmcDatapack $hit.Id $hit.Title $dir) }
    }
    return $false
}

function Browse-Datapacks($source, $mc) {
    try {
        $hits = @()
        switch ($source) {
            'Modrinth'   { $hits = @(Mr-SearchDatapacks '' $mc 25) }
            'CurseForge' { if (-not (Ensure-CfKey)) { return $null }; $hits = @(Cf-SearchDatapacks '' $mc 25) }
            'PlanetMC'   { $hits = @(Pmc-Search '' 25) }
        }
        if ($hits.Count -eq 0) { Write-Host "No data packs on $source for $mc." -ForegroundColor Yellow; return $null }
        if($Bridge){$Bridge.art=$null;$script:cards=@($hits|Select-Object Icon,Summary,Downloads,Score)}
        $i = Menu "$source - popular data packs ($mc)" ($hits | ForEach-Object { Format-DpHit $_ })
        if ($i -lt 0) { return $null }
        return $hits[$i]
    } catch {
        Write-Err $_.Exception.Message
        if ($source -eq 'PlanetMC') {
            if ((Ask 'Open Planet Minecraft in browser and import by hand? (y/n)' 'y') -eq 'y') {
                Start-Process "$PMC/data-packs/"
                return [pscustomobject]@{ Source = 'PlanetMC'; Id = $null; Title = 'planet-minecraft-pack'; Manual = $true }
            }
        }
        return $null
    }
}

function Search-Datapacks($mc, $dir) {
    $q = Ask 'Data pack name to search' ''
    if (-not $q) { return $null }
    $res = @()
    try { $res += @(Mr-SearchDatapacks $q $mc 10) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    try { $res += @(Vt-SearchHits $q $mc 10) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    if (-not $script:CfKey) { $script:CfKey = Read-CfKeyFile }
    if ($script:CfKey) { try { $res += @(Cf-SearchDatapacks $q $mc 10) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } } }
    try { $res += @(Pmc-Search $q 8) } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }
    if ($res.Count -eq 0) { Write-Host "Nothing for '$q'." -ForegroundColor Yellow; return $null }
        if($Bridge){$Bridge.art=$null;$script:cards=@($res|Select-Object Icon,Summary,Downloads,Score)}
    $i = Menu "Results for '$q'" ($res | ForEach-Object { Format-DpHit $_ })
    if ($i -lt 0) { return $null }
    $h = $res[$i]; Show-PluginInfo $h
    if ((Ask 'Install this data pack? (y/n)' 'y') -ne 'y') { return $null }
    return $h
}

function Resolve-DatapackLink($dir, $mc) {
    $in = (Read-Host "`nData pack link (Modrinth/CurseForge/VT/PMC), .zip URL, or local .zip/folder path").Trim().Trim('"')
    if (-not $in) { return $false }
    $seen = @{}
    try {
        if (Test-Path -LiteralPath $in -PathType Leaf) { return ((Install-DatapackFile $in $dir (Split-Path $in -Leaf) 0) -gt 0) }
        if (Test-Path -LiteralPath $in -PathType Container) {
            if (-not (Test-Path (Join-Path $in 'pack.mcmeta'))) { Write-Err 'No pack.mcmeta.'; return $false }
            $dpDir = Join-Path (Join-Path $dir 'world') 'datapacks'; New-Item -ItemType Directory -Force $dpDir | Out-Null
            Copy-Item -LiteralPath $in (Join-Path $dpDir (Split-Path $in -Leaf)) -Recurse -Force
            Write-Host "  Installed: world\datapacks\$(Split-Path $in -Leaf)" -ForegroundColor Green; return $true
        }
        if ($in -match 'modrinth\.com/(?:datapack|plugin|mod|project)/([^/?#]+)') { $p = Get-Json "$MR/project/$($Matches[1])"; Show-Art $p; if($Bridge -and (Menu 'Review project' @('Install','Cancel')) -ne 0){return $false}; return (Install-ModrinthDatapack $p.id $p.title $dir $mc $seen 0) }
        if ($in -match 'curseforge\.com/minecraft/data-packs/([^/?#]+)') {
            $slug = $Matches[1]; if (-not (Ensure-CfKey)) { return $false }
            $hit = @((Cf-Get "/mods/search?gameId=432&classId=6945&slug=$([uri]::EscapeDataString($slug))").data) | Select-Object -First 1
            if (-not $hit) { Write-Err 'Not found.'; return $false }
            Show-Art $hit; if($Bridge -and (Menu 'Review project' @('Install','Cancel')) -ne 0){return $false}; return (Install-CurseForgeDatapack $hit.id $hit.name $dir $mc $seen 0)
        }
        if ($in -match 'vanillatweaks\.net') { return (Browse-VanillaTweaks $dir $mc) }
        if ($in -match 'planetminecraft\.com/data-pack/([^/?#]+)') { return (Install-PmcDatapack $Matches[1] $Matches[1] $dir) }
        if ($in -match '^https?://') {
            $name = [uri]::UnescapeDataString(($in -replace '[?#].*$', '').Split('/')[-1]); if (-not $name) { $name = 'datapack' }
            return ((Save-Datapack $in $dir $name $null) -gt 0)
        }
        Write-Err 'Not a link or file.'
    } catch { Write-Err $_.Exception.Message }
    return $false
}

function Add-Datapacks($dir, $mc) {
    $items = @('Modrinth       - browse popular data packs', 'CurseForge     - browse (needs key)', 'Vanilla Tweaks - pick tweaks, site builds one download', 'Planet Minecraft - browse (opens browser if needed)', 'Search         - all sites', 'Paste a link   - link, URL or file', 'Done')
    while ($true) {
        $dpDir = Join-Path (Join-Path $dir 'world') 'datapacks'
        $n = @(Get-ChildItem $dpDir -EA SilentlyContinue).Count
        $c = Menu "Data packs for Minecraft $mc ($n installed)" $items
        if ($c -lt 0 -or $c -eq 6) { return }
        try {
            $ok = $false
            switch ($c) {
                0 { $h = Browse-Datapacks 'Modrinth' $mc; if ($h) { $ok = Install-DatapackHit $h $dir $mc } }
                1 { $h = Browse-Datapacks 'CurseForge' $mc; if ($h) { $ok = Install-DatapackHit $h $dir $mc } }
                2 { $ok = Browse-VanillaTweaks $dir $mc }
                3 { $h = Browse-Datapacks 'PlanetMC' $mc; if ($h -and $h.Manual) { $ok = Import-FromDownloads $dir $h.Title } elseif ($h) { $ok = Install-DatapackHit $h $dir $mc } }
                4 { $h = Search-Datapacks $mc $dir; if ($h) { $ok = Install-DatapackHit $h $dir $mc } }
                5 { $ok = Resolve-DatapackLink $dir $mc }
            }
            if ($ok -eq $true) { Toast 'Achievement get!' 'Data pack installed' }
        } catch { Write-Err $_.Exception.Message }
    }
}

# ================================================================ SETTINGS PAGE
$script:SettingSpecs = @(
    @{ Key = 'difficulty'; Label = 'Difficulty'; Type = 'enum'; Opts = @('peaceful','easy','normal','hard'); Def = 'easy' },
    @{ Key = 'gamemode'; Label = 'Game mode'; Type = 'enum'; Opts = @('survival','creative','adventure','spectator'); Def = 'survival' },
    @{ Key = 'force-gamemode'; Label = 'Force game mode on join'; Type = 'bool'; Def = 'false' },
    @{ Key = 'hardcore'; Label = 'Hardcore'; Type = 'bool'; Def = 'false' },
    @{ Key = 'pvp'; Label = 'PvP'; Type = 'bool'; Def = 'true' },
    @{ Key = 'spawn-protection'; Label = 'Spawn protection (0=off)'; Type = 'int'; Def = '16' },
    @{ Key = 'spawn-monsters'; Label = 'Spawn monsters'; Type = 'bool'; Def = 'true' },
    @{ Key = 'spawn-animals'; Label = 'Spawn animals'; Type = 'bool'; Def = 'true' },
    @{ Key = 'allow-nether'; Label = 'Nether enabled'; Type = 'bool'; Def = 'true' },
    @{ Key = 'allow-flight'; Label = 'Allow flying'; Type = 'bool'; Def = 'false' },
    @{ Key = 'generate-structures'; Label = 'Generate structures'; Type = 'bool'; Def = 'true' },
    @{ Key = 'enable-command-block'; Label = 'Command blocks'; Type = 'bool'; Def = 'false' },
    @{ Key = 'white-list'; Label = 'Whitelist'; Type = 'bool'; Def = 'false' },
    @{ Key = 'online-mode'; Label = 'Verified accounts only'; Type = 'bool'; Def = 'true' },
    @{ Key = 'view-distance'; Label = 'View distance (chunks)'; Type = 'int'; Def = '10' },
    @{ Key = 'max-players'; Label = 'Max players'; Type = 'int'; Def = '20' },
    @{ Key = 'server-port'; Label = 'Port'; Type = 'int'; Def = [string]$Config.ServerPort },
    @{ Key = 'motd'; Label = 'Server name (MOTD)'; Type = 'text'; Def = 'A Minecraft Server' },
    @{ Key = '@ram'; Label = 'RAM for server (GB)'; Type = 'ram'; Def = '4' }
)

function Edit-ServerSettings($dir) {
    [void](Save-SettingsPoint $dir)
    $props = Join-Path $dir $Config.PropsFile
    $sel = 0
    while ($true) {
        $cfg = Get-Content (Join-Path $dir 'server.json') -Raw | ConvertFrom-Json
        $rows = @()
        foreach ($sp in $script:SettingSpecs) {
            $val = if ($sp.Type -eq 'ram') { "$($cfg.ramGB)" } else { Get-Prop $props $sp.Key $sp.Def }
            if ($sp.Type -eq 'text' -and $val -eq '') { $val = '(random)' }
            $rows += ('{0,-38} {1}' -f $sp.Label, $val)
        }
        $rows += '<< Back'
        $i = Menu 'Server settings (Enter=change)' $rows $sel
        if ($i -lt 0 -or $i -ge $script:SettingSpecs.Count) { return }
        $sel = $i
        $sp = $script:SettingSpecs[$i]
        if($sp.Key -eq 'online-mode'){Set-WMAccess $dir;continue}
        switch ($sp.Type) {
            'bool' {
                $cur = Get-Prop $props $sp.Key $sp.Def
                $new = if ($cur -eq 'true') { 'false' } else { 'true' }
                Set-Props $props ([ordered]@{ $sp.Key = $new })
            }
            'enum' {
                $cur = Get-Prop $props $sp.Key $sp.Def
                $j = Menu $sp.Label $sp.Opts ([array]::IndexOf($sp.Opts, $cur))
                if ($j -ge 0) { Set-Props $props ([ordered]@{ $sp.Key = $sp.Opts[$j] }) }
            }
            'int' {
                $cur = Get-Prop $props $sp.Key $sp.Def
                $n = Ask $sp.Label $cur
                if ($n -notmatch '^\d+$') { Write-Host '  [!] Whole number required.' -ForegroundColor Yellow }
                elseif ($sp.Key -eq 'server-port' -and ([int]$n -lt 1 -or [int]$n -gt 65535)) { Write-Host '  [!] Port must be 1-65535.' -ForegroundColor Yellow }
                else { Set-Props $props ([ordered]@{ $sp.Key = $n }) }
            }
            'text' {
                $cur = Get-Prop $props $sp.Key $sp.Def
                Write-Host "  Current: $cur" -ForegroundColor DarkGray
                $n = (Read-Host "  New value ('-' = clear, Enter = keep)").Trim()
                if ($n -eq '-') { Set-Props $props ([ordered]@{ $sp.Key = '' }) }
                elseif ($n -ne '') { Set-Props $props ([ordered]@{ $sp.Key = $n }) }
            }
            'ram' {
                $n = Ask $sp.Label "$($cfg.ramGB)"
                if ($n -match '^\d+$' -and [int]$n -ge 1) { Update-ServerJson $dir ([ordered]@{ ramGB = [int]$n }) }
                else { Write-Host '  [!] Whole number required.' -ForegroundColor Yellow }
            }
        }
    }
}

# ================================================================ INSTALLED JARS MENU
function Remove-InstalledJar($dir, $jar, $label) {
    if ((Ask "Remove $label '$($jar.Name)'? (y/n)" 'n') -ne 'y') { return $false }
    if ($label -eq 'mod' -and @(Get-WorldFolders $dir).Count -gt 0) {
        Write-Host '  Removing a mod can damage the world.' -ForegroundColor Yellow
        if ((Ask 'Back up first? (y/n)' 'y') -eq 'y') { [void](New-WorldBackup $dir 'before-remove' $false) }
    }
    Remove-Item $jar.FullName -Force
    Write-Host "  Removed: $($jar.Name)" -ForegroundColor Green
    return $true
}

function Restore-ClientOnlyMods($dir) {
    $cdir = Join-Path $dir 'mods-client-only'
    $jars = @(Get-ChildItem $cdir -Filter *.jar -File -ErrorAction SilentlyContinue | Sort-Object Name)
    if ($jars.Count -eq 0) { Write-Host '  No mods in mods-client-only.' -ForegroundColor Yellow; return }
    Write-Host '  These were moved out as client-side. Putting one back can CRASH the server.' -ForegroundColor Yellow
    $rows = @("Restore ALL ($($jars.Count))") + @($jars | ForEach-Object { $_.Name }) + '<< Back'
    $i = Menu 'Restore which mod?' $rows
    if ($i -lt 0 -or $i -gt $jars.Count) { return }
    $pick = if ($i -eq 0) { $jars } else { @($jars[$i - 1]) }
    $mods = Join-Path $dir $Config.ModsDir; New-Item -ItemType Directory -Force $mods | Out-Null
    $allowFile = Join-Path $dir 'mods-client-only\ALLOW.json'
    New-Item -ItemType Directory -Force (Split-Path $allowFile) | Out-Null
    $list = @()
    if (Test-Path -LiteralPath $allowFile) {
        try { $list = @(Get-Content -LiteralPath $allowFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop) }
        catch { Write-Log 'WARN' "Restore-ClientOnlyMods: ALLOW.json unreadable; rebuilding it: $($_.Exception.Message)"; $list = @() }
    }
    $names = @{}; foreach ($n in $list) { if ($n) { $names[[string]$n] = $true } }
    foreach ($j in $pick) {
        Move-Item -LiteralPath $j.FullName -Destination $mods -Force
        if (-not $names.ContainsKey($j.Name)) { $list += $j.Name; $names[$j.Name] = $true }
        Write-Host "  Restored: $($j.Name)" -ForegroundColor Green
    }
    $json = ConvertTo-Json -InputObject @($list) -Depth 3
    [IO.File]::WriteAllText($allowFile, $json, [Text.UTF8Encoding]::new($false))
}

function Unlock-ClientOnlyMod($dir) {
    $allowFile = Join-Path $dir 'mods-client-only\ALLOW.json'
    $list = @()
    if (Test-Path -LiteralPath $allowFile) {
        try { $list = @(Get-Content -LiteralPath $allowFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop) }
        catch { Write-Log 'WARN' "Unlock-ClientOnlyMod: ALLOW.json unreadable: $($_.Exception.Message)"; Write-Host '  ALLOW.json is invalid; nothing changed.' -ForegroundColor Yellow; return }
    }
    $list = @($list | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -Unique)
    if ($list.Count -eq 0) { Write-Host '  No client-only overrides to unlock.' -ForegroundColor Yellow; return }
    $pick = Menu 'Unlock this mod (allow on server)' (@($list | ForEach-Object { [string]$_ }) + '<< Back')
    if ($pick -lt 0 -or $pick -ge $list.Count) { return }
    $name = [string]$list[$pick]
    $remaining = @($list | Where-Object { -not [string]::Equals([string]$_, $name, [StringComparison]::OrdinalIgnoreCase) })
    $json = ConvertTo-Json -InputObject @($remaining) -Depth 3
    New-Item -ItemType Directory -Force (Split-Path $allowFile) | Out-Null
    [IO.File]::WriteAllText($allowFile, $json, [Text.UTF8Encoding]::new($false))
    Write-Host "  Unlocked override for '$name'. It may be moved out again on next startup." -ForegroundColor Green
}

function Update-InstalledJars($dir, $kind, $mc, $upgrade) {
    $folder = if ($kind -eq 'plugins') { 'plugins' } else { 'mods' }
    $cfg = Get-Cfg $dir
    $loaders = @(if ($kind -eq 'plugins') { 'paper'; 'spigot'; 'bukkit'; 'purpur'; 'folia' } else { "$($cfg.loader)" })
    $jars = @(Get-ChildItem (Join-Path $dir $folder) -Filter *.jar -File -EA SilentlyContinue)
    if ($jars.Count -eq 0) { Write-Host "  No jars in $folder\." -ForegroundColor Yellow; return }
    Write-Host "`nChecking $($jars.Count) file(s) on Modrinth for $mc ..." -ForegroundColor Cyan
    $hashOf = @{}
    foreach ($j in $jars) { $hashOf[$j.FullName] = (Get-FileHash $j.FullName -Algorithm SHA1).Hash.ToLower() }
    $hs = @($hashOf.Values | Select-Object -Unique)
    $curV = @{}; $newV = @{}
    try {
        for ($i = 0; $i -lt $hs.Count; $i += 200) {
            $chunk = @($hs[$i..([math]::Min($i + 199, $hs.Count - 1))])
            $b1 = @{ hashes = $chunk; algorithm = 'sha1' } | ConvertTo-Json
            $r1 = Invoke-RestMethod -Method Post -Uri "$MR/version_files" -Body $b1 -ContentType 'application/json' -UserAgent $UA -TimeoutSec $Config.ApiTimeoutSec
            foreach ($p in $r1.PSObject.Properties) { $curV[$p.Name] = $p.Value }
            $b2 = @{ hashes = $chunk; algorithm = 'sha1'; loaders = $loaders; game_versions = @("$mc") } | ConvertTo-Json
            $r2 = Invoke-RestMethod -Method Post -Uri "$MR/version_files/update" -Body $b2 -ContentType 'application/json' -UserAgent $UA -TimeoutSec $Config.ApiTimeoutSec
            foreach ($p in $r2.PSObject.Properties) { $newV[$p.Name] = $p.Value }
        }
    } catch { Write-Err "Modrinth lookup failed: $($_.Exception.Message)"; return }
    $plan = @(); $unknown = @(); $noBuild = @(); $upToDate = 0
    foreach ($j in $jars) {
        $h = $hashOf[$j.FullName]; $cv = $curV[$h]
        if (-not $cv) { $unknown += $j.Name; continue }
        $nv = $newV[$h]
        if (-not $nv) { $noBuild += $j; continue }
        $nf = $nv.files | Where-Object { $_.primary } | Select-Object -First 1
        if (-not $nf) { $nf = $nv.files | Select-Object -First 1 }
        if (-not $nf) { continue }
        if ($nf.hashes.sha1 -ieq $h) { $upToDate++; continue }
        if ((To-Utc $nv.date_published) -le (To-Utc $cv.date_published)) { $upToDate++; continue }
        if ($cv.version_type -eq 'release' -and $nv.version_type -ne 'release') { $upToDate++; continue }
        $plan += [pscustomobject]@{ Jar = $j; Old = $cv.version_number; New = $nv.version_number; File = $nf; Ver = $nv }
    }
    Write-Host "  Up to date: $upToDate  Updates: $($plan.Count)  Not on Modrinth: $($unknown.Count)" -ForegroundColor Green
    if ($unknown.Count -gt 0) { $unknown | Select-Object -First 15 | ForEach-Object { Write-Host "    ? $_" -ForegroundColor DarkGray } }
    if ($noBuild.Count -gt 0) {
        Write-Host "  [!] No build for $mc / $($loaders -join ','): $($noBuild.Count)" -ForegroundColor Yellow
        $noBuild | Select-Object -First 15 | ForEach-Object { Write-Host "    ! $($_.Name)" -ForegroundColor Yellow }
        if ($upgrade) {
            Write-Host '    They will likely crash the server on the new version.' -ForegroundColor Yellow
            if ((Ask 'Move them to *-incompatible\? (y/n)' 'y') -eq 'y') {
                $idir = Join-Path $dir "$folder-incompatible"; New-Item -ItemType Directory -Force $idir | Out-Null
                foreach ($j in $noBuild) { Move-Item $j.FullName $idir -Force }
                Write-Host "  Moved $($noBuild.Count) to $folder-incompatible\" -ForegroundColor Green
            }
        }
    }
    if ($plan.Count -eq 0) { return }
    foreach ($p in $plan) { Write-Host ('    {0}: {1} -> {2}' -f $p.Jar.Name, $p.Old, $p.New) -ForegroundColor White }
    if ((Ask "Install $($plan.Count) update(s)? Old files kept in old-$folder\ (y/n)" 'y') -ne 'y') { return }
    if ($kind -ne 'plugins' -and @(Get-WorldFolders $dir).Count -gt 0) {
        if ((Ask 'Back up world first? (y/n)' 'y') -eq 'y') { [void](New-WorldBackup $dir 'before-update' $false) }
    }
    $oldDir = Join-Path $dir "old-$folder"; $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'; $done = 0
    foreach ($p in $plan) {
        $staged = New-TempPath '.jar'
        try {
            Write-Host "`nUpdating $($p.Jar.Name) ..." -ForegroundColor Cyan
            $leaf = [IO.Path]::GetFileName($p.File.filename) -replace '[^A-Za-z0-9._-]+', '-'
            if ($leaf -notmatch '\.jar$') { $leaf += '.jar' }
            Save-FileFromUrl $p.File.url $p.File.hashes.sha1 $staged | Out-Null
            New-Item -ItemType Directory -Force $oldDir | Out-Null
            if (!(Test-ZipFile $staged)) { throw 'Invalid update' }
            $prior = Join-Path $oldDir "$stamp-$($p.Jar.Name)"
            $target = Join-Path (Join-Path $dir $folder) $leaf
            if ($target -ne $p.Jar.FullName -and (Test-Path -LiteralPath $target)) { throw 'Filename collision' }
            if ($folder -eq 'mods') { Assert-ModSet $dir @($staged) $p.Jar.FullName }
            [IO.File]::Move($p.Jar.FullName,$prior)
            try {
                Link-CachedFile $staged $target
                if ($folder -eq 'mods') { Update-ModRecord $dir $hashOf[$p.Jar.FullName] $target $p.Ver }
            } catch {
                if ([IO.File]::Exists($target)) { [IO.File]::Delete($target) }
                [IO.File]::Move($prior,$p.Jar.FullName); throw
            }

            Write-Host "  Updated: $leaf" -ForegroundColor Green
            $done++
        } catch { Write-Host "  [!] Skipped $($p.Jar.Name): $($_.Exception.Message)" -ForegroundColor Yellow }
        finally { Remove-Item $staged -Force -EA SilentlyContinue }
    }
    Toast 'Update finished' "$done of $($plan.Count) updated"
}

function Show-InstalledMenu($dir, $kind) {
    $folder = if ($kind -eq 'plugins') { 'plugins' } else { 'mods' }
    $label = if ($kind -eq 'plugins') { 'plugin' } else { 'mod' }
    $sel = 0
    while ($true) {
        $cfg = Get-Cfg $dir
        $jars = @(Get-ChildItem (Join-Path $dir $folder) -Filter *.jar -File -EA SilentlyContinue | Sort-Object Name)
        $cj = @(Get-ChildItem (Join-Path $dir 'mods-client-only') -Filter *.jar -File -EA SilentlyContinue)
        $items = @(); $acts = @()
        $items += 'Update all (checks Modrinth)'; $acts += 'update'
        if ($kind -eq 'mods' -and $cj.Count -gt 0) { $items += "Restore client-only mods ($($cj.Count) moved)"; $acts += 'restore' }
        if ($kind -eq 'mods') {
            $allowFile = Join-Path $dir 'mods-client-only\ALLOW.json'; $allowCount = 0
            if (Test-Path -LiteralPath $allowFile) { try { $allowCount = @((Get-Content -LiteralPath $allowFile -Raw | ConvertFrom-Json)).Count } catch { Write-Log 'WARN' "Show-InstalledMenu ALLOW.json: $($_.Exception.Message)" } }
            if ($allowCount -gt 0) { $items += "Unlock this mod (allow on server) ($allowCount overrides)"; $acts += 'unlock' }
        }
        $first = $items.Count
        foreach ($j in $jars) { $items += ('{0}   ({1:N0} KB)' -f $j.Name, ($j.Length / 1KB)); $acts += 'rm' }
        $items += '<< Back'; $acts += 'back'
        $c = Menu "Installed ${folder}: $($jars.Count) (Enter on one=remove)" $items $sel
        if ($c -lt 0 -or $acts[$c] -eq 'back') { return }
        $sel = $c
        try {
            switch ($acts[$c]) {
                'update'  { Update-InstalledJars $dir $kind $cfg.mc $false }
                'restore' { Restore-ClientOnlyMods $dir }
                'unlock'  { Unlock-ClientOnlyMod $dir }
                'rm'      { [void](Remove-InstalledJar $dir $jars[$c - $first] $label) }
            }
        } catch { Write-Err $_.Exception.Message }
    }
}

function Remove-WholeServer($dir) {
    $name = Split-Path $dir -Leaf
    Write-Host "`n  This DELETES server '$name', its world, mods, backups." -ForegroundColor Red
    if (@(Get-WorldFolders $dir).Count -gt 0 -and (Ask 'Copy world to Desktop first? (y/n)' 'y') -eq 'y') {
        $b = New-WorldBackup $dir 'final' $false
        if ($b) {
            try { $out = Join-Path ([Environment]::GetFolderPath('Desktop')) "$name-world.zip"; Copy-Item $b $out -Force; Write-Host "  Copy: $out" -ForegroundColor Green }
            catch { Write-Err "Desktop copy failed: $($_.Exception.Message)"; return $false }
        }
    }
    $decision = Menu "Delete $name after making the safety backup?" @('No, keep this server','Yes, delete this server')
    if ($decision -ne 1) { Write-Host '  Cancelled.' -ForegroundColor Yellow; return $false }
    Remove-Item $dir -Recurse -Force
    Toast 'Server deleted' $name
    return $true
}

function Upgrade-Server($dir,[switch]$Repair) {
    $cfg = Get-Cfg $dir
    $loader = $cfg.loader; $old = $cfg.mc
    $kind = Get-ServerKind $cfg
    $pin=$null
    if($Repair){
        $new=$old
        if($loader -in 'fabric','forge','neoforge'){$pin=$cfg.loaderVersion}
        if((Ask "Reinstall $loader for ${old}? Paper uses the latest build. Keep previous files in old-server. (yes/no)" 'no') -notmatch '^(y|yes)$'){return}
        [void](Save-SettingsPoint $dir)
    }else{
    if ($cfg.pack) {
        Write-Host "  [!] This is modpack '$($cfg.pack)'. Upgrading will likely break it." -ForegroundColor Yellow
        if ((Ask 'Continue? (y/n)' 'n') -ne 'y') { return }
    }
    Write-Host "`nFetching versions..." -ForegroundColor DarkGray
    $all = if ($loader -eq 'paper') { @(Get-PaperVersions) } else { @(Get-AvailableVersions $loader) }
    $newer = @(Sort-Versions @($all | Where-Object { $_ -match '^\d+(\.\d+)+$' -and ([version]$_) -gt ([version]$old) }))
    if ($newer.Count -eq 0) { Write-Host "  $old is the newest for $loader." -ForegroundColor Green; return }
    Write-Host ("Newer: " + (($newer | Select-Object -First 15) -join ', '))
    $new = Ask 'Upgrade to (Enter=newest)' $newer[0]
    if ($newer -notcontains $new) { Write-Err "Not a valid newer version."; return }
    Write-Host "`n  $old -> $new" -ForegroundColor Yellow
    if ((Ask 'Continue? (y/n)' 'n') -ne 'y') { return }

    }
    $script:Java = Get-Java $new
    if (!$script:Java) { return }
    if (@(Get-WorldFolders $dir).Count -and !(New-WorldBackup $dir "before-$new" $false)) { throw 'Backup failed' }
    $stage = Join-Path $dir ('.upgrade-'+[guid]::NewGuid())
    $snap = Join-Path $dir ('old-server/upgrade-'+[guid]::NewGuid())
    [void][IO.Directory]::CreateDirectory($stage)
    $saved = @(); $placed = @()
    try {
        $res = @(Install-Loader $loader $new $stage $pin)
        $lv = $res[-1]
        if ($loader -in 'vanilla','paper','fabric' -and !(Test-ZipFile (Join-Path $stage $Config.ServerJar))) { throw 'New server JAR missing or invalid' }
        if($Repair -and !(Test-CoreFiles $stage $cfg)){throw 'Failed to verify replacement files.'}
        Copy-Item -LiteralPath (Join-Path $dir 'server.json') -Destination $stage
        Update-ServerJson $stage ([ordered]@{mc=$new; loaderVersion=$lv})
        $entries = @(Get-ChildItem -LiteralPath $stage -Force)
        [void][IO.Directory]::CreateDirectory($snap)
        foreach ($item in Get-ChildItem -LiteralPath $dir -Force) {
            if ($item.Name -in $entries.Name -or $item.Name -match '^(neo)?forge-.*\.jar$') {
                if ($item.Name -in @('mods','config','plugins','backups','old-server','server.properties','eula.txt') -or $item.Name -in @(Get-WorldFolders $dir)) { throw "Protected directory: $item" }
                Move-Item -LiteralPath $item.FullName -Destination $snap
                $saved += $item.Name
            }
        }
        foreach ($item in $entries) { Move-Item -LiteralPath $item.FullName -Destination $dir; $placed += $item.Name }
    } catch {
        foreach ($n in $placed) { Move-Item -LiteralPath (Join-Path $dir $n) -Destination $stage }
        foreach ($n in $saved) { Move-Item -LiteralPath (Join-Path $snap $n) -Destination $dir }
        throw
    }
    Remove-Item -LiteralPath $stage -Force

    if($Repair){Write-Host "Core files repaired. Previous files: $snap";return}
    Toast 'Server upgraded' "Minecraft $new"
    if ($kind -eq 'mods' -or $kind -eq 'plugins') {
        try { Update-InstalledJars $dir $kind $new $true }
        catch { Write-Host "  [!] Update check failed: $($_.Exception.Message)" -ForegroundColor Yellow }
    }
}

# ================================================================ NEW SERVERS
function New-McServer($loader) {
    Write-Host "`nFetching version list..." -ForegroundColor DarkGray
    $versions = @(Get-AvailableVersions $loader)
    if ($versions.Count -eq 0) { throw 'Cannot fetch version list.' }
    Write-Host ('Newest: ' + (($versions | Select-Object -First 15) -join ', ') + ' ...')
    if ($Bridge) {
        $picked=Menu 'Choose a Minecraft version' $versions
        if ($picked -lt 0) { return }
        $mc=$versions[$picked]
    } else { $mc = Ask 'Minecraft version (Enter=newest)' $versions[0] }
    if ($versions -notcontains $mc) { Write-Err "$mc not in $loader list."; return }
    $optimize=Request-Optimization $mc $loader
    $res = Get-UniqueServerDir "$loader-$mc"
    if (-not $res) { return }
    $name = $res.Name
    $dir  = $res.Dir
    $script:Java = Get-Java $mc
    if (-not $script:Java) { return }
    $s = Get-ServerSettings '4'
    if (-not $s) { return }
    New-Item -ItemType Directory -Force $dir | Out-Null
    New-Item -ItemType Directory -Force (Join-Path $dir $Config.ModsDir) | Out-Null
    Write-Host "`nInstalling $loader for $mc ..." -ForegroundColor Cyan
    try { $lv = Install-Loader $loader $mc $dir $null }
    catch { Write-Err "Install failed: $($_.Exception.Message)"; Remove-Item -Recurse -Force $dir -EA SilentlyContinue; return }
    if ($loader -eq 'fabric' -and (Ask 'Download Fabric API (needed by most mods)? (y/n)' 'y') -eq 'y') { Install-FabricApi $mc $dir }
    Complete-Server $dir $loader $mc $lv $s $null
    if ($optimize) { Enable-Optimization $dir $mc $loader }
    if ($loader -ne 'vanilla') {
        Write-Host "Put mods in: $dir\mods" -ForegroundColor Green
        if ((Ask 'Open mods folder? (y/n)' 'y') -eq 'y') { Start-Process (Join-Path $dir $Config.ModsDir) }
        Read-Host 'Add your mods, then press Enter to start'
        Remove-ClientMods $dir
    }
    Start-McServer $dir
}

function New-PluginServer {
    Write-Host "`nFetching Paper versions..." -ForegroundColor DarkGray
    $versions = @(Get-PaperVersions)
    if ($versions.Count -eq 0) { throw 'Cannot fetch Paper list.' }
    Write-Host ('Newest: ' + (($versions | Select-Object -First 15) -join ', ') + ' ...')
    if ($Bridge) {
        $picked=Menu 'Choose a Minecraft version' $versions
        if ($picked -lt 0) { return }
        $mc=$versions[$picked]
    } else { $mc = Ask 'Minecraft version (Enter=newest)' $versions[0] }
    if ($versions -notcontains $mc) { Write-Err "Paper has no $mc build."; return }
    $optimize=Request-Optimization $mc 'paper'
    $res = Get-UniqueServerDir "plugin-$mc"
    if (-not $res) { return }
    $dir = $res.Dir
    $script:Java = Get-Java $mc
    if (-not $script:Java) { return }
    $s = Get-ServerSettings '4'
    if (-not $s) { return }
    New-Item -ItemType Directory -Force $dir | Out-Null
    New-Item -ItemType Directory -Force (Join-Path $dir $Config.PluginsDir) | Out-Null
    Write-Host "`nInstalling Paper for $mc ..." -ForegroundColor Cyan
    try { $lv = Install-Loader 'paper' $mc $dir $null }
    catch { Write-Err "Install failed: $($_.Exception.Message)"; Remove-Item -Recurse -Force $dir -EA SilentlyContinue; return }
    Complete-Server $dir 'paper' $mc $lv $s $null
    if ($optimize) { Enable-Optimization $dir $mc 'paper' }
    $script:PackCandidates = @()
    Add-Plugins $dir $mc
    Apply-ResourcePack $dir
    Write-Host "Players only need Minecraft $mc - no mods. Plugins in $dir\plugins" -ForegroundColor Green
    Read-Host 'Press Enter to start'
    Start-McServer $dir
}

function New-DatapackServer {
    Write-Host "`nFetching version list..." -ForegroundColor DarkGray
    $versions = @(Get-AvailableVersions 'vanilla')
    if ($versions.Count -eq 0) { throw 'Cannot fetch versions.' }
    Write-Host ('Newest: ' + (($versions | Select-Object -First 15) -join ', ') + ' ...')
    if ($Bridge) {
        $picked=Menu 'Choose a Minecraft version' $versions
        if ($picked -lt 0) { return }
        $mc=$versions[$picked]
    } else { $mc = Ask 'Minecraft version (Enter=newest)' $versions[0] }
    if ($versions -notcontains $mc) { Write-Err "$mc not in list."; return }
    $optimize=Request-Optimization $mc 'vanilla'
    $res = Get-UniqueServerDir "datapack-$mc"
    if (-not $res) { return }
    $dir = $res.Dir
    $script:Java = Get-Java $mc
    if (-not $script:Java) { return }
    $s = Get-ServerSettings '4'
    if (-not $s) { return }
    New-Item -ItemType Directory -Force $dir | Out-Null
    New-Item -ItemType Directory -Force (Join-Path (Join-Path $dir 'world') 'datapacks') | Out-Null
    Write-Host "`nInstalling Vanilla for $mc ..." -ForegroundColor Cyan
    try { $lv = Install-Loader 'vanilla' $mc $dir $null }
    catch { Write-Err "Install failed: $($_.Exception.Message)"; Remove-Item -Recurse -Force $dir -EA SilentlyContinue; return }
    Complete-Server $dir 'vanilla' $mc $lv $s ([ordered]@{ kind = 'datapack' })
    if ($optimize) { Enable-Optimization $dir $mc 'vanilla' }
    $script:PackCandidates = @()
    Add-Datapacks $dir $mc
    Apply-ResourcePack $dir
    Write-Host "Data packs in: $dir\world\datapacks" -ForegroundColor Green
    Read-Host 'Press Enter to start'
    Start-McServer $dir
}

# ================================================================ SERVER MENU
function Get-ServerKind($cfg) {
    if ($cfg.loader -in @('fabric','forge','neoforge')) { return 'mods' }
    if ($cfg.loader -eq 'paper') { return 'plugins' }
    return 'vanilla'
}
function Set-ServerIcon($dir) {
    Write-Host ''
    Write-Host '  ╔═══════════════════════════════════════════════════════════╗' -ForegroundColor Cyan
    Write-Host '  ║  🖼️  SET SERVER ICON                                      ║' -ForegroundColor Cyan
    Write-Host '  ╚═══════════════════════════════════════════════════════════╝' -ForegroundColor Cyan
    Write-Host '  Format: PNG, JPG, BMP, GIF (auto-cropped to square, 64x64)' -ForegroundColor DarkGray
    Write-Host '  Players will see it in their Minecraft server list.' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '  ┌─────────────────────────────────────────────────────────────┐' -ForegroundColor Yellow
    Write-Host '  │  DRAG the image file into this terminal window             │' -ForegroundColor Yellow
    Write-Host '  │  (or paste the full path, e.g. C:\Users\You\icon.png)      │' -ForegroundColor Yellow
    Write-Host '  └─────────────────────────────────────────────────────────────┘' -ForegroundColor Yellow
    Write-Host ''
    Write-Host '  Path: ' -NoNewline -ForegroundColor White

    $userPath = Read-Host
    if ([string]::IsNullOrWhiteSpace($userPath)) {
        Write-Host '  Cancelled.' -ForegroundColor Yellow
        return
    }

    # Drag-drop usually quotes paths with spaces
    $userPath = $userPath.Trim().Trim('"').Trim("'")

    if (-not (Test-Path -LiteralPath $userPath -PathType Leaf)) {
        Write-Err "File not found: $userPath"
        return
    }

    $ext = [IO.Path]::GetExtension($userPath).ToLower()
    if ($ext -notin @('.png', '.jpg', '.jpeg', '.bmp', '.gif')) {
        Write-Err "Unsupported format '$ext'. Use PNG, JPG, or BMP."
        return
    }

    # Size warning
    $sizeMB = (Get-Item $userPath).Length / 1MB
    if ($sizeMB -gt 50) {
        Write-Host "  [!] Large image ($([math]::Round($sizeMB, 1)) MB) - processing may take a few seconds" -ForegroundColor Yellow
    }

    try {
        Add-Type -AssemblyName System.Drawing

        Write-Host '  Processing image...' -ForegroundColor Yellow

        $img = [System.Drawing.Image]::FromFile($userPath)
        try {
            # Center-crop to square
            $side = [math]::Min($img.Width, $img.Height)
            $srcX = [int](($img.Width - $side) / 2)
            $srcY = [int](($img.Height - $side) / 2)

            # Resize to 64x64
            $bmp = New-Object System.Drawing.Bitmap 64, 64
            try {
                $g = [System.Drawing.Graphics]::FromImage($bmp)
                try {
                    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                    $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality

                    $destRect = New-Object System.Drawing.Rectangle 0, 0, 64, 64
                    $srcRect = New-Object System.Drawing.Rectangle $srcX, $srcY, $side, $side
                    $g.DrawImage($img, $destRect, $srcRect, [System.Drawing.GraphicsUnit]::Pixel)
                } finally { $g.Dispose() }

                $destPath = Join-Path $dir 'server-icon.png'
                $bmp.Save($destPath, [System.Drawing.Imaging.ImageFormat]::Png)
            } finally { $bmp.Dispose() }
        } finally { $img.Dispose() }

        # Extract dominant color for terminal preview
        $color = Get-ImageDominantColor $userPath

        # Save path + color to server.json
        $kv = [ordered]@{ iconPath = $userPath }
        if ($color) {
            $kv['iconColor'] = "$($color.R),$($color.G),$($color.B)"
        }
        Update-ServerJson $dir $kv

        Write-Host '  ✓ Saved as server-icon.png (64x64)' -ForegroundColor Green
        if ($color) {
            $esc = [char]27
            Write-Host "  Dominant color: $esc[48;2;$($color.R);$($color.G);$($color.B)m    $esc[0m  RGB($($color.R), $($color.G), $($color.B))" -ForegroundColor Gray
        }
        Write-Host '  Restart the server for players to see it.' -ForegroundColor DarkGray
        Write-Host ''
        Toast 'Icon set' 'Server icon updated'
    }
    catch {
        Write-Err "Could not process image: $($_.Exception.Message)"
        Write-Host '  Tip: try a PNG file (JPG sometimes fails due to file locks)' -ForegroundColor DarkGray
    }
}

# Helper: extract dominant color for terminal display
function Get-ImageDominantColor($imagePath) {
    try {
        $img = [System.Drawing.Image]::FromFile($imagePath)
        try {
            $bmp = New-Object System.Drawing.Bitmap $img, 8, 8
            try {
                $r = 0; $g = 0; $b = 0; $count = 0
                for ($y = 0; $y -lt 8; $y++) {
                    for ($x = 0; $x -lt 8; $x++) {
                        $c = $bmp.GetPixel($x, $y)
                        if ($c.A -lt 50) { continue }  # skip transparent
                        $r += $c.R; $g += $c.G; $b += $c.B; $count++
                    }
                }
                if ($count -eq 0) { return $null }
                return [pscustomobject]@{
                    R = [int]($r / $count)
                    G = [int]($g / $count)
                    B = [int]($b / $count)
                }
            } finally { $bmp.Dispose() }
        } finally { $img.Dispose() }
    } catch { return $null }
}
function Show-ServerMenu($dir) {
    while ($true) {
        $jf = Join-Path $dir 'server.json'
        if (-not (Test-Path $jf)) { return }
        $cfg = Get-Content $jf -Raw | ConvertFrom-Json
        $kind = Get-ServerKind $cfg
        $banner = ''
        if ($cfg.lastCrashAt -and ((Get-Date) - [datetime]$cfg.lastCrashAt).TotalHours -lt 24) {
            $banner = "   [!] Last crash: $($cfg.lastCrashSummary)"
        }
        $items = @('Start server', 'Settings (difficulty, game mode, ...)', 'Edit configs (mod/plugin values)', 'Import files (drag or folder)')
        $acts  = @('start', 'settings', 'configs', 'import')
        if ($kind -eq 'mods')    { $items += 'Add mods (Modrinth / CurseForge)'; $acts += 'mods' }
        if ($kind -eq 'plugins') { $items += 'Add plugins (SpigotMC / Modrinth / Hangar / CF)'; $acts += 'plugins' }
        $items += 'Add data packs (Modrinth / CurseForge / VT / PMC)'; $acts += 'datapacks'
        $items += 'World backups (backup / restore / auto)'; $acts += 'backups'
        if ($kind -eq 'mods')    { $items += 'Installed mods (remove/update/restore)'; $acts += 'installed' }
        if ($kind -eq 'plugins') { $items += 'Installed plugins (remove/update)'; $acts += 'installed' }
        $items += 'Upgrade Minecraft version'; $acts += 'upgrade'
        $ar = if ([bool](Get-CfgFlag $cfg 'autoRestart' $true)) { 'ON' } else { 'OFF' }
        $items += "Auto-restart after crash: $ar (Enter=toggle)"; $acts += 'autorestart'
        $items += '🖼️  Set server icon (drag image)'; $acts += 'seticon'
        $items += 'Open server folder'; $acts += 'folder'
        $items += 'World Manager'; $acts += 'wm'
        $items += 'Server tools'; $acts += 'tools'
        $items += 'Delete this server'; $acts += 'delete'
        $items += '<< Back'; $acts += 'back'
        # Colored square from saved icon color
        $colorBlock = ''
        $iconColor = $cfg.PSObject.Properties['iconColor']
        if ($iconColor -and $iconColor.Value) {
            $rgb = "$($iconColor.Value)" -split ','
            if ($rgb.Count -eq 3) {
                $esc = [char]27
                $colorBlock = "$esc[48;2;$($rgb[0]);$($rgb[1]);$($rgb[2])m  $esc[0m "
            }
        }
        # D6: strip ANSI, cap length, re-emit color block prefix
        $plainTitle = "Server: $(Split-Path $dir -Leaf) [$($cfg.mc) - $($cfg.loader)]$banner"
        $maxLen = 100
        if ($plainTitle.Length -gt $maxLen) { $plainTitle = $plainTitle.Substring(0, $maxLen - 3) + '...' }
        $title = "${colorBlock}${plainTitle}"
        $c = Menu $title $items
        if ($c -lt 0) { return }
        try {
            switch ($acts[$c]) {
                'wm' { Open-WM $dir }
                'tools' { Open-ServerTools $dir }
                'start' { Start-McServer $dir }
                'settings'    { Edit-ServerSettings $dir }
                'configs'     { Edit-ServerConfigs $dir }
                'seticon'     { Set-ServerIcon $dir }
                'import'      { $script:PackCandidates = @(); Import-FromPath $dir $cfg }
                'mods'        { Add-Mods $dir $cfg.mc $cfg.loader }
                'plugins'     { $script:PackCandidates = @(); Add-Plugins $dir $cfg.mc; Apply-ResourcePack $dir }
                'datapacks'   { $script:PackCandidates = @(); Add-Datapacks $dir $cfg.mc; Apply-ResourcePack $dir }
                'backups'     { Show-BackupMenu $dir }
                'installed'   { Show-InstalledMenu $dir $kind }
                'upgrade'     { Upgrade-Server $dir }
                'autorestart' { Update-ServerJson $dir ([ordered]@{ autoRestart = (-not [bool](Get-CfgFlag $cfg 'autoRestart' $true)) }) }
                'folder'      { Start-Process $dir }
                'delete'      { if (Remove-WholeServer $dir) { return } }
                'back'        { return }
            }
        } catch { Write-Err $_.Exception.Message }
    }
}

. (Join-Path $PSScriptRoot 'Care.ps1')
if ($LibraryOnly) { return }
. (Join-Path $PSScriptRoot 'Studio.ps1')
Enter-Launcher
try{
    $file=Join-Path $Base 'appearance.json'
    if([IO.File]::Exists($file) -and (Get-Item -LiteralPath $file).Length -lt 4096){
        $savedLook=[IO.File]::ReadAllText($file)|ConvertFrom-Json
        if($savedLook -is [pscustomobject]){ $script:consoleLook=$savedLook }
    }
}catch{}
Set-ConsolePalette
function Set-ConsoleLanguage {
    $script:localizedLabels=@{}
    $index=[array]::IndexOf(@('en','fa','ru','zh','de','es','tr'),$script:consoleLook.lang)
    if($index -gt 0){
        $rows=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'locales.json'))|ConvertFrom-Json
        foreach($row in $rows){$script:localizedLabels[$row[0]]=$row[$index]}
    }
}
Set-ConsoleLanguage
Initialize-Log
Clear-StaleCache
Limit-Cache

# ================================================================ MAIN LOOP
try { [Console]::Title = 'Minecraft Java LAN Server Launcher' } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }

# Handle drag-drop from .bat
if ($DroppedPaths -and $DroppedPaths.Count -gt 0) {
    $existing = @(Get-ChildItem $ServersDir -Directory -EA SilentlyContinue | Where-Object { Test-Path (Join-Path $_.FullName 'server.json') })
    Write-Host "`nFiles dropped onto launcher:" -ForegroundColor Cyan
    $DroppedPaths | ForEach-Object { Write-Host "  $_" }
    if ($existing.Count -eq 0) { Write-Host '  No servers yet - create one first.' -ForegroundColor Yellow }
    else {
        $i = Menu 'Import into which server?' @($existing | ForEach-Object { $_.Name }) + @('<< Skip')
        if ($i -ge 0 -and $i -lt $existing.Count) {
            $cfgD = Get-Cfg $existing[$i].FullName
            $imported = 0
            foreach ($p in $DroppedPaths) {
                if (-not (Test-Path -LiteralPath $p)) { Write-Host "  Skipping (not found): $p" -ForegroundColor DarkGray; continue }
                if (Test-Path -LiteralPath $p -PathType Container) {
                    $folderItems = @(Import-ScanFolder $p $false)
                    foreach ($it in $folderItems) { if ($it.Kind -ne 'unknown' -and (Import-PlaceFile (Get-Item -LiteralPath $it.Path) $existing[$i].FullName $cfgD)) { $imported++ } }
                } elseif (Import-PlaceFile (Get-Item -LiteralPath $p) $existing[$i].FullName $cfgD) { $imported++ }
            }
            Toast 'Import done' "$imported file(s) added"
        }
    }
    $DroppedPaths = $null
}

$firstRun = $true
while ($true) {
    $existing = @(Get-ChildItem $ServersDir -Directory -EA SilentlyContinue | Where-Object { Test-Path (Join-Path $_.FullName 'server.json') })
    if ($firstRun) { try { [Console]::Clear() } catch { if (Get-Command Write-Log -EA SilentlyContinue) { Write-Log WARN "$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" } else { Write-Warning $_.Exception.Message } }; Show-Title $existing.Count; $firstRun = $false }
    else { Write-Host ("`n  ◆  McLanServer   /   "+(Local-Label 'My servers')+"  $($existing.Count)") -ForegroundColor $script:terminalAccent }

    Limit-Cache
    $choice=Menu 'Main Menu' @('Create New Server','Play Existing Server','Open Servers Folder','Cache management','Quit Game','Preferences','Appearance')
    if ($choice -lt 0) { exit }
    try {
        switch ($choice) {
            0 {
                $loaders = @('vanilla','fabric','forge','neoforge','modpack','plugin','datapack')
                $labels = @('Vanilla (no mods)', 'Fabric', 'Forge', 'NeoForge', 'Modpack (Modrinth / CurseForge / link)',
                           'Plugin (Paper server - SpigotMC / Modrinth / Hangar / CF)',
                           'Data Pack (Vanilla - Modrinth / CF / Vanilla Tweaks / PMC)')
                $li = Menu 'Choose a mod loader' $labels
                if ($li -lt 0) { break }
                switch ($loaders[$li]) {
                    'modpack'  { New-ModpackServer }
                    'plugin'   { New-PluginServer }
                    'datapack' { New-DatapackServer }
                    default    { New-McServer $loaders[$li] }
                }
            }
            1 {
                if ($existing.Count -eq 0) { Write-Host '  No servers yet.' -ForegroundColor Yellow; break }
                $i = Menu 'Select a server' ($existing | ForEach-Object { $_.Name })
                if ($i -lt 0) { break }
                Show-ServerMenu $existing[$i].FullName
            }
            2 { Start-Process $ServersDir }
            3 { Show-CacheMenu }
            4 { exit }
            5 { Open-Preferences }
            6 { Edit-ConsoleLook }
        }
    } catch { Write-Err $_.Exception.Message }
}
