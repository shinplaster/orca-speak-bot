# Claude Code Stop hook: queue the bot's last reply to be read aloud.
# Usage in a bot's .claude/settings.json: powershell.exe -File speak-reply.ps1 -Bot <name>
param([string]$Bot)
$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'common.ps1')

# Claude Code sends UTF-8; PowerShell 5.1 would decode stdin as cp932 and break the JSON.
$raw = (New-Object IO.StreamReader([Console]::OpenStandardInput(), [Text.Encoding]::UTF8)).ReadToEnd()
if (-not $Bot) { exit 0 }
$cfg = Read-VoiceConfig
$s = $cfg.bots.$Bot
if (-not $s -or -not $s.enabled) { exit 0 }
try { $payload = $raw | ConvertFrom-Json } catch { exit 0 }
if ($payload.stop_hook_active) { exit 0 }

# Skip turns Orca started on its own (automation events, look-around runs,
# agent/item mail, nudges) unless the bot has autoTurns on; look-around runs are always skipped.
# Find the prompt that started this turn and check its markers.
$lines = @()
if ($payload.transcript_path -and (Test-Path $payload.transcript_path)) {
    # Read only the last 4 MB; Get-Content -Tail is very slow on large transcripts.
    $fs = [IO.File]::Open($payload.transcript_path, 'Open', 'Read', 'ReadWrite')
    try {
        $len = [Math]::Min($fs.Length, 4MB)
        [void]$fs.Seek(-$len, 'End')
        $buf = New-Object byte[] $len
        $n = 0; while ($n -lt $len) { $r = $fs.Read($buf, $n, $len - $n); if ($r -le 0) { break }; $n += $r }
        $lines = [Text.Encoding]::UTF8.GetString($buf, 0, $n) -split "`n"
    } finally { $fs.Dispose() }
}
for ($i = $lines.Count - 1; $i -ge 0; $i--) {
    if ($lines[$i] -notmatch '"promptSource"') { continue }
    try { $o = $lines[$i] | ConvertFrom-Json } catch { continue }
    if ($o.type -ne 'user' -or -not $o.promptSource) { continue }
    $c = $o.message.content
    if ($c -isnot [string]) { $c = (@($c | Where-Object { $_.type -eq 'text' } | ForEach-Object { $_.text }) -join "`n") }
    if (Test-SkipPrompt $c $s) { exit 0 }
    break
}

# Prefer the field Claude Code passes; fall back to the transcript.
$text = $payload.last_assistant_message
if (-not $text -and $lines.Count -gt 0) {
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        try { $o = $lines[$i] | ConvertFrom-Json } catch { continue }
        if ($o.type -ne 'assistant') { continue }
        $parts = @($o.message.content | Where-Object { $_.type -eq 'text' } | ForEach-Object { $_.text })
        if ($parts.Count -gt 0) { $text = ($parts -join "`n"); break }
    }
}
$t = ConvertTo-SpeechText $text ([int]$s.maxChars)
if (-not $t) { exit 0 }
Add-SpeechJob $Bot $t
exit 0
