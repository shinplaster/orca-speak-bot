# orca-speak-bot

Orca で動く AI エージェントの Bot の返答を、[VOICEVOX](https://voicevox.hiroshiba.jp/) の声で読み上げる仕組みと、その設定を変えるスキル `/speak-bot` です。Windows 用です。

Reads Orca bots' replies aloud with VOICEVOX on Windows, with a `/speak-bot` skill to control it (Claude Code and Antigravity bots).

## できること

- Bot ごとに読み上げをオン・オフする
- Bot ごとに声を分ける（VOICEVOX の話者とスタイル）
- 話す速さ、文の間、話し始め・終わりの無音、読み上げる文字数の上限を変える
- 複数の Bot がほぼ同時に返答しても、重ならずに順番に読む
- 表・コード・URL・ファイルの場所は、「表で示します」などの短い言葉に置き換えて読む
- 読み間違える言葉は、「言葉 → 読み」の表に登録して読み方を直す
- Orca が自動で始めた返答（自動化のイベント、エージェント同士のメールなど）は読まない（Bot ごとに読むようにもできる。look-around の返答はどちらでも読まない）
- 返答が `NO_REPLY` だけ、または `NO_REPLY` で終わるときは読まない
- VOICEVOX のエンジンは GPU で起動して速く読む（GPU で起動できないときは CPU で起動し直す）
- VOICEVOX のエンジンがエラーを返すときは一度だけ再起動して読み直し、それでも使えないときは Windows の音声（Haruka）で読む

対応している Bot：Claude Code の Bot と Antigravity の Bot。

## 必要なもの

- Windows と Windows PowerShell 5.1
- [VOICEVOX](https://voicevox.hiroshiba.jp/)（標準の場所 `%LOCALAPPDATA%\Programs\VOICEVOX` にインストール）。エンジンだけを画面なしで自動的に起動するので、VOICEVOX のアプリを開いておく必要はありません。
- Orca の Bot（`%USERPROFILE%\.orca\bots\<フォルダ>\bot.json` から Bot を見つけます）
- Antigravity の Bot も使う場合は `agy`（Antigravity CLI）

## インストール

```powershell
git clone https://github.com/shinplaster/orca-speak-bot.git
cd orca-speak-bot
powershell -ExecutionPolicy Bypass -File install.ps1 -SkillsDir "<Claude Code の skills フォルダ>"
```

- `-SkillsDir` を省くと、`$env:CLAUDE_CONFIG_DIR\skills`（なければ `~\.claude\skills`）に入れます。Orca の Bot で使うときは、Orca の Claude プロファイルの `skills` フォルダを指定してください。
- `agy` があれば、Antigravity 用のプラグイン `bot-voice` も入れます。Antigravity の Bot も、このプラグインから `/speak-bot` を使えます。
- フォルダを更新したとき（`git pull` など）も、もう一度 `install.ps1` を実行してください。

## 使い方

Bot に `/speak-bot` で頼みます。直接コマンドで操作することもできます。

```powershell
powershell -ExecutionPolicy Bypass -File voicectl.ps1 <引数>
```

| 引数 | すること |
|---|---|
| `<bot> on` / `off` / `toggle` | 読み上げをオン・オフする |
| `<bot> status` | その Bot の今の設定 |
| `<bot> voice <声の名前> [スタイル]` | 声を変える（例 `voice WhiteCUL たのしい`、id の数字でも可） |
| `<bot> speed <0.5〜2.0>` | 話す速さ（倍率） |
| `<bot> pause <0〜2.0>` | 文の途中の「、」などで止まる長さ（倍率） |
| `<bot> silence <0〜1.0>` | 話し始め・終わりの無音（秒） |
| `<bot> length <50〜1000>` | 1回に読み上げる文字数の上限（初期値 300） |
| `<bot> auto on` / `off` | Orca が自動で始めたターンも読むかどうか（初期値 off。例 `my-bot auto on`。look-around のターンは on でも読まない） |
| `<bot> test [文]` | その Bot の声で試しに読む |
| `status` | 全 Bot の設定一覧 |
| `voices [名前]` | 使える声とスタイルの一覧 |
| `stop` | 今の読み上げを止め、待っている分も消す |
| `reading list` | 読み方の表を見る |
| `reading add <語> <読み>` | 読み方を足す・直す（例 `reading add my-bot マイボット`） |
| `reading remove <語>` | 読み方を消す |

読み方の表は全 Bot 共通で、`config.json` のトップレベルの `readings`（`{ "語": "読み" }`）に置きます。大文字と小文字は区別せず、長い語から先に置き換えます。語は他の単語の一部に一致しても置き換わるので、短すぎる語の登録には注意してください。

エンジンは GPU（`--use_gpu`）で起動します。GPU で起動できないときは、自動的に CPU で起動し直します。CPU だけで動かしたいときは、`config.json` のトップレベルに `"useGpu": false` を書きます。設定を変えたあとは、動いているエンジンを止めると次の読み上げから反映されます。

`toggle` に `-Announce` を付けると、結果を声で知らせます。デスクトップのショートカットからオン・オフするときに便利です。

## 仕組み

| ファイル | 役割 |
|---|---|
| `speak-reply.ps1` | Claude Code の Stop フック。`on` にした Bot の `.claude/settings.json` に入る |
| `speak-reply-agy.ps1` | Antigravity の Stop フック。プラグイン `bot-voice` から呼ばれ、作業フォルダから Bot を見分ける |
| `player.ps1` | 読み上げの順番待ちを1つずつ再生する。次の文を再生中に作っておき、文の間の待ちをなくす |
| `voicectl.ps1` | 設定を変えるコマンド |
| `common.ps1` | 共通の処理（設定、VOICEVOX、文章の整形など） |
| `install.ps1` | スキルとプラグインを入れる |
| `skill/SKILL.md.template` | スキルのひな形（インストール時にこのフォルダの場所が入る） |
| `agy-plugin/` | Antigravity 用プラグインのひな形 |

Bot ごとの設定と読み方の表は `config.json`、読み上げ待ちは `queue/` に置かれます（どちらも Git の管理外）。

## ライセンス

MIT
