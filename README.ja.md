# code-guard

[English](README.md)

Claude Code に、危ない操作を止めるハーネスを足すプラグインです。

- ガード: フックで、危ない操作を止めるか、確認 (ask) に回します。
- 検証ループ: 応答を終える前に、プロジェクトの `.claude/verify.sh` を走らせます。`/code-guard:setup-verify` で作れます。
- レビュー: `/code-guard:review-loop` が差分をレビューして直し、`/code-guard:doc-code-consistency` が文書と実装を照合します。フックが、各コミットの最初の push の前にレビューを求めます。

詳しい規則は [docs/spec.md](docs/spec.md) にあります。

## 導入

シェルで次を実行し、新しくセッションを始めます。

```bash
claude plugin marketplace add https://github.com/103kaz/claude-code-guard.git
claude plugin install code-guard@claude-code-guard
```

- 必要なもの: bash 3.2 以上、`jq`、`perl`。対象は macOS と Linux です。
- デスクトップ版の手順、確かめ方、更新、削除は [docs/setup.ja.md](docs/setup.ja.md) にあります。

## 止めるもの

判定は 2 種類です。block は exit 2 で止め、承認しても通りません。ask はユーザーに確認の画面を出します。どちらでもないものは通します。

### 中核のルール (外せません)

| 分類 | block | ask |
|---|---|---|
| 守るブランチ | `main` などへの push | 空のリモートへの初回 push |
| push の形 | `--no-verify`、`--mirror`、守るブランチの削除 | force push、リモートのブランチとタグの削除 |
| フックの回避 | `core.hooksPath` の変更、`commit --no-verify` | |
| 機密値 | `.env`、`*.tfvars`、`*.pem`、`~/.ssh`、認証情報の読み出し | 文字列を組み立てて名前を作るコマンド |
| ハーネス | `~/.claude` の settings とフック、`.githooks` の書き換え | `.claude/hooks`、`.github/workflows` の書き換え |
| 取得したコード | `curl ... \| sh` | `bash -c "$(curl ...)"`、`eval` |
| 消す操作 | ルートやホームへの `rm -r` | `git clean`、`reset --hard`、`branch -D`、`rm -r` |
| マシンの設定 | | `sudo`、`crontab`、`defaults write` |

- 守るブランチはブランチ名で判定します。一時リポジトリでも、`main` への push は止まります。push を試すときは作業ブランチを使います。
- コミットメッセージや PR 本文に書いただけの文字列は、判定しません。
- 全項目と判定の条件は [docs/spec.md](docs/spec.md) にあります。

### ほかのガード

- ファイルのツール: Read と Grep は機密値のファイルを block します。Edit と Write は `*.tfvars` と `.git/config` を block し、`~/.claude` と `.claude/settings*` を ask します。
- MCP ツール: 削除、デプロイ、公開、マージ、ブランチへの書き込みを表す名前と、データを変える SQL は ask です。守るブランチへの書き込みは block です。
- サンドボックスの除外コマンド: `sandbox.excludedCommands` のコマンドに `&&` や `;` でつなぐと失敗するので、block して 1 コマンドずつに分けるよう返します。
- PR のタイトル: `pr_title_prefixes` を設定したときだけ、`feat:` などで始まらないタイトルを block します。

### パック

既定ではすべて有効です。方針が運用に合わないときに外します。パックを外しても、機密値の読み出しは中核で止まります。

| パック | 主な判定 |
|---|---|
| `github` | block: `gh repo delete`、`gh secret set`、`gh pr merge --admin`。ask: `gh pr merge`、`gh workflow run` |
| `terraform` | block: `destroy`、`-auto-approve`。ask: 保存した plan の `apply`。編集した `.tf` を `terraform fmt` で整える |
| `gcp` | block: ディスクやプロジェクトの削除、Secret Manager の値の出力 |
| `cloudflare` | block: `wrangler` の deploy / delete / secret の変更 |

## 検証ループ

ファイルを変えたまま応答を終えようとしたとき、プロジェクトに `.claude/verify.sh` があれば、Stop フックが走らせます。

- 失敗したら、出力の末尾 80 行を Claude に返します。1 回の中で `verify_max_retry` 回 (既定 3) 失敗したら、ユーザーに知らせて通します。
- `.claude/verify.sh` が無いときは、ループは動きません。セッションにつき 1 回、そのことを知らせます。
- 雛形は `/code-guard:setup-verify` で作れます。

クローンしたリポジトリの `verify.sh` は他人が書いたコードなので、あなたが承認した内容のときだけ走らせます。中身を読んだうえで、ターミナルで承認します。

```bash
bash <プラグインのディレクトリ>/scripts/trust-verify.sh [プロジェクトのディレクトリ]
```

- ファイルの全体と SHA-256 を表示し、`yes` と打ったときだけ承認します。ファイルを変えると、承認は外れます。
- 承認するまでは走らせず、セッションの開始時と、ターンの終わりに 1 回、知らせます。
- 承認が及ぶのは `verify.sh` 自身だけです。それが呼ぶファイル (`make`、`npm test`) には及びません。
- pre-push や CI からも同じ検査を呼ぶ方法は、[docs/setup.ja.md](docs/setup.ja.md#検証を-pre-push-や-ci-からも呼ぶ) にあります。

## レビューと push の前の促し

- `/code-guard:review-loop` は、ブランチの差分をレビューして直し、指摘が出なくなるまで繰り返します。各周で、承認済みの `.claude/verify.sh` を走らせます。
- `git push` のフックは、各コミットの最初の push を止めます。止めたあとにレビューのループが走ったら、再試行を通します。そのコミットでレビューのループをすでに呼んでいれば、止めません (利用者がスラッシュコマンドで呼んだ分は数えません)。止めないのは、`cd <移り先> &&` と今のブランチを送る単純な push だけのコマンドで、各語はそのまま書くか、全体を引用符で包んだものに限ります。ただし、ブランチ名 (refspec) を引用符で包んだ push は止めます。レビューを呼んだ後に足したコミット (直しのコミットを含む) には、この扱いはありません。ただし、フックが一度止めた後にレビューのループが走った場合は、その上に足した直しのコミットを一度だけ通します。記録するのはセッションの作業フォルダの HEAD なので、そこから別のリポジトリをレビューした場合も、作業フォルダ側のコミットがレビュー済みになります。規則は `scripts/pre-push-review.sh` の先頭のコメントにあります。
- オプション `pre_push_review` (既定は有効) で、この促しを切れます。スキルには影響しません。

## code-loops からの移行

別プラグインだった code-loops (0.3.8 まで) と code-workflow の機能は、0.8.0 から code-guard に入りました。両方をアンインストールして `code-guard@claude-code-guard` を入れ、`pre_push_review` などの設定をこちらで設定し直します。手順は [CHANGELOG.md](CHANGELOG.md) の 0.8.0 にあります。古いものが有効なままだと、同じフックが二重に動くので、セッションの開始時に警告します。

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
- ガードはシェルを構文解析しません。読み切れない形は、判定せずに ask に回します。[既知の制限](CHANGELOG.md#known-limits)を参照してください。
- Grep は、対象の `path` が機密値のファイルのときだけ止めます。ディレクトリを検索して結果に機密値が混ざる場合は止められません。
- 検証ループは Claude に直させる仕組みで、強制ではありません。`verify.sh` を通さずに終える方法は残ります。
- リポジトリ側でプラグインを外せます。[次の節](#リポジトリがプラグインを外すとき)を見てください。

## リポジトリがプラグインを外すとき

プロジェクトの `.claude/settings.json` の `enabledPlugins` は、ユーザーの設定より優先されます。クローンしたリポジトリがプラグインを外していても、外されたプラグインはフックを動かさないので、code-guard 自身では気づけません。

気づくための SessionStart フック (`scripts/check-enabled.sh`) の登録は、[docs/setup.ja.md](docs/setup.ja.md#リポジトリがプラグインを外すとき) にあります。

## 動作を確かめた版

Claude Code 2.1.293 で開発しています。フックの `onFailure: "block"` は 2.1.295 以降の機能で、2.1.306 で確かめました。古い版ではこのキーが無視され、終了コードで動きます。詳しくは [docs/spec.md](docs/spec.md) の「決めていないこと」の節にあります。サンドボックスとの併用は [docs/setup.ja.md](docs/setup.ja.md#サンドボックスとの併用) にあります。

## 開発

テストは `tests/` の `test-*.sh` です。一覧と流し方は [.claude/CLAUDE.md](.claude/CLAUDE.md) にあります。ガードの判定を変えるときは、先に `tests/test-guard.sh` にケースを足します。

## ライセンス

MIT
