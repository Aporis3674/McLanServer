#requires -Version 5.1
param([switch]$NoBrowser,[switch]$Chrome,[switch]$DesktopHost)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'start-MinecraftServer.ps1') -LibraryOnly
# Windows desktop sessions survive loss of the GUI. Only the same user can
# decrypt the rendezvous file. The launcher lock still serializes all writers.
$sessionFile=$null
if($DesktopHost -and $env:OS -eq 'Windows_NT'){
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $key=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Base.ToUpperInvariant()))) }
    finally { $sha.Dispose() }
    $sessions=Join-Path $env:LOCALAPPDATA 'McLanServer\Sessions'
    [void][IO.Directory]::CreateDirectory($sessions)
    $sessionFile=Join-Path $sessions "$key.session"
}
function Resume-Desktop {
    if(!$sessionFile -or ![IO.File]::Exists($sessionFile)){return}
    $protected=ConvertTo-SecureString -String ([IO.File]::ReadAllText($sessionFile))
    $record=[Net.NetworkCredential]::new('desktop',$protected).Password | ConvertFrom-Json
    $owner=Get-Process -Id ([int]$record.process) -ErrorAction Stop
    if([math]::Abs($owner.StartTime.ToUniversalTime().Ticks - [long]$record.start) -gt [TimeSpan]::TicksPerMillisecond*100 -or $owner.ProcessName -notin 'pwsh','powershell'){return}
    if($record.url -cnotmatch '^(http://127\.0\.0\.1:[0-9]{1,5})/#[a-f0-9]{64}$'){return}
    $probe=[Net.HttpWebRequest]::Create("$($Matches[1])/desktop-check")
    $probe.Proxy=$null;$probe.AllowAutoRedirect=$false;$probe.Timeout=3000;$probe.ReadWriteTimeout=3000
    $reply=$probe.GetResponse()
    try {
        if($reply.ContentLength -ne 32 -or $record.proof -cnotmatch '^[a-f0-9]{32}$'){return}
        $reader=[IO.StreamReader]::new($reply.GetResponseStream())
        if($reader.ReadToEnd() -cne $record.proof -or $owner.HasExited){return}
    } finally { $reply.Dispose() }
    Write-Host $record.url
    $owner.WaitForExit()
    exit 0
}
try { Enter-Launcher } catch {
    if(!$sessionFile){throw}
    $locked=$_
    for($attempt=0;$attempt -lt 4;$attempt++){
        try { Resume-Desktop } catch { }
        Start-Sleep -Milliseconds 400
        try { Enter-Launcher; break } catch { }
    }
    if(!$script:launcherHandle){throw $locked}
}
$desktopProof=[guid]::NewGuid().ToString('N')

Initialize-Log
Clear-StaleCache
Limit-Cache
$utf=[Text.UTF8Encoding]::new($false)
$listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
$listener.Start()
$origin="http://127.0.0.1:$($listener.LocalEndpoint.Port)"
$secret=[guid]::NewGuid().ToString('N')+[guid]::NewGuid().ToString('N')
$html=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'dashboard.html'))
$html=$html.Replace('__LOCALIZATION__',[Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $PSScriptRoot 'locales.json'))))
$prefsPath=Join-Path $Base 'appearance.json'
$prefs=''
try{if([IO.File]::Exists($prefsPath) -and (Get-Item $prefsPath).Length -lt 4096){$prefs=[Convert]::ToBase64String([IO.File]::ReadAllBytes($prefsPath))}}catch{}
$html=$html.Replace('__PREFS__',$prefs)
$ui=[hashtable]::Synchronized(@{busy=$false;lines=@()})
$roles=@{}
$worker=$null;$run=$null;$closing=$false
$lastRequest=Get-Date
$cache=@{}
function Read-LiveFile($path,$kind){
    try{
        $info=[IO.FileInfo]::new($path)
        if(!$info.Exists -or ($info.Attributes -band [IO.FileAttributes]::ReparsePoint)){return}
        $stamp="$($ui.instance)|$path|$($info.LastWriteTimeUtc.Ticks)|$($info.Length)"
        if($cache[$kind].stamp -ne $stamp){
            if($kind -eq 'log'){
                $stream=[IO.File]::Open($path,'Open','Read',([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
                try{
                    $stream.Position=[Math]::Max([long]0,$stream.Length-131072)
                    $reader=[IO.StreamReader]::new($stream)
                    if($stream.Position){[void]$reader.ReadLine()}
                    $v=@(($reader.ReadToEnd().TrimEnd() -split '\r?\n') | Select-Object -Last 55)
                }finally{$stream.Dispose()}
            }elseif($info.Length -lt 256KB){$v=[IO.File]::ReadAllText($path)|ConvertFrom-Json}else{return}
            $cache[$kind]=@{stamp=$stamp;value=$v}
        }
        return $cache[$kind].value
    }catch{return}
}
# Resolve older tracked packs without blocking the dashboard request loop.
$script:packImages=@{}
$script:imageJob=$null
function Get-PackImage($cfg){
    if($cfg.packIcon){return [string]$cfg.packIcon}
    $id=[string]$cfg.packProject
    $source=[string]$cfg.packSource
    if(!$cfg.pack -or $id -cnotmatch '^[A-Za-z0-9]{1,32}$' -or $source -notin 'modrinth','curseforge'){return ''}
    $key="$source/$id"
    if($script:packImages.ContainsKey($key)){return $script:packImages[$key]}
    if(!$script:imageJob){
        $script:packImages[$key]=''
        $script:imageJob=[powershell]::Create()
        $script:imageKey=$key
        [void]$script:imageJob.AddScript({
            param($root,$src,$project)
            $ErrorActionPreference='Stop'
            . (Join-Path $root 'start-MinecraftServer.ps1') -LibraryOnly
            if($src -eq 'modrinth'){return (Get-Json "$MR/project/$project").icon_url}
            if($project -match '^\d+$'){
                $script:CfKey=Read-CfKeyFile
                if($script:CfKey){
                    $logo=(Cf-Get "/mods/$project").data.logo
                    if($logo.thumbnailUrl){return $logo.thumbnailUrl}
                    return $logo.url
                }
            }
        }).AddArgument($PSScriptRoot).AddArgument($source).AddArgument($id)
        $script:imageRun=$script:imageJob.BeginInvoke()
    }
    return ''
}
function Finish-PackImage {
    if($script:imageJob -and $script:imageRun.IsCompleted){
        try {
            $result=$script:imageJob.EndInvoke($script:imageRun)
            if($result.Count){$script:packImages[$script:imageKey]=[string]$result[-1]}
        }catch{Write-Verbose 'Pack image unavailable'}
        finally{$script:imageJob.Dispose();$script:imageJob=$null;$script:nextScan=Get-Date}
    }
}
function Read-ServerImage($path){
    $file=Join-Path $path 'server-icon.png'
    if([IO.File]::Exists($file)){
        $item=Get-Item -LiteralPath $file
        if($item.Length -le 32KB -and !($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
            $data=[Convert]::ToBase64String([IO.File]::ReadAllBytes($file))
            if($data.StartsWith('iVBORw0KGgo')){return "data:image/png;base64,$data"}
        }
    }
    return ''
}

function Read-Library {
    foreach ($item in Get-ChildItem -LiteralPath $ServersDir -Directory -EA SilentlyContinue) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint -or $item.Name.StartsWith('.')) {continue}
        $path=$item.FullName
        $meta=Join-Path $path 'server.json'
        if (!(Test-Path -LiteralPath $meta)) {continue}
        try {
            $s=Get-Content -LiteralPath $meta -Encoding UTF8 -Raw|ConvertFrom-Json
            $type=Get-ServerKind $s
            $folder=if ($type -eq 'plugins') {'plugins'} else {'mods'}
            $backups=@(Get-ChildItem -LiteralPath (Join-Path $path 'backups') -Filter '*.zip' -File -EA SilentlyContinue|Sort-Object LastWriteTime -Descending)
            $props=Join-Path $path 'server.properties'
            [pscustomobject]@{
                customIcon=[string]$s.customIcon;packIcon=(Get-PackImage $s);localIcon=(Read-ServerImage $path)
                disabled=[bool]$s.packDisabled;pack=[string]$s.pack;release=[string]$s.packLabel;name=$item.Name;loader=[string]$s.loader;mc=[string]$s.mc;ram=[int]$s.ramGB
                port=[string](Get-Prop $props 'server-port' '25565')
                players=[string](Get-Prop $props 'max-players' '20')
                mods=@(Get-ChildItem -LiteralPath (Join-Path $path $folder) -Filter '*.jar' -File -EA SilentlyContinue).Count
                backups=$backups.Count;latest=if ($backups.Count) {$backups[0].LastWriteTime.ToString('yyyy-MM-dd HH:mm')} else {''}
                kind=$type;auto=[bool](Get-CfgFlag $s autoBackup $true)
            }
        } catch { Write-Warning "Cannot read $meta" }
    }
}
function Finish-JobIfReady {
    if ($script:run -and $script:run.IsCompleted) {
        try {
            [void]$script:worker.EndInvoke($script:run)
            if ($script:worker.Streams.Error.Count -and !$ui.issue) { $ui.issue=[string]$script:worker.Streams.Error[-1] }
        } catch { $ui.issue=$_.Exception.Message }
        $script:worker.Dispose(); $script:worker=$null; $script:run=$null
        $ui.busy=$false; $ui.running=$false; $ui.prompt=$null
        $script:nextScan=Get-Date
        if($script:restartServer){
            $name=$script:restartServer;$script:restartServer=$null
            if(!$ui.issue -and ($script:servers | Where-Object {$_.name -ceq $name})){
                [void](Handle-Request ([pscustomobject]@{op='begin';action='play';name=$name;loader=''}) 'Owner')
            }
        }
    }
}
function Handle-Request($req,$role) {
    if($req.op -isnot [string]){throw 'Invalid operation'}
    if($role -ne 'Owner' -and $req.op -notin 'state','refresh','command'){throw 'Owner permission required.'}
    Finish-JobIfReady
    Finish-PackImage
    if ((Get-Date) -ge $script:nextScan -or $req.op -eq 'refresh') {
        $script:servers=@(Read-Library)
        $script:nextScan=(Get-Date).AddSeconds(6)
    }
    switch ($req.op) {
        'appearance' {
            if($req.lang -notin 'en','fa','ru','zh','de','es','tr' -or $req.theme -notin 'Grove','Dusk','Ocean','Ember','Spruce','Midnight','Berry','Graphite' -or $req.accent -notmatch '^#[a-fA-F0-9]{6}$' -or $req.zoom -notin '90','100','110','120' -or $req.density -notin 'normal','compact' -or $req.motion -notin 'on','reduced','off' -or ($req.scene -and $req.scene -notin 'sunset','daylight','night') -or $req.shape -notin '4','12','22'){throw 'Invalid appearance'}
            if(!$req.scene){$req|Add-Member -NotePropertyName scene -NotePropertyValue 'sunset' -Force}
            $json=($req|Select-Object lang,theme,accent,zoom,density,motion,shape,scene|ConvertTo-Json -Compress)
            Save-AtomicText $prefsPath $json
            $script:html=$script:html -replace "const savedUI='[A-Za-z0-9+/=]*'",("const savedUI='"+[Convert]::ToBase64String($utf.GetBytes($json))+"'")
            return @{saved=$true}
        }
        'serverIcon' {
            if($ui.busy){throw 'Finish the current task first.'}
            if($req.name -isnot [string] -or $req.icon -isnot [string]){throw 'Invalid icon'}
            $known=$script:servers | Where-Object {$_.name -ceq $req.name} | Select-Object -First 1
            if(!$known){throw 'Server not found.'}
            $dir=Join-Path $ServersDir $known.name
            foreach($item in @($dir,(Join-Path $dir 'server.json'))){
                if((Get-Item -LiteralPath $item).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Invalid server path'}
            }
            if($req.icon -cnotin '','fabric','forge','neoforge','paper','vanilla','datapack','modpack','chest','flame','anvil'){
                if($req.icon.Length -gt 32000 -or $req.icon -cnotmatch '^data:image/png;base64,iVBORw0KGgo[A-Za-z0-9+/=]+$'){throw 'Invalid icon'}
                $bytes=[Convert]::FromBase64String($req.icon.Substring(22))
                if([BitConverter]::ToString($bytes,12,12) -ne '49-48-44-52-00-00-00-40-00-00-00-40'){throw 'Invalid icon size'}
            }
            Update-ServerJson $dir @{customIcon=$req.icon}
            $script:servers=@(Read-Library)
        }
        'begin' {
            if($req.action -isnot [string]){throw 'Invalid task'}
            if ($ui.busy) {throw 'Finish the current task first.'}
            $target=$null
            if ($req.action -notin 'new','cache','preferences','library','packupdates','importserver') {
                $known=$script:servers | Where-Object { $_.name -ceq $req.name } |Select-Object -First 1
                if (!$known) {throw 'Server not found.'}
                $target=Join-Path $ServersDir $known.name
            }
            $ui.Clear()
            $ui.lines=@();$ui.busy=$true;$ui.action=$req.action;$ui.current=$req.name
            $script:worker=[PowerShell]::Create()
            [void]$script:worker.AddCommand((Join-Path $PSScriptRoot 'Actions.ps1')).AddArgument($ui).AddArgument($req.action).AddArgument($target).AddArgument($req.loader)
            $script:run=$script:worker.BeginInvoke()
        }
        'answer' {
            if (!$ui.prompt -or $ui.prompt.id -ne $req.id -or $null -ne $ui.answer) {throw 'That prompt has closed.'}
            if ($req.cancel) { $ui.cancel=$true }
            $ui.answer=$req.value
        }
        'pause' { if ($null -ne $ui.progress) { $ui.pause=!$ui.pause } }
        'cancel' {
            if(!$ui.busy -or $null -eq $ui.progress){throw 'No active download.'}
            $ui.pause=$false;$ui.cancel=$true
        }
        'restart' {
            if(!$ui.running -or $ui.stop -or $req.instance -cne $ui.instance){throw 'Server stopped or changed.'}
            $script:restartServer=[string]$ui.current;$ui.stop=$true
        }
        'invite' {
            if($req.level -isnot [string] -or $req.level -notin 'Admin','Moderator'){throw 'Invalid role'}
            $ticket=[guid]::NewGuid().ToString('N')+[guid]::NewGuid().ToString('N')
            $roles[$req.level]=$ticket
            return @{invite="$origin/#$ticket"}
        }
        'revoke' {$roles.Clear()}
        'livecopy' {
            if(!$ui.running -or $ui.instance -cne $req.instance){throw 'Server changed'}
            $ui.copyNow=$true
        }
        'later' {
            if(!$ui.running -or $ui.instance -cne $req.instance){throw 'Server changed'}
            if($req.line -isnot [string] -or $req.line -match '[\x00-\x1f\x7f\u0085\u2028\u2029]' -or !$req.line.Trim() -or $req.line.Length -gt 1024){throw 'Invalid command.'}
            if([int]$req.seconds -lt 1 -or [int]$req.seconds -gt 86400){throw 'Use 1 to 86400 seconds.'}
            $ui.later=@{command=$req.line;at=(Get-Date).AddSeconds([int]$req.seconds)}
        }
        'unschedule' {$ui.later=$null}
        'command' {
            if (!$ui.running -or $ui.stop -or !$ui.instance -or $req.instance -cne $ui.instance) {throw 'Server stopped or changed. Reopen the console.'}
            $queue=$ui.commands
            if ($queue.Count -gt 24) {throw 'Console busy. Wait before sending more commands.'}
            $batch=@($req.commands)
            if (!$batch.Count -or $batch.Count -gt 6) {throw 'Invalid command count.'}
            foreach ($line in $batch) {
                if($role -ne 'Owner'){
                    $allow='^(list|say [a-zA-Z0-9 ,.!?_:-]{1,140}|time query daytime|weather (clear|rain|thunder)|time set (day|night|noon|midnight))$'
                    $elevated='^(whitelist (list|add [a-zA-Z0-9_]{1,16}|remove [a-zA-Z0-9_]{1,16})|gamemode (survival|creative|adventure|spectator) [a-zA-Z0-9_]{1,16}|tp [a-zA-Z0-9_]{1,16} [a-zA-Z0-9_]{1,16}|landesk (view|hp|food|xp) [a-zA-Z0-9_]{1,16}( [0-9]{1,5})?)$'
                    if($line -cnotmatch $allow -and ($role -ne 'Admin' -or $line -cnotmatch $elevated)){throw 'Command blocked by role.'}
                }
                if ($line -isnot [string] -or $line.Length -gt 1024 -or $line -match '[\x00-\x1f\x7f\u0085\u2028\u2029]' -or !$line.Trim()) {throw 'Use one line per command, up to 1024 characters.'}
            }
            if ($ui.instance -cne $req.instance) {throw 'Server changed.'}
            foreach ($line in $batch) { $queue.Enqueue($line) }
        }
        'tickProbe' {
            if (!$ui.running -or $ui.stop -or !$ui.instance -or $req.instance -cne $ui.instance) {throw 'Server stopped or changed. Reopen the console.'}
            $ui.tickProbe=!$ui.tickProbe
        }
        'stop' {
            if(!$ui.running -or $ui.stop -or !$ui.instance -or $req.instance -cne $ui.instance){throw 'Server stopped or changed.'}
            $ui.stop=$true
        }
        'quit' { if ($ui.busy) {throw 'Finish the active task before closing.'}; $script:closing=$true }
        'refresh' {}
        'state' {}
        default {throw 'Unsupported request.'}
    }
    $snapshot=@{}
    foreach ($key in 'busy','running','instance','prompt','art','action','current','lines','issue','progress','stop','backupNote','address','tickProbe','pause','cancel') { $snapshot[$key]=$ui[$key] }
    $m=$ui.telemetry
    if ($snapshot.running -and $m -and [math]::Abs([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()-[long]$m.at) -lt 6000) {
        foreach ($key in 'javaPid','ram','cpu','lagMs','lagTicks','estimatedTps','at') { $snapshot[$key]=$m[$key] }
    }
    if ($null -ne $ui.answer -or ($req.op -eq 'answer' -and $snapshot.prompt.id -eq $req.id)) { $snapshot.prompt=$null }
    if ($ui.running -and $ui.current) {
        $latest=Join-Path (Join-Path $ServersDir $ui.current) 'logs/latest.log'
        $snapshot.console=@(Read-LiveFile $latest log)
        $directory=Join-Path $ServersDir $ui.current
        $panel=Join-Path $directory 'plugins/LanDesk/panel.json'
        try{
            if((Test-Path -LiteralPath $panel) -and (Get-Item -LiteralPath $panel).Length -lt 256KB){
                $detail=Read-LiveFile $panel panel
                if([long]$detail.at -ge $ui.startedAt -and [Math]::Abs([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()-[long]$detail.at) -lt 12000){$snapshot.detail=$detail}
            }
            $sample=Join-Path $directory 'landesk-samples.txt'
            if((Test-Path -LiteralPath $sample) -and (Get-Item -LiteralPath $sample).LastWriteTime -gt (Get-Date).AddSeconds(-20)){$snapshot.sample=@(Get-Content -LiteralPath $sample -Encoding UTF8 -TotalCount 8)}
            $snapshot.disk=[math]::Round([IO.DriveInfo]::new([IO.Path]::GetPathRoot($directory)).AvailableFreeSpace/1GB,2)
            if($ui.later){$snapshot.timer=$ui.later.command+' @ '+$ui.later.at.ToString('HH:mm:ss')}
        }catch{}
    }
    if($role -ne 'Owner'){
        $snapshot.prompt=$null;$snapshot.lines=@();$snapshot.issue=$null;$snapshot.timer=$null
        $snapshot.console=@($snapshot.console | Where-Object {$_ -match '\bINFO\]: (There are |<\w+> )'})
        if($role -ne 'Admin'){$snapshot.detail=$null}
        return @{servers=@();task=$snapshot;role=$role}
    }
    return @{servers=$script:servers;task=$snapshot;quit=$script:closing;role=$role}
}
function Respond($net,$code,$mime,$text) {
    $payload=$utf.GetBytes([string]$text)
    $headers=@("HTTP/1.1 $code","Content-Type: $mime; charset=utf-8","Content-Length: $($payload.Length)",'Connection: close','Cache-Control: no-store','X-Content-Type-Options: nosniff','Referrer-Policy: no-referrer',"Content-Security-Policy: default-src 'self'; connect-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; font-src 'self' data:; img-src 'self' data: https://cdn.modrinth.com https://cdn-raw.modrinth.com https://api.spiget.org https://www.spigotmc.org https://hangarcdn.papermc.io https://hangar.papermc.io https://*.forgecdn.net https://mc-heads.net https://*.mc-heads.net; frame-ancestors 'none'; form-action 'none'; base-uri 'none'",'','')
    $prefix=[Text.Encoding]::ASCII.GetBytes(($headers -join [Environment]::NewLine).Replace([Environment]::NewLine,([string][char]13+[char]10)))
    $net.Write($prefix,0,$prefix.Length); $net.Write($payload,0,$payload.Length)
}
function Serve-Client($client) {
    $client.ReceiveTimeout=1600;$client.SendTimeout=4000
    $net=$client.GetStream()
    $reader=[IO.StreamReader]::new($net,[Text.Encoding]::ASCII,$false,4096,$true)
    try {
        $first=$reader.ReadLine()
        $headers=@{}
        for ($i=0;$i -lt 64;$i++) {
            $line=$reader.ReadLine()
            if (!$line) {break}
            $kv=$line.Split(@([char]':'),2)
            if ($kv.Count -eq 2) { $headers[$kv[0]]=$kv[1].Trim() }
        }
        if ("http://$($headers.Host)" -ne $origin) { Respond $net '403 Forbidden' text/plain 'Denied';return }
        if ($sessionFile -and $first -eq 'GET /desktop-check HTTP/1.1') {
            Respond $net '200 OK' text/plain $desktopProof
            $script:lastRequest=Get-Date
            return
        }
        if ($first -eq 'GET / HTTP/1.1') {Respond $net '200 OK' text/html $html;return}
        $role=$null
        $token=$headers['X-Session']
        if($token -ceq $secret){$role='Owner'}elseif($token){foreach($level in $roles.Keys){if($roles[$level] -ceq $token){$role=$level}}}
        if ($first -ne 'POST /local HTTP/1.1' -or $headers.Origin -ne $origin -or !$role) { Respond $net '403 Forbidden' text/plain 'Denied';return }
        $count=[int]$headers['Content-Length']
        if ($count -lt 1 -or $count -gt 524288) {throw 'Bad request length'}
        $chars=[char[]]::new($count)
        if ($reader.ReadBlock($chars,0,$count) -ne $count) {throw 'Incomplete request'}
        $req=[uri]::UnescapeDataString((-join $chars))|ConvertFrom-Json
        $script:lastRequest=Get-Date
        try { $response=Handle-Request $req $role } catch { $response=@{error=$_.Exception.Message} }
        Respond $net '200 OK' application/json (ConvertTo-Json -InputObject $response -Compress -Depth 9)
    } finally { $reader.Dispose() }
}
$nextScan=Get-Date
$pending=@()
try {
    $url="$origin/#$secret"
    Write-Host "McLanServer 2.4.1 | Keep this window open. Use Exit in the dashboard."
    if($sessionFile){
        $record=@{process=$PID;start=(Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks.ToString();url=$url;proof=$desktopProof} | ConvertTo-Json -Compress
        $encrypted=ConvertFrom-SecureString (ConvertTo-SecureString $record -AsPlainText -Force)
        [IO.File]::WriteAllText($sessionFile,$encrypted)
    }
    Write-Host $url
    if($Chrome){
        $paths=@("$env:ProgramFiles\Google\Chrome\Application\chrome.exe","${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe","$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe")
        foreach($key in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths\chrome.exe','HKLM:\Software\Microsoft\Windows\CurrentVersion\App Paths\chrome.exe'){
            if(Test-Path $key){$paths+=(Get-Item $key).GetValue('')}
        }
        $app=$paths|Where-Object {$_ -and (Test-Path -LiteralPath $_ -PathType Leaf)}|Select-Object -First 1
        if(!$app){throw 'Chrome was not found. Use Console.bat or McLanServer.exe.'}
        Start-Process -FilePath $app -ArgumentList @('--new-window',$url)
    }elseif(!$NoBrowser){Start-Process $url}
    while (!$closing) {
        Finish-JobIfReady
        if (!$ui.busy -and ((Get-Date)-$lastRequest).TotalMinutes -gt 5) {
            # A suspended WebView sends no polls. Check the per-installation
            # desktop handle without keeping it alive between checks.
            if(!$DesktopHost -or !$env:MCLAN_DESKTOP_SIGNAL){break}
            try {
                $activeHost=[Threading.EventWaitHandle]::OpenExisting($env:MCLAN_DESKTOP_SIGNAL)
                $activeHost.Dispose()
                $lastRequest=Get-Date
            } catch { break }
        }
        while ($listener.Pending() -and $pending.Count -lt 12) { $pending+=@{c=$listener.AcceptTcpClient();at=Get-Date} }
        $remaining=@()
        foreach ($p in $pending) {
            try {
                if ($p.c.Available) { Serve-Client $p.c }
                elseif (((Get-Date)-$p.at).TotalSeconds -lt 3) { $remaining+=$p;continue }
            } catch { Write-Verbose $_ }
            $p.c.Close()
        }
        $pending=$remaining
        if($pending.Count -or $ui.busy){Start-Sleep -Milliseconds 30}else{Start-Sleep -Milliseconds 100}
    }
} finally {
    if($sessionFile){try{[IO.File]::Delete($sessionFile)}catch{}}
    if($script:imageJob){$script:imageJob.Dispose()}; $listener.Stop(); foreach ($p in $pending) { $p.c.Close() } }
