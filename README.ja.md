# code-guard

[English](README.md)

Claude Code に、危ない操作を止めるハーネスを足すプラグインです。

- ガード: フックで、危ない操作を止めるか、確認 (ask) に回します。
- 検証ループ: 応答を終える前に、プロジェクトの `.claude/verify.sh` を走らせます。`/code-guard:setup-verify` で作れます。
- レビュー: `/code-guard:review-loop` が差分をレビューして直し、`/code-guard:doc-code-consistency` が文書と実装を照合します。フックが、各コミットの最初の push の前にレビューを求めます。

0.8.0 から、別プラグインだった code-loops (0.3.8 まで) の機能を含みます。移行は [code-loops からの移行](#code-loops-からの移行)にあります。

詳しい規則は [docs/spec.md](docs/spec.md) にあります。

## 導入

シェルで次を実行し、新しくセッションを始めます。

```bash
claude plugin marketplace add https://github.com/103kaz/claude-code-guard.git
claude plugin install code-guard@claude-code-guard
```

- 必要なもの: bash 3.2 以上、`jq`、`perl`。対象は macOS と Linux で、Windows は対象外です。
- `jq` か `perl` が無いと、そのフックが受け持つ操作をすべて止め、入れ方を返します。セッションの開始時にも知らせます。
- ターミナルとデスクトップ版の手順、確かめ方、更新、削除は [docs/setup.ja.md](docs/setup.ja.md) にあります。

## 止めるもの

判定は 3 種類です。

| 判定 | 動き |
|---|---|
| block | exit 2 で止めます。承認しても通りません |
| ask | ユーザーに確認の画面を出します |
| 通す | 上のどちらでもないもの |

### 中核のルール (外せません)

| 分類 | block | ask |
|---|---|---|
| 守るブランチ | 守るブランチへの push、`:` だけやワイルドカードの refspec | 空のリモートへの初回 push |
| push の形 | `--no-verify`、`--mirror`、`--prune`、`--all`、守るブランチや名前を読めないブランチの削除 | force push、リモートのブランチとタグの削除 (`--delete` / `-d` / `:ref`)、`confirm_push` が有効なときの作業ブランチへの push |
| フックの回避 | `core.hooksPath` の変更、`git -c`、alias と include の設定、`commit --no-verify` | |
| 機密値 | `.env`、`*.tfvars`、`*.tfstate`、`*.pem`、`*.key`、`~/.ssh`、CLI や git の認証情報、キーチェーン、`gitleaks dir` | 文字列を組み立てるコマンド置換 (`cat $(printf .e%snv)`) |
| ハーネス | `~/.claude` の settings とフック、`.claude/settings*`、`.githooks`、`.git/config`、`.git/hooks` の Bash での書き換え | `.claude/hooks`、`.claude/verify.sh`、`.github/workflows` の Bash での書き換え |
| 取得したコード | `curl` / `wget` の出力をシェルやインタプリタに渡すパイプ | プロセス置換、`bash -c "$(curl ...)"`、`eval` |
| 消す操作 | ルートやホームへの `rm -r` | ビルドの生成物でないディレクトリの `rm -r`、`git clean`、`reset --hard`、`restore`、`stash drop`、`branch -D`、`xargs rm`、`find -delete` |
| マシンの設定 | | `sudo`、`launchctl` の登録、`crontab`、`defaults write` |

- 守るブランチはブランチ名で判定します。一時リポジトリでも、`main` への push は止まります。push を試すときは作業ブランチを使います。
- コミットメッセージや PR 本文に書いただけの文字列は、判定しません。ただし `bash -c`、`eval`、python を含むコマンドでは判定します。
- `grep` や `echo` など、検索と表示だけのコマンドは、引用符の中を push と読みません。条件は [docs/spec.md](docs/spec.md) の「中核のルール」にあります。
- 各分類の全項目は、spec の表にあります。

### ほかのガード

| 対象 | 内容 |
|---|---|
| ファイルのツール | Read と Grep は機密値のファイルを block します。Edit と Write は `*.tfvars` と `.git/config` などを block し、`~/.claude` と `.claude/settings*` などを ask します |
| MCP ツール | 名前が削除、デプロイ、公開、秘密の変更、マージ、ブランチへの書き込みを表すものは ask です。守るブランチへの書き込みは block です。データを変える SQL も ask です |
| サンドボックスの除外コマンド | `sandbox.excludedCommands` のコマンドに `&&` や `;` などでつなぐと、サンドボックスの中で動いて失敗するので block し、1 コマンドずつに分けるよう返します |
| PR のタイトル | `pr_title_prefixes` を設定したときだけ、`feat:` などで始まらない `gh pr create` / `gh pr edit` を block します |

### パック

既定ではすべて有効です。方針が運用に合わないときに外します。パックを外しても、機密値の読み出しは中核で止まります。

| パック | 判定 |
|---|---|
| `github` | block: `gh secret set/delete`、`gh repo delete`、`gh release delete`、`gh pr merge --admin/--auto`、`gh api` の変更系。ask: `gh pr merge`、`gh workflow run`、`gh release create` |
| `terraform` | block: `destroy`、`import`、`taint`、state の変更、`-auto-approve`。ask: 保存した plan の `apply`。`.tf` を編集した後に `terraform fmt` を実行 |
| `gcp` | block: ディスク、インスタンス、プロジェクト、ストレージの削除、`gsutil rm/rb`、Secret Manager の値の出力 |
| `cloudflare` | block: `wrangler` の deploy / delete / rollback / secret の変更 |

## 検証ループ

ファイルを変えたまま応答を終えようとしたとき、プロジェクトに `.claude/verify.sh` があれば、Stop フックが走らせます。

- 失敗したら、出力の末尾 80 行を Claude に返します。1 回の中で `verify_max_retry` 回 (既定 3) 失敗したら、ユーザーに知らせて通します。
- `.claude/verify.sh` が無いときは、ループは動きません。セッションにつき 1 回、そのことを知らせます。
- 雛形は `/code-guard:setup-verify` で作れます。ビルドの設定を見て速い lint とテストを提案し、同意を得てから書きます。

### 承認

クローンしたリポジトリの `verify.sh` は他人が書いたコードなので、あなたが承認した内容のときだけ走らせます。中身を読んだうえで、ターミナルで承認します。

```bash
bash <プラグインのディレクトリ>/scripts/trust-verify.sh [プロジェクトのディレクトリ]
```

- ファイルの全体と SHA-256 を表示し、`yes` と打ったときだけ承認します。
- 承認はプロジェクトごとに `~/.claude/code-guard/verify-trust/` の下へ残り、ファイルを変えると外れます。
- 承認するまでは `verify.sh` を走らせず、セッションの開始時と、ターンの終わりに 1 回、知らせます。
- 承認が及ぶのは `verify.sh` 自身だけです。それが呼ぶファイル (`make`、`npm test`) には及びません。

### pre-push や CI から呼ぶ

同じ検査を `.githooks/pre-push` や CI からも呼びたいときは、`.claude/verify.sh` を薄い入口にして、本体を `scripts/verify.sh` に置きます。

```bash
#!/bin/bash
exec "${CLAUDE_PROJECT_DIR:-.}/scripts/verify.sh"
```

入口を承認したあとで `scripts/verify.sh` が変わると、確認なしで走ります。中身を信頼できるリポジトリだけで使い、クローンしたリポジトリでは検査を `.claude/verify.sh` に直接書きます。

## レビューと push の前の促し

- `/code-guard:review-loop` は、ブランチの差分をレビューして直し、指摘が出なくなるまで繰り返します。各周で、承認済みの `.claude/verify.sh` を走らせます。
- `git push` のフックは、各コミットの最初の push を止めます。止めたあとにレビューのループが走ったら、再試行を通します。ループの修正が足すコミットは、同じ push で一度だけ通ります。規則は `scripts/pre-push-review.sh` の先頭のコメントにあります。
- 保護ブランチへの push の block と `confirm_push` は、これとは別に判定します。どれかが止めれば、push は実行されません。
- オプション `pre_push_review` (既定は有効) で、push の前の促しを切れます。スキルには影響しません。

## code-loops からの移行

code-loops (0.3.8 まで) と code-workflow は閉じました。

1. 両方をアンインストールします。
2. `code-guard@claude-code-guard` を入れます。
3. `/code-loops:review-loop` の代わりに `/code-guard:review-loop` を使います。
4. `pre_push_review` などの設定は、プラグインの ID ごとに保存されるので、`code-guard@claude-code-guard` で設定し直します。

古い code-loops や code-workflow が有効なままだと、同じフックが二重に動きます。セッションの開始時に警告します。入っているものは `claude plugin list` で確かめられます。

## 設定

`/plugin` の設定の画面で変えます。読まれるのはユーザーと managed の settings だけで、プロジェクトごとの上書きはできません。

| キー | 既定 | 内容 |
|---|---|---|
| `protected_branches` | `main`、`master` | push を block するブランチ (`release/*` のように `*` が使えます) |
| `confirm_push` | `false` | 作業ブランチへの push に確認を出す |
| `pre_push_review` | `true` | 各コミットの最初の push の前に、レビューを促す |
| `pr_title_prefixes` | 空 (無効) | PR のタイトルが始まるべきプレフィックス (`feat`、`fix` など) |
| `pack_github` / `pack_terraform` / `pack_gcp` / `pack_cloudflare` | `true` | パックの有効・無効 |
| `verify_missing_notice` | `true` | `.claude/verify.sh` が無いとき、セッションにつき 1 回知らせる |
| `verify_max_retry` | `3` | 検証ループのやり直しの回数 (1〜10) |

## 保証しないこと

- ガードは、コマンドの文字列とファイルのパスを見る判定で、サンドボックスではありません。python などを経由した同じ操作は止められません。
- ガードはシェルを構文解析しません。読み切れない形 (引用符で分割したコマンド名、展開で組み立てた `git push` の引数など) は、判定せずに ask に回します。[既知の制限](CHANGELOG.md#known-limits)を参照してください。
- Grep は、対象の `path` が機密値のファイルのときだけ止めます。ディレクトリを検索して結果に機密値が混ざる場合は止められません。
- 検証ループは Claude に直させる仕組みで、強制ではありません。`verify.sh` を通さずに終える方法は残ります。
- フックの入力の形やプラグインの仕組みは、Claude Code の版で変わることがあります。[動作を確かめた版](#動作を確かめた版)を見てください。
- リポジトリ側でプラグインを外せます。次の節を見てください。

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

## トークンの消費

コンテキストを食わないように作っています。

- ガードと、回の始めを記録するフックは、通ったときは何も出力しません。block と ask のときだけ数行が足されます。
- セッションに常に載るのは、スキル `/code-guard:setup-verify` の 1 行の説明だけです。手順の本文は、実行したときだけ読み込まれます。
- 失敗した `verify.sh` が返すのは、80 行かつ 6000 バイトまでです。`verify.sh` は成功時に静かで、速く終わるようにしてください。

## 動作を確かめた版

Claude Code 2.1.293 で開発しています。フックには `onFailure: "block"` を付けています。これは 2.1.295 以降の機能で、2.1.306 で `tests/manual-check-onfailure.sh` により確かめました。

- PreToolUse のフックが exit 1 になる、時間切れになる、起動できないときは、ツールの呼び出しが止まります。
- 2.1.295 から 2.1.305 は試していません。古い版ではこのキーが無視され、終了コードによる動作になります。

## 開発

```bash
bash tests/test-guard.sh    # ガード、パック、設定 (並列に走る。GUARD_TEST_JOBS で数を変えられる。最大 8)
bash tests/test-verify.sh   # 検証ループ
bash tests/test-check-deps.sh  # セッション開始時の依存の確認
bash tests/test-check-enabled.sh  # プロジェクトがプラグインを外すときの警告
bash tests/test-chain.sh  # サンドボックスの除外コマンドへの連結
bash tests/test-pr-title.sh  # PR のタイトルのプレフィックス
bash tests/test-defaults.sh  # plugin.json の default とフック側の既定が一致するか
bash tests/test-pre-push-review.sh  # push の前のレビューのフック
bash tests/test-check-legacy.sh  # 古いプラグインが有効なままのときの警告
bash tests/manual-check-onfailure.sh  # ログイン済みの claude が要る。CI では流さない
bash tests/manual-check-multiple.sh  # ログイン済みの claude が要る。CI では流さない
```

ガードの判定を変えるときは、先に `tests/test-guard.sh` にケースを足します。

## ライセンス

MIT
