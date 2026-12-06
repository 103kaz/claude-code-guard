# 導入

[English](setup.md)

code-guard を入れる、動いていることを確かめる、設定を変える、更新する、外す手順です。迷ったらターミナルを使ってください。以下の手順はどれもターミナルでできます。

## 必要なもの

- macOS か Linux (Windows は対象外)
- bash 3.2 以上、`jq`、`perl`
- Claude Code。確かめたバージョンは [README の「動作を確かめた版」](../README.ja.md#動作を確かめた版) を見てください

`jq` か `perl` が無いときは、そのフックが受け持つ操作をすべて止め、入れ方を返します。

## 入れる

user スコープで入れます。このマシンのすべてのプロジェクトで有効になります。ターミナル、デスクトップ版のローカルセッション、VS Code 拡張は同じ設定ファイルを読むので、どれかで入れれば他でも使えます。クラウドのセッションには読み込まれません。

### ターミナル

シェルで次を実行します。

```bash
claude plugin marketplace add https://github.com/103kaz/claude-code-guard.git
claude plugin install code-guard@claude-code-guard
```

https の URL にしているのは、SSH の鍵を使わずに入れるためです。`103kaz/claude-code-guard` という短い書き方は、SSH の鍵が設定されていると SSH で clone します。

2 つ目のコマンドは `Successfully installed plugin: code-guard@claude-code-guard (scope: user)` と表示します。あわせて、`userConfig` の一部が未設定だと表示しますが、全項目に既定値があるので無視して構いません。[設定](#設定)を見てください。

入れたあとは、新しくセッション (`claude`) を始めてください。すでに開いていたセッションには入っていません。そのセッションに読み込むときは `/reload-plugins` を使います。

`claude` を起動した中で同じことをする方法もあります。`/plugin marketplace add https://github.com/103kaz/claude-code-guard.git`、続けて `/plugin install code-guard@claude-code-guard` です。install は、プラグインの詳細を開くので、**Install for you (user scope)** を選びます。

### デスクトップ版

先にマーケットプレイスを追加しておく必要があります。デスクトップ版のプラグインの一覧には、追加済みのマーケットプレイスのものしか出ません。上のターミナルのコマンド (`claude plugin marketplace add https://github.com/103kaz/claude-code-guard.git`) で、一度だけ追加してください。

そのあと、**Code** タブのローカルまたは SSH のセッションで次の手順をします。

1. プロンプト欄の横の **+** を押し、**Add plugins** を選びます。メニューが **Plugins** になっているときは、それを選んで **Browse plugins** に進みます。
2. **code-guard** を選びます。
3. スコープを選びます。ふつうは自分のアカウント (user) です。

あとで有効・無効の切り替えや削除をするときは、同じメニューの **Manage plugins** を使います。プラグインの一覧は、クラウドのセッションにはありません。WSL のセッションでもプラグインは使えません。

## 動いていることを確かめる

- 新しいセッションで `/` を打ちます。`/code-guard:setup-verify` が出れば入っています。
- `/plugin` の **Installed** タブで、`code-guard @ claude-code-guard` の `Version: 0.2.1` (以降) と `Status: Enabled` を見ます。
- シェルで `claude plugin list` を実行すると、同じ情報が出ます。

デスクトップ版の設定にあるプラグインの画面は、ターミナルと違う一覧を出すことがあります。確かめるときは `claude plugin list` を基準にしてください。

## 設定

全項目に既定値があるので、何も設定しなくても動きます。変えるときは、セッションで `/plugin` を開き、**Installed** タブで **code-guard** を選び、**Configure options** を選びます。項目と既定値は [README の「設定」](../README.ja.md#設定)にあります。設定は、ユーザーと管理者の設定からだけ読まれ、プロジェクト側からは渡せません。

## 更新

`/plugin` の **Installed** タブでプラグインを開き、**Update now** を選ぶか、次を実行します。

```bash
claude plugin update code-guard@claude-code-guard
```

新しい版は、次のセッションから読み込まれます。`Version` は、上と同じ方法で確かめてください。

## 削除

```bash
claude plugin uninstall code-guard@claude-code-guard
```

`/plugin` のプラグインの詳細で **Uninstall** を選んでも同じです。

## リポジトリがプラグインを外すとき

プロジェクトの `.claude/settings.json` の `enabledPlugins` は、ユーザーの設定より優先されます。Claude がそのファイルを書き換えるのは止まりますが、クローンした時点で入っている設定は止められません。外されたプラグインはフックを動かさないので、code-guard 自身では気づけません。

気づくには、`scripts/check-enabled.sh` を、自分の settings の SessionStart フックに登録します。次のどちらかのときだけ、警告を出します (止めはしません)。

- プロジェクトの settings が `code-guard@...` を `false` にしていて、有効な `code-guard@...` が他に無い
- プロジェクトの settings で `disableAllHooks` が true

登録の手順です。

1. `scripts/check-enabled.sh` を `~/.claude/hooks/code-guard-check-enabled.sh` にコピーします。
2. `~/.claude/settings.json` に次を足します。

```json
{
  "hooks": {
    "SessionStart": [
      { "hooks": [ { "type": "command", "command": "bash \"$HOME/.claude/hooks/code-guard-check-enabled.sh\"" } ] }
    ]
  }
}
```

- Claude は `~/.claude` を書き換えられないので、あなたの手で行います。`jq` が要ります。
- 見るのはプロジェクトの 2 つの settings だけで、managed settings などの無効化は見ません。上書きできないようにするには、`enabledPlugins` を managed settings に置きます。

## サンドボックスとの併用

サンドボックスは OS のレベルで書き込みと通信を絞り、code-guard は操作の意味で止めます。役割が違うので併用できます。プラグインからはサンドボックスを設定できないので、自分の settings に書きます。

```json
{
  "sandbox": {
    "enabled": true,
    "allowUnsandboxedCommands": false,
    "excludedCommands": ["gh pr *", "gh issue *", "gh api *", "gh run *", "gh auth status"],
    "network": { "allowedDomains": ["github.com"] }
  }
}
```

- 空のリモートへの初回 push かどうかは `git ls-remote` で判定します。リモートのホストが `allowedDomains` に無いと失敗し、block に倒れます。
- `excludedCommands` は、使う `gh` のサブコマンドに合わせて変えます。一致するのは、コマンドの先頭だけです。`cd x && gh pr view` のような複合コマンドはサンドボックスの中で動くので、除外したいコマンドは単独で実行します。
- Claude Code 2.1.293 と上の設定で確かめました。

## 検証を pre-push や CI からも呼ぶ

同じ検査を `.githooks/pre-push` や CI からも呼びたいときは、`.claude/verify.sh` を薄い入口にして、本体を `scripts/verify.sh` に置きます。

```bash
#!/bin/bash
exec "${CLAUDE_PROJECT_DIR:-.}/scripts/verify.sh"
```

入口を承認したあとで `scripts/verify.sh` が変わると、確認なしで走ります。中身を信頼できるリポジトリだけで使い、クローンしたリポジトリでは検査を `.claude/verify.sh` に直接書きます。

## うまくいかないとき

| 症状 | 原因と対処 |
|---|---|
| `claude plugin install` が、マーケットプレイスが不明だと失敗する | 先に追加します。`claude plugin marketplace add https://github.com/103kaz/claude-code-guard.git` |
| `/code-guard:...` が不明なスキルと言われる、ガードが何も止めない | 入れる前に開いたセッションです。新しくセッションを始めます |
| ガードが受け持つ操作がすべて止まり、メッセージに `jq` か `perl` とある | 足りないものを入れます (macOS なら `brew install jq`) |
| プロジェクトがプラグインを外している | [リポジトリがプラグインを外すとき](#リポジトリがプラグインを外すとき) を見ます |
| Claude Code のエラーメッセージが出る | `/plugin` の **Errors** タブを開き、[Troubleshoot plugins](https://code.claude.com/docs/en/plugins/troubleshooting) を見ます |

## 次に

- [止めるもの](../README.ja.md#止めるもの)
- [検証ループ](../README.ja.md#検証ループ): `/code-guard:setup-verify` で `.claude/verify.sh` を作ります
