# Controls read-aloud for Orca bots.
#   voicectl.ps1 <bot> on|off|toggle|status|test [text]
#   voicectl.ps1 <bot> voice <speaker> [style]     (or a style id number)
#   voicectl.ps1 <bot> speed <0.5-2.0> | pause <0-2.0> | silence <seconds> | length <50-1000>
#   voicectl.ps1 <bot> auto on|off     (also read turns Orca started on its own)
#   voicectl.ps1 status | voices [filter] | stop
#   voicectl.ps1 reading list | reading add <word> <reading> | reading remove <word>
# -Announce speaks the result (used by the desktop toggle shortcut).
param(
    [Parameter(Position = 0)][string]$Bot,
    [Parameter(Position = 1)][string]$Command,
    [Parameter(Position = 2, ValueFromRemainingArguments = $true)][string[]]$Rest,
    [switch]$Announce
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
. (Join-Path $PSScriptRoot 'common.ps1')

function Out-Result([string]$msg) {
    Write-Output $msg
    if ($Announce) { Invoke-SapiSpeak $msg }
}
function Fail([string]$msg) { Write-Output "エラー: $msg"; exit 1 }

function Format-Settings([string]$name, $s) {
    $state = if ($s.enabled) { 'オン' } else { 'オフ' }
    $len = if ($s.maxChars) { $s.maxChars } else { 300 }
    $auto = if ($s.autoTurns -eq $true) { '読む' } else { '読まない' }
    "{0}: {1} / 声 {2}（id {3}）/ 速さ {4} / 文の間 {5} / 無音 {6}秒 / 最大 {7}文字 / 自動のターン {8}" -f $name, $state, $s.voice, $s.speaker, $s.speed, $s.pause, $s.pre, $len, $auto
}

$SupportedAgents = @('claude', 'antigravity')

# Antigravity: the bot-voice plugin carries one global Stop hook (it finds the bot by folder) and the skill.
function Install-AgyPlugin {
    $listed = (& agy plugin list 2>&1) -join "`n"
    if ($listed -match 'bot-voice') { return }
    $out = (& agy plugin install (Build-AgyPlugin) 2>&1) -join "`n"
    if ($LASTEXITCODE -ne 0) { Fail "Antigravity のプラグインを入れられませんでした: $out" }
}

function Install-Hook($botInfo) {
    if ($botInfo.Agent -eq 'antigravity') { Install-AgyPlugin } else { Install-ClaudeHook $botInfo }
}

# Claude: adds this bot's Stop hook to its .claude/settings.json, replacing any older read-aloud hook.
function Install-ClaudeHook($botInfo) {
    $dir = Join-Path $botInfo.Home '.claude'
    New-Item -ItemType Directory -Force $dir | Out-Null
    $path = Join-Path $dir 'settings.json'
    $settings = if (Test-Path $path) { Read-Utf8 $path | ConvertFrom-Json } else { [pscustomobject]@{} }
    if (-not $settings.hooks) { $settings | Add-Member -NotePropertyName hooks -NotePropertyValue ([pscustomobject]@{}) -Force }
    $groups = @()
    foreach ($g in @($settings.hooks.Stop)) {
        if (-not $g) { continue }
        $kept = @($g.hooks | Where-Object { ((@($_.command) + @($_.args)) -join ' ') -notmatch 'speak-reply\.ps1' })
        if ($kept.Count -gt 0) { $g.hooks = $kept; $groups += $g }
    }
    $groups += [pscustomobject]@{ hooks = @([pscustomobject]@{
        type    = 'command'
        command = 'powershell.exe'
        args    = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $VoiceRoot 'speak-reply.ps1'), '-Bot', $botInfo.Name)
        timeout = 30
        async   = $true
    }) }
    $settings.hooks | Add-Member -NotePropertyName Stop -NotePropertyValue $groups -Force
    Write-Utf8 $path ($settings | ConvertTo-Json -Depth 20)
}

function Resolve-Voice([string[]]$words) {
    if (-not (Start-Engine)) { Fail 'VOICEVOX のエンジンを起動できませんでした。' }
    $speakers = Get-Speakers
    if ($words.Count -eq 1 -and $words[0] -match '^\d+$') {
        foreach ($sp in $speakers) { foreach ($st in $sp.styles) { if ($st.id -eq [int]$words[0]) { return @($st.id, "$($sp.name) $($st.name)") } } }
        Fail "id $($words[0]) の声は見つかりません。"
    }
    $name = $words[0]; $style = ($words | Select-Object -Skip 1) -join ' '
    $sp = @($speakers | Where-Object { $_.name -eq $name })
    if ($sp.Count -eq 0) { $sp = @($speakers | Where-Object { $_.name -like "*$name*" }) }
    if ($sp.Count -eq 0) { Fail "「$name」という声は見つかりません。voices で一覧を見られます。" }
    if ($sp.Count -gt 1) { Fail ("「$name」に当てはまる声が複数あります: " + (($sp | ForEach-Object { $_.name }) -join '、')) }
    $sp = $sp[0]
    $st = if ($style) { @($sp.styles | Where-Object { $_.name -eq $style -or $_.name -like "*$style*" })[0] } else { $sp.styles[0] }
    if (-not $st) { Fail ("$($sp.name) に「$style」というスタイルはありません。あるのは: " + (($sp.styles | ForEach-Object { $_.name }) -join '、')) }
    return @($st.id, "$($sp.name) $($st.name)")
}

# Edits the word -> reading table shared by all bots.
function Invoke-ReadingCommand([string]$action, [string[]]$words) {
    $cfg = Read-VoiceConfig
    if (-not $cfg.readings) { $cfg | Add-Member -NotePropertyName readings -NotePropertyValue ([pscustomobject]@{}) -Force }
    switch ($action) {
        { $_ -in @('', 'list') } {
            $entries = @($cfg.readings.PSObject.Properties)
            if ($entries.Count -eq 0) { Write-Output '読み方の表は空です。' }
            foreach ($p in $entries) { Write-Output "$($p.Name) → $($p.Value)" }
        }
        'add' {
            if ($words.Count -lt 2 -or -not "$($words[0])".Trim()) { Fail '語と読みを指定してください（例: reading add my-bot マイボット）。' }
            $word = $words[0]; $yomi = ($words | Select-Object -Skip 1) -join ' '
            $cfg.readings | Add-Member -NotePropertyName $word -NotePropertyValue $yomi -Force
            Save-VoiceConfig $cfg; Out-Result "「$word」を「$yomi」と読むようにしました。"
        }
        'remove' {
            $word = "$($words -join ' ')"
            if (-not $word) { Fail '消す語を指定してください（例: reading remove my-bot）。' }
            if (-not $cfg.readings.PSObject.Properties[$word]) { Fail "「$word」は読み方の表にありません。" }
            $cfg.readings.PSObject.Properties.Remove($word)
            Save-VoiceConfig $cfg; Out-Result "「$word」を読み方の表から消しました。"
        }
        default { Fail "「$action」は分かりません。reading list / add / remove のどれかです。" }
    }
}

# Global commands (no bot name).
switch ($Bot) {
    '' { $Bot = 'status' }
}
if ($Bot -in @('status', 'voices', 'stop', 'reading')) {
    $filter = if ($Command) { ((@($Command) + $Rest) -join ' ').Trim() } else { '' }
    switch ($Bot) {
        'status' {
            $cfg = Read-VoiceConfig
            foreach ($b in Get-AllBots) {
                if ($b.Agent -notin $SupportedAgents) { Write-Output "$($b.Name): 対象外（$($b.Agent)）"; continue }
                Write-Output (Format-Settings $b.Name (Get-BotSettings $cfg $b.Name))
            }
        }
        'voices' {
            if (-not (Start-Engine)) { Fail 'VOICEVOX のエンジンを起動できませんでした。' }
            foreach ($sp in Get-Speakers) {
                if ($filter -and $sp.name -notlike "*$filter*") { continue }
                Write-Output ("{0}: {1}" -f $sp.name, (($sp.styles | ForEach-Object { "$($_.name)($($_.id))" }) -join ' / '))
            }
        }
        'stop' { Stop-Speech; Out-Result '読み上げを止めました。' }
        'reading' { Invoke-ReadingCommand $Command $Rest }
    }
    exit 0
}

$botInfo = Find-Bot $Bot
if (-not $botInfo) { Fail ("「$Bot」という Bot は見つかりません。いる Bot: " + ((Get-AllBots | ForEach-Object { $_.Name }) -join '、')) }
if ($botInfo.Agent -notin $SupportedAgents) { Fail "$Bot は $($botInfo.Agent) で動いているため対応していません（Claude と Antigravity の Bot だけ対応）。" }
$cfg = Read-VoiceConfig
$s = Get-BotSettings $cfg $Bot
if (-not $Command) { $Command = 'status' }

switch ($Command) {
    'on' { Install-Hook $botInfo; $s.enabled = $true; Save-VoiceConfig $cfg; Out-Result "$Bot の読み上げをオンにしました。" }
    'off' { $s.enabled = $false; Save-VoiceConfig $cfg; Stop-Speech $Bot; Out-Result "$Bot の読み上げをオフにしました。" }
    'toggle' {
        if ($s.enabled) { $s.enabled = $false; Save-VoiceConfig $cfg; Stop-Speech; Out-Result "$Bot の読み上げをオフにしました。" }
        else { Install-Hook $botInfo; $s.enabled = $true; Save-VoiceConfig $cfg; Out-Result "$Bot の読み上げをオンにしました。" }
    }
    'status' { Write-Output (Format-Settings $Bot $s) }
    'voice' {
        if (-not $Rest) { Fail '声の名前を指定してください（例: voice WhiteCUL たのしい）。' }
        $r = Resolve-Voice $Rest
        $s.speaker = [int]$r[0]; $s.voice = $r[1]; Save-VoiceConfig $cfg
        Out-Result "$Bot の声を $($r[1]) にしました。"
    }
    'speed' {
        $v = [double]$Rest[0]; if ($v -lt 0.5 -or $v -gt 2.0) { Fail '速さは 0.5〜2.0 で指定してください。' }
        $s.speed = $v; Save-VoiceConfig $cfg; Out-Result "$Bot の話す速さを $v 倍にしました。"
    }
    'pause' {
        $v = [double]$Rest[0]; if ($v -lt 0 -or $v -gt 2.0) { Fail '文の間は 0〜2.0 で指定してください。' }
        $s.pause = $v; Save-VoiceConfig $cfg; Out-Result "$Bot の文の間の長さを $v 倍にしました。"
    }
    'silence' {
        $v = [double]$Rest[0]; if ($v -lt 0 -or $v -gt 1.0) { Fail '無音は 0〜1.0 秒で指定してください。' }
        $s.pre = $v; $s.post = $v; Save-VoiceConfig $cfg; Out-Result "$Bot の話し始め・終わりの無音を $v 秒にしました。"
    }
    'length' {
        $v = 0; if (-not [int]::TryParse("$($Rest[0])", [ref]$v) -or $v -lt 50 -or $v -gt 1000) { Fail '読み上げる文字数は 50〜1000 で指定してください。' }
        $s | Add-Member -NotePropertyName maxChars -NotePropertyValue $v -Force; Save-VoiceConfig $cfg
        Out-Result "$Bot が読み上げる文字数の上限を $v 文字にしました。"
    }
    'auto' {
        $v = "$($Rest -join ' ')"
        if ($v -notin @('on', 'off')) { Fail 'auto は on か off で指定してください。' }
        $s | Add-Member -NotePropertyName autoTurns -NotePropertyValue ($v -eq 'on') -Force; Save-VoiceConfig $cfg
        if ($v -eq 'on') { Out-Result "$Bot は Orca が自動で始めたターンも読むようにしました。" }
        else { Out-Result "$Bot は Orca が自動で始めたターンを読まないようにしました。" }
    }
    'test' {
        $text = if ($Rest) { $Rest -join ' ' } else { "$Bot です。この声で読み上げます。" }
        Add-SpeechJob $Bot (Convert-Readings $text); Write-Output "$Bot の声でテストを流しました。"
    }
    default { Fail "「$Command」は分かりません。on / off / toggle / status / voice / speed / pause / silence / length / auto / test のどれかです。" }
}
