# Shared helpers for bot read-aloud. Dot-source this file.
$VoiceRoot  = $PSScriptRoot
$BotsRoot   = Join-Path $env:USERPROFILE '.orca\bots'
$ConfigPath = Join-Path $VoiceRoot 'config.json'
$QueueDir   = Join-Path $VoiceRoot 'queue'
$PlayerPid  = Join-Path $VoiceRoot 'player.pid'
$EngineBase = 'http://127.0.0.1:50021'
$EngineExe  = Join-Path $env:LOCALAPPDATA 'Programs\VOICEVOX\vv-engine\run.exe'
$Utf8NoBom  = New-Object Text.UTF8Encoding($false)

function Read-Utf8([string]$path) { [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) }
function Write-Utf8([string]$path, [string]$text) { [IO.File]::WriteAllText($path, $text, $Utf8NoBom) }

function Read-VoiceConfig {
    $cfg = $null
    if (Test-Path $ConfigPath) { $cfg = Read-Utf8 $ConfigPath | ConvertFrom-Json }
    if (-not $cfg) { $cfg = [pscustomobject]@{} }
    # Keep other top-level keys (e.g. readings) even when no bot is set up yet.
    if (-not $cfg.bots) { $cfg | Add-Member -NotePropertyName bots -NotePropertyValue ([pscustomobject]@{}) -Force }
    return $cfg
}

function Save-VoiceConfig($cfg) { Write-Utf8 $ConfigPath ($cfg | ConvertTo-Json -Depth 10) }

# Returns the bot's settings, creating defaults when missing.
function Get-BotSettings($cfg, [string]$bot) {
    if (-not $cfg.bots.$bot) {
        $cfg.bots | Add-Member -NotePropertyName $bot -NotePropertyValue ([pscustomobject]@{
            enabled = $false; speaker = 3; voice = 'ずんだもん ノーマル'
            speed = 1.5; pause = 0.5; pre = 0.05; post = 0.05; maxChars = 300; autoTurns = $false
        })
    }
    return $cfg.bots.$bot
}

# Finds an Orca bot's home folder and agent by its name.
function Find-Bot([string]$bot) {
    foreach ($d in Get-ChildItem $BotsRoot -Directory -ErrorAction SilentlyContinue) {
        $j = Join-Path $d.FullName 'bot.json'
        if (-not (Test-Path $j)) { continue }
        try { $b = Read-Utf8 $j | ConvertFrom-Json } catch { continue }
        if ($b.name -eq $bot) { return [pscustomobject]@{ Name = $b.name; Home = $d.FullName; Agent = $b.agent } }
    }
    return $null
}

function Get-AllBots {
    foreach ($d in Get-ChildItem $BotsRoot -Directory -ErrorAction SilentlyContinue) {
        $j = Join-Path $d.FullName 'bot.json'
        if (-not (Test-Path $j)) { continue }
        try { $b = Read-Utf8 $j | ConvertFrom-Json } catch { continue }
        [pscustomobject]@{ Name = $b.name; Home = $d.FullName; Agent = $b.agent }
    }
}

# Finds the bot whose home folder is the given working directory.
function Find-BotByPath([string]$path) {
    if (-not $path) { return $null }
    $p = $path.TrimEnd('\', '/').ToLowerInvariant()
    foreach ($b in Get-AllBots) { if ($b.Home.TrimEnd('\').ToLowerInvariant() -eq $p) { return $b } }
    return $null
}

# Prompts Orca sends on its own (automation events, look-around runs, agent/item mail, nudges).
$OrcaAutoPromptPattern = '(?m)^(\[Orca event:|Look around:|\[Payload:|\[Reply: orca orchestration|\[For your information|\[Orca: Item \d+ |──── From:)'
# Look-around runs are never read, even for bots that read automatic turns.
$LookAroundPromptPattern = '(?m)^Look around:'

# True when the turn started by this prompt must not be read for a bot with these settings.
function Test-SkipPrompt([string]$prompt, $settings) {
    if ($prompt -notmatch $OrcaAutoPromptPattern) { return $false }
    return ($settings.autoTurns -ne $true -or $prompt -match $LookAroundPromptPattern)
}

# Replaces words with the readings in config.json ("readings": { word: reading }).
# Case-insensitive, in one pass, longer words first, so a reading is never replaced again.
function Convert-Readings([string]$text) {
    $map = @{}
    foreach ($p in (Read-VoiceConfig).readings.PSObject.Properties) {
        if ($p.Name) { $map[$p.Name] = [string]$p.Value }
    }
    if (-not $text -or $map.Count -eq 0) { return $text }
    $pattern = (@($map.Keys | Sort-Object Length -Descending | ForEach-Object { [regex]::Escape($_) })) -join '|'
    return [regex]::Replace($text, $pattern, [Text.RegularExpressions.MatchEvaluator] { param($m) $map[$m.Value] }, 'IgnoreCase')
}

# Turns a markdown reply into short plain sentences for speech; returns '' when nothing to say.
function ConvertTo-SpeechText([string]$text, [int]$max = 300) {
    if (-not $text) { return '' }
    # NO_REPLY alone, or closing a short note, means there is nothing to say.
    if ($text.Trim() -match '(?<![A-Za-z0-9_])NO_REPLY$') { return '' }
    # Things that are hard to follow by ear are replaced with a short spoken stand-in.
    $t = $text -replace "`r", ''
    $t = [regex]::Replace($t, '(?s)```.*?```', "`nコードで示します。`n")
    $t = [regex]::Replace($t, '(?m)(^[ \t]*\|.*(\n|$))+', "表で示します。`n")
    $t = [regex]::Replace($t, '\[([^\]]+)\]\([^)]+\)', '$1')
    $t = [regex]::Replace($t, 'https?://[^\s)）]+', 'リンク')
    $t = [regex]::Replace($t, '`[^`\n]*\\[^`\n]*`', 'ファイルの場所')
    $t = [regex]::Replace($t, '(?<![\w/])[A-Za-z]:[\\/][^\s`、。，）)」]*', 'ファイルの場所')
    $t = [regex]::Replace($t, '`([^`]*)`', '$1')
    $t = [regex]::Replace($t, '(?m)^\s*(#+|>|[-*]|\d+\.|\|)\s*', '')
    # Before symbols are dropped, so words containing "_" and the like still match.
    $t = Convert-Readings $t
    $t = $t -replace '[*_|#~]', '' -replace '-{3,}', ' '
    $t = [regex]::Replace($t, '\s+', ' ').Trim()
    # Keep it short: about the first $max characters, cut at a sentence end.
    if ($max -le 0) { $max = 300 }
    if ($t.Length -gt $max) {
        $cut = $t.Substring(0, $max)
        $end = $cut.LastIndexOf('。')
        if ($end -gt [int]($max / 4)) { $cut = $cut.Substring(0, $end + 1) }
        $t = $cut + ' 以下、省略します。'
    }
    return $t
}

function Test-Engine { try { Invoke-WebRequest "$EngineBase/version" -TimeoutSec 2 -UseBasicParsing | Out-Null; $true } catch { $false } }

# Starts the engine with the given extra arguments and waits until it answers.
# Returns $false (and stops it) when it exits early or does not answer in time.
function Start-EngineProcess([string]$extraArgs) {
    # Engine only (no VOICEVOX GUI), hidden; it keeps running for later replies.
    $p = Start-Process -FilePath $EngineExe -ArgumentList "--host 127.0.0.1 --port 50021 $extraArgs".Trim() -WindowStyle Hidden -PassThru
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Milliseconds 500
        if (Test-Engine) { return $true }
        if ($p.HasExited) { return $false }
    }
    Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    return $false
}

# Uses the GPU unless config.json has "useGpu": false; falls back to the CPU so reading never stops.
function Start-Engine {
    if (Test-Engine) { return $true }
    if (-not (Test-Path $EngineExe)) { return $false }
    if ((Read-VoiceConfig).useGpu -ne $false) {
        if (Start-EngineProcess '--use_gpu') { return $true }
    }
    return (Start-EngineProcess '')
}

# Stops the engine and starts it again; used when it keeps failing to synthesize.
function Restart-Engine {
    Get-Process run -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $EngineExe } |
        Stop-Process -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 20 -and (Test-Engine); $i++) { Start-Sleep -Milliseconds 250 }
    return (Start-Engine)
}

function Get-Speakers {
    $bytes = (Invoke-WebRequest "$EngineBase/speakers" -UseBasicParsing).RawContentStream.ToArray()
    # PowerShell 5.1 emits a JSON array as one object; assigning first unrolls it.
    $list = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
    return $list
}

function Invoke-SapiSpeak([string]$text) {
    Add-Type -AssemblyName System.Speech
    $s = New-Object System.Speech.Synthesis.SpeechSynthesizer
    try { $s.SelectVoice('Microsoft Haruka Desktop') } catch {}
    $s.Rate = 3
    $s.Speak($text)
}

# Queues text to be spoken in a bot's voice and makes sure the player runs.
function Add-SpeechJob([string]$bot, [string]$text) {
    New-Item -ItemType Directory -Force $QueueDir | Out-Null
    $job = Join-Path $QueueDir ('{0:D20}-{1}.json' -f [DateTime]::UtcNow.Ticks, $bot)
    Write-Utf8 $job (@{ bot = $bot; text = $text } | ConvertTo-Json)
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $VoiceRoot 'player.ps1')) | Out-Null
}

# Clears the queue (optionally one bot's jobs) and stops what is playing.
function Stop-Speech([string]$bot) {
    $pattern = if ($bot) { "*-$bot.json" } else { '*.json' }
    Remove-Item (Join-Path $QueueDir $pattern) -Force -ErrorAction SilentlyContinue
    if (-not $bot -and (Test-Path $PlayerPid)) {
        $old = Get-Content $PlayerPid
        if ($old) { Stop-Process -Id $old -Force -ErrorAction SilentlyContinue }
        Remove-Item $PlayerPid -ErrorAction SilentlyContinue
    }
}

# Fills {{VOICE_ROOT}} / {{VOICE_ROOT_FWD}} in a template with this folder's path.
function Expand-VoiceTemplate([string]$templatePath, [string]$outPath) {
    $text = (Read-Utf8 $templatePath).Replace('{{VOICE_ROOT_FWD}}', $VoiceRoot.Replace('\', '/')).Replace('{{VOICE_ROOT}}', $VoiceRoot)
    New-Item -ItemType Directory -Force (Split-Path -Parent $outPath) | Out-Null
    Write-Utf8 $outPath $text
}

# Builds the Antigravity plugin (hooks.json and the skill) from the templates.
function Build-AgyPlugin {
    $plugin = Join-Path $VoiceRoot 'agy-plugin'
    Expand-VoiceTemplate (Join-Path $plugin 'hooks.json.template') (Join-Path $plugin 'hooks.json')
    Expand-VoiceTemplate (Join-Path $VoiceRoot 'skill\SKILL.md.template') (Join-Path $plugin 'skills\speak-bot\SKILL.md')
    return $plugin
}

# Installs the speak-bot skill for Claude Code into the given skills folder.
function Install-ClaudeSkill([string]$skillsDir) {
    Expand-VoiceTemplate (Join-Path $VoiceRoot 'skill\SKILL.md.template') (Join-Path $skillsDir 'speak-bot\SKILL.md')
}
