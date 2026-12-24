# code-guard

[English](README.md)

Claude Code が危ない操作をしそうなときに止め、終える前の検証と push 前のレビューを促すプラグインです。

```mermaid
flowchart LR
    A["Claude が操作する"] -->|ガード| B["応答を終える"]
    B -->|検証ループ| C["git push する"]
    C -->|レビューの促し| D["push される"]
```

| いつ | 何が起きるか |
|---|---|
| コマンドやファイルの操作の前 | [ガード](#止めるもの)が、危ない操作を止めるか、確認を出す |
| ファイルを変えて応答を終えるとき | [検証ループ](#検証ループ)が、`.claude/verify.sh` を走らせる |
| Claude が `git push` するとき | 各コミットの最初の push を止め、[レビュー](#レビューと-push-の前の促し)を求める |

詳しい規則は [docs/spec.md](docs/spec.md) にあります。

## 導入

シェルで次を実行し、新しくセッションを始めます。

```bash
claude plugin marketplace add https://github.com/103kaz/claude-code-guard.git
claude plugin install code-guard@claude-code-guard
```

- 必要なもの: bash 3.2 以上、`jq`、`perl`。対象は macOS と Linux です。
- デスクトップ版の手順、確かめ方、更新、削除は [docs/setup.ja.md](docs/setup.ja.md) にあります。

## 最初にやること

導入しただけで、ガードとレビューの促しは動きます。検証ループは、次の準備が要ります。

1. 使うプロジェクトで `/code-guard:setup-verify` を実行し、`.claude/verify.sh` を作る。
2. 中身を読み、[ターミナルで承認する](#検証ループ)。

動いているかの確かめ方は [docs/setup.ja.md](docs/setup.ja.md#動いていることを確かめる) にあります。設定を変えるときは[設定](#設定)を見てください。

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

### パックが対象にしていないもの

パックは 4 つのツールの一部の操作だけを見ます。クラウドや CLI を網羅していません。たとえば `aws` と `az` の削除やデプロイを判定するパックはありません。

足りない分は、Claude Code の権限設定 (`~/.claude/settings.json`) に足します。次は例です。

```json
{
  "permissions": {
    "deny": ["Bash(aws s3 rm *)", "Bash(az group delete *)"],
    "ask": ["Bash(aws cloudformation deploy *)"]
  }
}
```

`aws --profile prod s3 rm ...` のようにオプションが間に入る形は、上の規則に一致しません。`Bash(aws * s3 rm *)` のような規則も足してください。権限の規則はコマンドの文字列で判定するので、書き方を変えると一致しないことがあります。

## 検証ループ

ファイルを変えたまま応答を終えようとしたとき、プロジェクトに `.claude/verify.sh` があれば走らせます。

| 状態 | 動き |
|---|---|
| 成功 | そのまま終わる |
| 失敗 | 出力の末尾 80 行を Claude に返し、直させる |
| 1 回の中で `verify_max_retry` 回 (既定 3) 失敗 | ユーザーに知らせて通す |
| `verify.sh` が無い | 走らせない。セッションにつき 1 回知らせる |
| 未承認 | 走らせない。セッションの開始時と、ターンの終わりに 1 回知らせる |

### verify.sh の承認

クローンしたリポジトリの `verify.sh` は他人が書いたコードなので、承認した内容のときだけ走らせます。

1. `.claude/verify.sh` を作る (`/code-guard:setup-verify`)。
2. ターミナルで次を実行する。ファイルの全体と SHA-256 が表示される。

   ```bash
   bash <プラグインのディレクトリ>/scripts/trust-verify.sh [プロジェクトのディレクトリ]
   ```

3. 中身を確かめて `yes` と打つ。

- ファイルを変えると承認は外れます。
- 承認が及ぶのは `verify.sh` 自身だけです。それが呼ぶファイル (`make`、`npm test`) には及びません。
- pre-push や CI から同じ検査を呼ぶ方法は [docs/setup.ja.md](docs/setup.ja.md#検証を-pre-push-や-ci-からも呼ぶ) にあります。

## レビューと push の前の促し

| 使うもの | 内容 |
|---|---|
| `/code-guard:review-loop` | ブランチの差分をレビューして直し、指摘が出なくなるまで繰り返す。その周の修正がすべて軽度なら、再レビューせず検証だけで終える。各周で、承認済みの `verify.sh` を走らせる |
| `/code-guard:doc-code-consistency` | 文書と実装を照合する |
| `git push` のフック | 各コミットの最初の push を止める。止めた後にレビューのループが走れば、再試行を通す |

- 同じコミットで Claude がレビューのループを呼び済みなら、単純な push は止めません。ループが終わった時の作業ツリーの中身 (ループの直しを含む) を、そのまま 1 コミットにしたときも同じです。
- 促しは、設定の `pre_push_review` を `false` にすると切れます。スキルには影響しません。
- 通す条件の例外は [docs/spec.md](docs/spec.md#push-の前のレビューの促し) にあります。

## 設定

全項目に既定値があるので、設定しなくても動きます。`/plugin` の設定の画面で変えます。読まれるのはユーザーと managed の settings だけで、プロジェクトごとの上書きはできません。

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

## code-loops からの移行

別プラグインだった code-loops (0.3.8 まで) と code-workflow の機能は、0.8.0 から code-guard に入りました。両方をアンインストールして `code-guard@claude-code-guard` を入れ、`pre_push_review` などの設定をこちらで設定し直します。手順は [CHANGELOG.md](CHANGELOG.md) の 0.8.0 にあります。古いものが有効なままだと、同じフックが二重に動くので、セッションの開始時に警告します。

## 動作を確かめた版

Claude Code 2.1.293 で開発しています。フックの `onFailure: "block"` は 2.1.295 以降の機能で、2.1.306 で確かめました。古い版ではこのキーが無視され、終了コードで動きます。詳しくは [docs/spec.md](docs/spec.md) の「決めていないこと」の節にあります。サンドボックスとの併用は [docs/setup.ja.md](docs/setup.ja.md#サンドボックスとの併用) にあります。

## 開発

テストは `tests/` の `test-*.sh` です。一覧と流し方は [.claude/CLAUDE.md](.claude/CLAUDE.md) にあります。ガードの判定を変えるときは、先に `tests/test-guard.sh` にケースを足します。

## ライセンス

MIT
