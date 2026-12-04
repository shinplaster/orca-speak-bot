# Installs speak-bot on this PC:
#   - the speak-bot skill for Claude Code (into $SkillsDir)
#   - the bot-voice plugin for Antigravity (when the agy CLI is present)
# Run it again after updating this folder (e.g. git pull).
param(
    # Claude Code skills folder. Defaults to $env:CLAUDE_CONFIG_DIR\skills, else ~\.claude\skills.
    # For Orca bots, pass the skills folder of Orca's Claude profile.
    [string]$SkillsDir
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not $SkillsDir) {
    $base = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    $SkillsDir = Join-Path $base 'skills'
}
Install-ClaudeSkill $SkillsDir
Write-Output "Claude Code のスキルを入れました: $(Join-Path $SkillsDir 'speak-bot')"

if (Get-Command agy -ErrorAction SilentlyContinue) {
    $out = (& agy plugin install (Build-AgyPlugin) 2>&1) -join "`n"
    if ($LASTEXITCODE -ne 0) { Write-Output "Antigravity のプラグインを入れられませんでした: $out"; exit 1 }
    Write-Output 'Antigravity のプラグイン bot-voice を入れました。'
} else {
    Write-Output 'agy が見つからないため、Antigravity のプラグインは入れませんでした。'
}

# Bots that already have read-aloud on get their hook re-pointed to this folder.
$cfg = Read-VoiceConfig
foreach ($name in @($cfg.bots.PSObject.Properties.Name)) {
    if ($cfg.bots.$name.enabled) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $VoiceRoot 'voicectl.ps1') $name on | Out-Null
    }
}
Write-Output '完了しました。Bot ごとの読み上げは /speak-bot <Bot名> on で始められます。'
