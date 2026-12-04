# Antigravity Stop hook (installed by the bot-voice plugin): queue the bot's last reply.
# The hook is global, so the bot is found from the working directory the payload names.
$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'common.ps1')

function Exit-Hook { Write-Output '{"decision":""}'; exit 0 }

$raw = (New-Object IO.StreamReader([Console]::OpenStandardInput(), [Text.Encoding]::UTF8)).ReadToEnd()
try { $payload = $raw | ConvertFrom-Json } catch { Exit-Hook }
if ($payload.continuationActive) { Exit-Hook }

$bot = Find-BotByPath $payload.cwd
if (-not $bot) { foreach ($w in @($payload.workspacePaths)) { $bot = Find-BotByPath $w; if ($bot) { break } } }
if (-not $bot) { Exit-Hook }
$s = (Read-VoiceConfig).bots.($bot.Name)
if (-not $s -or -not $s.enabled) { Exit-Hook }

# Skip turns Orca started on its own, unless the bot has autoTurns on (look-around runs never).
if (Test-SkipPrompt $payload.lastUserInput $s) { Exit-Hook }

# The reply is the last PLANNER_RESPONSE after the last user input in the transcript.
$text = ''
if ($payload.transcriptPath -and (Test-Path $payload.transcriptPath)) {
    $lines = [IO.File]::ReadAllLines($payload.transcriptPath, [Text.Encoding]::UTF8)
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        try { $o = $lines[$i] | ConvertFrom-Json } catch { continue }
        if ($o.type -eq 'USER_INPUT') { break }
        if ($o.type -eq 'PLANNER_RESPONSE' -and $o.content) { $text = $o.content; break }
    }
}
$t = ConvertTo-SpeechText $text ([int]$s.maxChars)
if ($t) { Add-SpeechJob $bot.Name $t }
Exit-Hook
