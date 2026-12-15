# Plays queued speech jobs one at a time, so replies from several bots never overlap.
# Only one player runs at a time (named mutex); it exits when the queue is empty.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$mutex = New-Object Threading.Mutex($false, 'Local\OrcaBotVoicePlayer')
function Lock-Player {
    try { return $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { return $true }
}
if (-not (Lock-Player)) { exit 0 }
Set-Content -LiteralPath $PlayerPid -Value $PID

Add-Type -AssemblyName System.Net.Http
$http = New-Object System.Net.Http.HttpClient

# Builds the query (fast) and starts synthesis (slow) without waiting for it.
function Start-Synth($s, [string]$sentence) {
    $id = [int]$s.speaker
    $q = Invoke-RestMethod -Method Post "$EngineBase/audio_query?speaker=$id&text=$([uri]::EscapeDataString($sentence))"
    $q.speedScale = [double]$s.speed
    $q.pauseLengthScale = [double]$s.pause
    $q.prePhonemeLength = [double]$s.pre
    $q.postPhonemeLength = [double]$s.post
    $content = New-Object System.Net.Http.StringContent(($q | ConvertTo-Json -Depth 10), [Text.Encoding]::UTF8, 'application/json')
    return $http.PostAsync("$EngineBase/synthesis?speaker=$id", $content)
}

function Get-SynthBytes($task) {
    $resp = $task.Result
    [void]$resp.EnsureSuccessStatusCode()
    return ,$resp.Content.ReadAsByteArrayAsync().Result
}

# Plays the sentences in order; the next one is synthesized while the current one plays.
# $played counts the sentences played, so a retry can resume after them.
function Invoke-Voicevox($s, [string[]]$chunks, [ref]$played) {
    $pending = Start-Synth $s $chunks[0]
    for ($i = 0; $i -lt $chunks.Count; $i++) {
        $bytes = Get-SynthBytes $pending
        if ($i + 1 -lt $chunks.Count) { $pending = Start-Synth $s $chunks[$i + 1] }
        $ms = New-Object IO.MemoryStream(, $bytes)
        (New-Object System.Media.SoundPlayer $ms).PlaySync()
        $ms.Dispose()
        $played.Value++
    }
}

function Invoke-Job([string]$bot, [string]$text) {
    $s = Get-BotSettings (Read-VoiceConfig) $bot
    $chunks = @([regex]::Matches($text, '[^。！？!?]+[。！？!?]?') | ForEach-Object { $_.Value.Trim() } | Where-Object { $_ })
    if ($chunks.Count -eq 0) { return }
    $played = 0
    # If the engine fails (it can get stuck returning errors), restart it once and resume.
    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        try {
            $ready = if ($attempt -eq 0) { Start-Engine } else { Restart-Engine }
            if (-not $ready) { break }
            Invoke-Voicevox $s @($chunks[$played..($chunks.Count - 1)]) ([ref]$played)
            return
        } catch {}
    }
    # VOICEVOX unavailable before anything played: fall back to Windows' Haruka.
    if ($played -eq 0) { Invoke-SapiSpeak $text }
}

while ($true) {
    $next = Get-ChildItem $QueueDir -Filter *.json -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -First 1
    if (-not $next) {
        $mutex.ReleaseMutex()
        # A job may have arrived while its own player saw the lock taken; pick it up.
        if (-not (Get-ChildItem $QueueDir -Filter *.json -ErrorAction SilentlyContinue)) { break }
        if (-not (Lock-Player)) { break }
        continue
    }
    $job = $null
    try { $job = Read-Utf8 $next.FullName | ConvertFrom-Json } catch {}
    $age = ((Get-Date) - $next.CreationTime).TotalMinutes
    Remove-Item $next.FullName -Force -ErrorAction SilentlyContinue
    if (-not $job -or $age -gt 5) { continue }  # skip broken or stale jobs
    try { Invoke-Job $job.bot $job.text } catch {}
}
if ((Get-Content $PlayerPid -ErrorAction SilentlyContinue) -eq "$PID") { Remove-Item $PlayerPid -ErrorAction SilentlyContinue }
