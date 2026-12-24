# code-guard 仕様 (v1)

Claude Code のプラグイン `code-guard` の仕様。Claude Code にハーネスを組み込む。ハーネスは、Claude Code が実行しようとする危ない操作をフックで止める仕組み。ループは、ファイルを変えたまま応答を終えようとしたらプロジェクトの検証を走らせる検証ループ。差分のレビューを回す `review-loop` と文書と実装の照合 `doc-code-consistency`、各コミットの最初の push の前にレビューを求めるフックは、0.3.0 で別プラグイン code-loops に分けたが、0.8.0 でここに戻した (code-loops は閉じた)。

## 決まっていること

| 項目 | 決定 |
|---|---|
| リポジトリ | `103kaz/claude-code-guard` |
| プラグイン名 | `code-guard` (`claude-` で始まる名前は予約されていて使えない) |
| v1 の範囲 | ガードと検証ループ。補助のスキルとして、`setup-verify` (検証ループの雛形)、`review-loop`、`doc-code-consistency`。push の前のレビューの促し (`pre_push_review`) |
| 中核のルール | 利用者は緩められない。設定で変えられるのは、守るブランチ、パックの有効・無効、検証ループのやり直しの回数など |
| 言語 | Claude に返すメッセージは英語。README は英語と日本語 |
| 依存 | bash 3.2 以上、jq、perl。macOS と Linux。Windows は対象外 |

## 構成

```text
claude-code-guard/
├── .claude-plugin/
│   ├── plugin.json         # メタデータと userConfig
│   └── marketplace.json    # このリポジトリ自体をマーケットプレイスにする
├── hooks/
│   └── hooks.json          # フックの登録
├── scripts/
│   ├── guard-bash.sh       # PreToolUse(Bash)
│   ├── guard-file.sh       # PreToolUse(Read|Edit|Write|MultiEdit|NotebookEdit|Grep)
│   ├── guard-mcp.sh        # PreToolUse(mcp__.*)
│   ├── guard-chain.sh      # PreToolUse(Bash): sandbox の除外コマンドに連結したコマンドを止める
│   ├── pre-push-review.sh  # PreToolUse(Bash): 各コミットの最初の push を止め、review-loop が走ったあとの再試行を通す。review-loop を呼んだ時の HEAD と、レビューした中身のままの 1 コミットは、`cd` と今のブランチの単純な push だけのコマンドなら止めない (pre_push_review)。`record-review.sh done` を見て中身を記録する。記録は ${CLAUDE_PLUGIN_DATA}/pre-push
│   ├── record-review.sh    # PostToolUse(Skill): review-loop を呼んだ時の HEAD を記録する。`done` はループの最後の印で、それ自体は何もしない
│   ├── guard-pr-title.sh   # PreToolUse(Bash): gh pr のタイトルが必須のプレフィックスで始まらないとき止める (pr_title_prefixes)
│   ├── fmt-terraform.sh    # PostToolUse(Edit|Write): .tf を整形
│   ├── verify-loop.sh      # SessionStart (start)、UserPromptSubmit (mark)、Stop。`run` は hook ではなく review-loop が Bash から呼ぶ (承認済みのときだけ今すぐ実行、変更の有無を見ない)
│   ├── trust-verify.sh     # 利用者が実行する: verify.sh の内容 (SHA-256) を承認する
│   ├── check-enabled.sh    # 利用者の settings に登録する SessionStart: プロジェクトの settings が code-guard を外していれば警告する
│   ├── check-deps.sh       # SessionStart: jq / perl が無いときだけ知らせる (止めない)
│   ├── check-legacy.sh     # SessionStart: 旧 code-loops / code-workflow が有効なままなら知らせる (止めない)
│   └── lib/                # 共通の関数 (判定結果の出力、設定の読み込み)
├── skills/
│   ├── setup-verify/
│   │   └── SKILL.md        # /code-guard:setup-verify
│   ├── review-loop/
│   │   └── SKILL.md        # /code-guard:review-loop
│   └── doc-code-consistency/
│       └── SKILL.md        # /code-guard:doc-code-consistency
├── tests/
│   ├── test-guard.sh
│   ├── test-verify.sh
│   ├── test-check-deps.sh
│   ├── test-check-enabled.sh
│   ├── test-chain.sh
│   ├── test-pr-title.sh
│   ├── test-defaults.sh
│   ├── test-pre-push-review.sh
│   ├── test-check-legacy.sh
│   ├── manual-check-onfailure.sh
│   └── manual-check-multiple.sh
├── docs/
│   └── spec.md
├── .github/workflows/
│   └── ci.yml              # PR は ubuntu、main への push は ubuntu と macOS でテストを流す
├── .claude/
│   ├── CLAUDE.md           # このリポジトリで作業するときの決まり
│   └── review/checklist.md # 敵対的レビューの観点 (このリポジトリ用)
├── README.md
├── README.ja.md
├── CHANGELOG.md
├── SECURITY.md
└── LICENSE
```

フックは `"${CLAUDE_PLUGIN_ROOT}"/scripts/...` で参照する。状態は `${CLAUDE_PLUGIN_DATA}` に置き、`${CLAUDE_PLUGIN_ROOT}` には書かない (更新で場所が変わる)。

## ガード

### 判定の種類

| 種類 | 動き | 使う場面 |
|---|---|---|
| block | exit 2 で止め、理由を stderr で Claude に返す。承認しても通らない | 確実に危ない操作 |
| ask | `permissionDecision: "ask"` を返し、ユーザーに確認の画面を出す | 正当な用途がある操作、誤検知がありうる判定 |
| 通す | 何も出さずに exit 0 | それ以外 |

1 つのコマンドが複数の判定に当たったときは、block を優先する。ask の理由は連結して最後に 1 回だけ出す。

block を `permissionDecision: "deny"` ではなく exit 2 にするのは、フックが壊れたときに止める側へ倒すためだ。公式ドキュメント (hooks の「Exit code 2」「PreToolUse decision control」) によると、PreToolUse で exit 2 にすると、stderr が deny の理由と同じ経路で Claude に届く。一方 deny は exit 0 で JSON を出す形なので、JSON が壊れるとフックの失敗 (non-blocking error) になり、ツールは実行される。exit 2 は、stdout の JSON が壊れていても止まる。ファイルのツール (Read など) の block も exit 2 にそろえる。

Claude Code 2.1.295 以降には、フックの `onFailure: "block"` がある。フックが起動できない、時間切れ、0 と 2 以外の終了コードのときに、操作を止める設定だ。ガードのフックにはこれを付け、動作を確かめた最低の版を README に書く (2026-10-24 に 2.1.306 で `tests/manual-check-onfailure.sh` により確かめた。exit 1、時間切れ、起動できない (exit 127) のどれでも止まり、`onFailure` なしの exit 1 は止まらない。2.1.295 から 2.1.305 は試していない)。

block の理由には、Claude が回避策を探さず、人間が実行するコマンドをユーザーに示すよう書き添える。

```text
BLOCKED by code-guard: reading secret files (.env, *.tfvars, *.tfstate, keys) is not allowed.
This is a policy block, not a hook failure. Do not retry it another way (another command, a script, python). Tell the user why it was blocked and give them the command to run themselves.
```

### 依存が無いとき

jq が無いとフックの入力を読めない。そのときは、そのフックが受け持つ操作をすべて block し、jq の入れ方を返す (迷ったら止める)。perl も同じ扱いにする。

これとは別に、セッションの開始時 (SessionStart) に `scripts/check-deps.sh` が jq と perl を調べ、足りないものの名前と入れ方を文脈に出す。両方あるときは何も出さず、止めない (常に exit 0)。ガードが初めて動いた時点で全部が止まる前に気づくための知らせで、判定はガード側が行う。

### 中核のルール (Bash)

設定で外せない。

| 分類 | block | ask |
|---|---|---|
| 守るブランチ | 守るブランチへの push (初回を除く)。守るブランチにいて引数なしの `git push`、`heads/main` (`refs/` を省いた形)、`cd` / `pushd` や `GIT_DIR=` で移った先のリポジトリでの push も含む。`:` だけ (一致するブランチをすべて push) とワイルドカードの refspec。守るブランチの削除 | 空のリモートへの初回 push |
| push の形 | `--no-verify`、`--mirror`、`--prune`、`--all`。削除先を読めないリモートブランチの削除 (変数、コマンド置換、グロブ、ブレース。xargs などは、削除の指定がコマンドに書かれた場合) | force push (`+` で始まる refspec を含む)。リモートのブランチとタグの削除 (`--delete`、`-d`、`:` で始まる refspec) |
| フックの回避 | `core.hooksPath` の変更、`git -c` と `--config-env`、`GIT_CONFIG_*`、alias と include の設定、core / alias / include のセクションの削除と名前の変更 (`--remove-section` と新しい書式の `remove-section`)、`HOME=` / `XDG_CONFIG_HOME=` を変えて git を動かすこと、`~/.gitconfig` と `~/.config/git/config` の書き換え、commit / merge / rebase などの `--no-verify` と `commit -n` | |
| 機密値 | `.env` と `.env.*` (サンプルを除く)、`*.tfvars`、`*.tfstate`、`*token*.txt`、`*.pem`、`*.key`、`~/.ssh`、署名資産 (`*.p8`、`*.p12`、`*.mobileprovision`、`AuthKey_*`)、サービスアカウント鍵、CLI の認証情報 (`~/.aws`、`~/.config/gcloud`、gh のトークン、`~/.kube`、`~/.docker`、`~/.netrc` など)、git の資格情報 (`~/.git-credentials`、`~/.config/git/credentials`、`git credential fill` / `get`)、キーチェーンの値。名前の直前がリダイレクト (`<`)、`rev:`、`--opt=` の形 (terraform に渡すだけの `-var-file=` は除く) と、展開するとこれらの名前になるグロブやブレース展開 (`.en?`、`.e{n,x}v`、`--include=*.tfvars`) も含む。名前は大文字小文字を区別せずに比べる (macOS の既定のボリュームでは `.ENV` で `.env` が読める)。ただし先頭だけ大文字の `.Key` は JSON のフィールド (`jq '.Item.Key'`) によくあるので止めない。グロブは区別して比べる (bash がディスク上の名前と区別して照らすため)。`*`、`*.*`、`.*` だけの語は、いまのディレクトリで実際に展開して、機密値の名前が混ざるときだけ止める (`cd` した先は見ない) | 文字列を組み立てるコマンド (`printf`、`rev`、`tr`、`base64 -d`、`xxd -r`、`echo -e`) を中に持つコマンド置換 (`cat $(printf .e%snv)`。コマンド名は大文字小文字を区別せず、`/usr/bin/printf` のようなパス付きや `"printf"` のような引用符付きも含む。変数への代入 `x=$(...)` と、git commit / tag と gh pr / issue のメッセージの値 `-m "$(...)"` は除く) |
| ハーネス | `~/.claude` の settings とフック、`.claude/settings*`、`.githooks`、`.git/config`、`.git/hooks` (`.git/modules/` の下の入れ子のサブモジュールも)、プラグインの置き場所 (`~/.claude/plugins`) の Bash での書き換え。`CLAUDE_CONFIG_DIR` があれば、その下の同じものも (値 (大文字小文字を問わず、パスの先頭だけ、引用符で包んでも。HOME の下なら `~/`・`$HOME/`・`${HOME}/` からの綴りも) と、ディレクトリがあればその実パス、`$CLAUDE_CONFIG_DIR` / `${CLAUDE_CONFIG_DIR}` / `${CLAUDE_CONFIG_DIR:-…}` の書き方。書き方のほうは変数が無くても見る。Edit などは、書き込み先の存在するいちばん近いディレクトリを実パスにしても比べる)。書き換えに数えるのは、リダイレクト、`sed` / `perl` / `ruby` の `-i`、`awk -i inplace`、`rm` / `mv` / `cp` / `tee` / `chmod` (`+x` だけは除く) / `ln` / `truncate` / `install` / `dd` / `rsync`、`curl -o` / `-O`、`wget -O`、`git checkout` / `restore` / `apply` / `am`。`cd` / `pushd` の後の相対パスは、移った先のパスとして読む。パスの中の `//` は `/` と同じに扱う。保護パスかどうかは書き込み先だけで見る: リダイレクトは `>` の直後、`cp` / `install` / `rsync` は最後の引数 (`find -exec ... \;` の `\` と `#` のコメントは除く。引用符・`\`・`$`・末尾の `+`・`-t` / `--target-directory`、最初の引数より後ろのオプション (値を取るかもしれない) があって宛先を確実に読めないときは、引数の全部)、`ln` を含む他の書き込みのコマンドは引数のどれでも (リンクの向き先を保護パスにして、後でリンク越しに書けるため)。したがって `cp ~/.claude/settings.json .` のようなコピー元や、`awk '$1 > 3'` の比較の `>` は止めない。`> $f` のように書き込み先を読めないリダイレクトは、区間の全体を見る | プロジェクトの `.claude/hooks`、`.claude/verify.sh`、`.github/workflows` の Bash での書き換え |
| 取得したコードの実行 | `curl` / `wget` の出力をシェル (`/bin/sh` のようなパス、`env` / `sudo -E` / `command` を挟む形を含む) やインタプリタ (`python`、`perl`、`ruby`、`node`、`deno`、`bun`、`php`、`lua`、`osascript`) に渡すパイプ。シェルはパイプの何段後でも、インタプリタは curl のすぐ次の段 (間に `tee` / `cat` だけを挟む形を含む。`\| python3 -m json.tool` も含む) か、後ろの段で標準入力からプログラムを読む形 (引数なしか `-`) | プロセス置換、`bash -c "$(curl ...)"`、`eval "$(curl ...)"` |
| 消す操作 | ルートやホームを対象にした `rm -r` (対象のどの位置でも。`--` や `--recursive` の後も) | ビルドの生成物でないディレクトリの `rm -r`、`git clean`、`reset --hard`、`restore`、`checkout --` と `checkout <rev> -- <path>`、`stash drop`、`branch -D`、`xargs rm`、`find -delete` と `find -exec rm`、戻せなくする git の操作 (`reflog expire`、`gc --prune=now`、`filter-branch`、`filter-repo`、`update-ref -d`、`prune`)、外へ出す・消す操作 (`npm publish`、`kubectl delete`、`docker system prune` / `buildx prune` と `volume rm`。`--dry-run` を除く。`npm -w x publish` や `kubectl -n x delete` のように、前置きのオプションがあっても見る)、ディスクを壊す操作 (`dd of=/dev/…` (`/dev/null` などを除く)、`mkfs`、`wipefs`、`/` を対象にした `chmod -R` と `chown -R`) |
| マシンの設定 | | `sudo`、`launchctl` の登録、`crontab` (`-l` を除く)、`defaults write` / `delete` |

コミットメッセージや PR 本文 (`-m`、`--body`、heredoc の本文) に書いただけの文字列は判定から除く。`bash -c` や `eval`、python などを含むコマンドでは除かない。ダブルクォートの値と引用符の無い heredoc の本文のうち、`$(...)` やバッククォートを含むものは実行されるので除かない。

`git push` の refspec の規則 (`:` で始まる、`:` だけ、ワイルドカード、ブレース展開と `$@` / `$*`) は、引用符を外した文字列で判定する。このため、文字を探すだけ、表示するだけのコマンド (`grep -n "git push *" f`) が push に読めてしまう。

#### 探す・表示するだけのコマンド (許可リスト)

次の条件をすべて満たすときだけ、引用符の中の文字列を空にしてから判定する (`lib/blank-printed.pl`)。1 つでも外れたら、前と同じ文字列で判定する。

| 項目 | 条件 |
|---|---|
| コマンド全体 | `grep` `egrep` `fgrep` `rg` `ag` `echo` `printf` `head` `tail` `wc` `ls` `cat` の区間を、`&&` `\|\|` `;` `\|` でつないだものだけ |
| 引数 | ふつうの語 (英数字と `_ . / : = , @ % + -`) か、引用符の文字列 |
| 二重引用符の文字列 | `$`、バッククォート、エスケープ (`\` と、直後が `$` `` ` `` `"` `\` 改行の組) を含まない |
| 単一引用符の文字列 | 中身は何でもよい (シェルは、中を展開しない) |
| `-` で始まる語 | シェルが渡す語 (引用符を外した後。`--p'r'e` は `--pre`) で見て、引用符のない短いオプションの連なり (`-n`、`-rn`、`-e`) だけ認める |

- `-` で始まる語を一律に絞るのは、`rg` の `--pre` `--pre-glob` `--hostname-bin` や `ag` の `--pager` がプログラムを実行し、`ag` は略称 (`--pa`、`--p`) も効くため。オプション名の拒否リストでなく、長いオプションと引用符で書いたオプションを認めない形にした。
- `echo` と `printf` の引数は文字列なので、`-` で始まる引用符の文字列 (`"- 項目"`) も認める。ただし `printf` の、`-` で始まり `v` を含む語 (`-v`、`"-v"`、`-vx`) は認めない。`printf -v` は、変数名の添字の中のコマンド置換を実行する。
- 引用符のない言及 (`echo git push *`) は、前と同じく判定する。

#### ssh の形

`ssh <ホスト> '<コマンド>'` は、作業ログを別のマシンへ書き足すコマンドの文面が、push と読まれないようにするために認める。

- ホストは、英数字と `_ . @ -` の 1 語で、先頭は `-` 以外。単一引用符は 1 組だけ。
- 引用符の中身を、上と同じ許可リストで調べる。通れば、中身の引用符の文字列を空にする。
- この形では、区間に `mkdir` (引数はほかの区間と同じ規則) を足す。パスには `~` と ASCII 以外の文字を認める。
- 区間の引数の後に、`>` か `>>` とパス 1 つのリダイレクトを 1 つ認める。
- 中身が 1 つでも許可リストを外れると、全体を前と同じ文字列で判定する。

#### 空にしないもの

次を含むコマンドは、空にしない。拒否リストでなく許可リストにしたのは、一覧に無い実行手段に引用符の中身が渡って、止めるべき push が通るのを防ぐため。

- `$(...)`、バッククォート、`<(...)` `>(...)`、`#`、`$'...'`、改行、単独の `&`
- リダイレクト (ssh の形の中の 1 つを除く)、ワイルドカード
- 長いオプションと、引用符で書いたオプション
- 一覧に無いコマンド (別のシェル、`parallel`、`awk`、`xargs`、ssh の形でない `ssh` など)

#### 標準入力から読むシェル

シェルが標準入力からプログラムを読む形は、引用符の中の文字列が実行される。

- 対象: `| bash`、`| sh -s`、`| bash -`、`| bash /dev/stdin`、`| sudo bash`、`| source /dev/stdin`、`bash <<< "..."`、`bash < <(...)`。シェルの前に、オプション、リダイレクト、括弧、`VAR=x`、`env` / `time` / `xargs` などのラッパー、引用符で書いた名前があってもよい。
- 扱い: git の規則を読む前に、引用符の中の文字列を 1 つずつ行として足し、引用符を外したコマンド全体も足す (`\n` は改行にする。判定は `lib/stdin-shell.pl`)。
- 足さないもの: スクリプトや `-c`、`-n` を渡したシェル (`| bash script.sh`) と、表示するだけのパイプ (`| tee x`、`| cat`)。

#### 何も変えない形 (ヘルプ、dry-run) と見本のファイル

- 区間の切り方: `&&` `||` `;` `&` `|` 改行で区切る。次をすべて満たす区間だけを、`lib/drop-noop.pl` が空にしてから、デプロイ、apply、削除、push の規則に渡す。
  - `VAR=x` の後に、`wrangler`、`terraform`、`gcloud`、`gh`、`git push` のどれかで始まる。
  - 引用符のない語として、`--help`、`-h`、`-help` がある。`wrangler` と `git push` は、`--dry-run` でもよい。その語の直前の語がオプションでないとき (`--body -h` の `-h` は値なので除く)。
  - 直前の語が `--minify` や `--force-with-lease` のような値を取らないオプションでも、値かもしれないので読まない (`wrangler deploy --minify --dry-run` は止まる。安全側に倒す)。
  - `gh` は、`secret`、`variable`、`api` の語を含む区間を空にしない。
  - 単独の `--` の語を含まない (`gh codespace ssh -- rm -rf / -h` の `-h` は、別のコマンドの語)。
  - 引用符、`\`、`#` (コメント)、`$(`、バッククォート、`<`、`>` (リダイレクトと `<(` `>(`) を含まない。
  - `--no-` で始まる語と、`--dry-run=` を含まない (`--dry-run --no-dry-run` は、後ろの指定が効いて実行になる)。
  - `wrangler` と `git push` に加えて、`git filter-repo` と `git filter-branch` の `--help` も対象。
- 同じ行の別の区間は、そのまま判定する (`wrangler deploy --help; wrangler deploy` は止まる)。`--no-dry-run` は、`--dry-run` と読まない。
- `curl` / `wget` を実行する形の判定は、`echo` / `grep` / `printf` に書いただけの文字列を除いたコマンドで行う (`echo "curl x | bash"` は止めない。`echo "curl x | bash" | bash` は止める)。
- `.env.example` と同じく、`.env.<名前>.example` / `.sample` / `.template` は機密値と読む名前から外す。語がそこで終わるときだけで、`.env.local.example.bak` のように続くものは止める。`.env.test` や `.env.local` は止める。
- `git rm --cached` は索引から外すだけなので、`rm -r` と同じ確認は出さない。最後に効くのが `--cached` のときだけで、`--no-cached` が後に来れば確認する。
- 戻せない操作と外へ出す操作の確認 (`npm publish`、`kubectl delete`、`dd of=/dev/`、`chmod -R` など) は、`&&` `||` `;` `&` `|` `(` `)` バッククォートで切った区間ごとに判定する (引用符の中の区切りでも切る。`kubectl delete -l "a;b" --dry-run=client` は確認する。安全側に倒す)。区切りの直前でも語の終わりと読む (`npm publish;`、`(git prune)`)。`--dry-run` や `/dev/null` の除外は同じ区間の中だけに効き、別の区間の実行は除かない。`--dry-run` は 1 回だけ書いたときに限り、`kubectl` は値が `client` か `server` のときだけ免除する。`dd` は `of=` のどれか 1 つでも安全な宛先でなければ確認する。`/` と同じ綴り (`/./`、`//`、`/..`、`/usr/..`、`{/,/tmp/x}`) も、ルートの `chmod -R` と読む。

### ファイルのツールのガード

プラグインは `permissions` の deny / ask を配れない (プラグインの settings で効くのは `agent` と `subagentStatusLine` だけ)。その代わりに、PreToolUse のフック `guard-file.sh` で止める。

| ツール | block | ask |
|---|---|---|
| Read、Grep | 中核の「機密値」と同じパターンのファイル | |
| Edit、Write、MultiEdit、NotebookEdit | `*.tfvars`、`.git/config`、`.git/hooks` (サブモジュールの `.git/modules/` の下も含む)、`~/.gitconfig`、`~/.config/git/config` | `~/.claude` の下、`CLAUDE_CONFIG_DIR` があればその下、`.claude/settings*`、`.claude/hooks`、`.claude/verify.sh`、`.githooks`、`.github/workflows` |

Grep は、対象の `path` が機密値のファイルのときだけ止める。ディレクトリを検索して結果に機密値のファイルが混ざる場合は止められない。この限界は README に書く。

Glob はファイル名を返すだけなので対象にしない。

### sandbox の除外コマンドへの連結のガード

`sandbox.excludedCommands` に載るコマンドは、コマンド全体がそれ 1 つのときだけ sandbox の外で動く。`&&`、`||`、`;`、`|`、改行でつなぐと sandbox の中で動き、`.git` への書き込みや `gh` の呼び出しが失敗する。PreToolUse(Bash) のフック `guard-chain.sh` が、失敗する前に block する (exit 2。理由は、連結せず 1 コマンドずつ別の呼び出しにするよう返す)。

同じフックは、`git -C <dir> push` のように、git とサブコマンドのあいだにグローバルオプション (`-C`、`-c`、`--git-dir`、`--work-tree`、`--namespace`、`--exec-path=<path>`、`--super-prefix`、`--attr-source`、`--config-env`、`--no-pager`、`-p` / `--paginate`、`-P`、`--no-optional-locks`、`--no-advice`、`--no-lazy-fetch`、`--bare`、`--no-replace-objects`、`--literal-pathspecs`。一覧に無いものと `-C` に連結した値は見ない。セグメントの先頭の `git` だけを見る) が入った形も止める。除外パターン (`git push *`) は git の直後にサブコマンドが来る形にしか一致せず、この形は sandbox の中で動いて失敗するため。オプションを外した形がパターンに一致するときだけ止め、オプションを付けずにリポジトリのディレクトリで実行するよう返す。

### PR タイトルのプレフィックスのガード

`pr_title_prefixes` が空のあいだは何もしない。1 つ以上あると、PreToolUse(Bash) のフック `guard-pr-title.sh` が、`gh pr create` / `gh pr edit` の `--title` / `-t` (`--title=` も) を `lib/pr-title.pl` で読み、`<プレフィックス>:`、`<プレフィックス>(scope):`、`<プレフィックス>!:` のあとに空白が続く形で始まらなければ止める (exit 2。理由は、合うプレフィックスで打ち直すよう返す)。タイトルを渡していない、`$` や バッククォートで始まる、単語に分けられない (閉じていない引用符)、値を連結した短いオプション (`-tbad`、`-ft bad`) のときは通す。`--title` が 2 回あるときは最初の値を判定する。heredoc の本文は取り除いてから読み、`gh` はコマンドの位置 (先頭、`&&` `||` `;` `|` の後、`VAR=x` / `sudo` / `env` / `command` / `time` / `nohup` / `exec` / `nice` の後) にあるものだけを数える。`onFailure` は付けない (読めなければ通す、スタイルの補助)。

`gitleaks dir` / `gitleaks directory` / `gitleaks file` / `gitleaks detect --no-git` は、gitignore 済みの機密ファイルまで読むので、`guard-bash.sh` の中核で block する (理由は `gitleaks git --redact` を使うよう返す)。メッセージの値 (`git commit -m` など) に書いた文字列は見ない。

| 項目 | 仕様 |
|---|---|
| 読む設定 | `~/.claude/settings.json` (`CLAUDE_CONFIG_DIR` があれば `$CLAUDE_CONFIG_DIR/settings.json`)、プロジェクトの `.claude/settings.json` と `.claude/settings.local.json`。`sandbox.enabled` は後のファイルが優先、`excludedCommands` は全部を合わせる |
| 区切り | `&&`、`||`、`;`、`|`、改行。引用符 (`'..'` `".."` `$'..'`)、`$(...)`、`$((...))`、バッククォート、コメント、`2>&1` `&>file` `>|file` などのリダイレクト、heredoc の本文は数えない |
| 一致 | 各セグメント全体との照合。パターンの `*` は任意の並び。末尾の ` *` (`git push *`) と `:*` は引数のないコマンド (`git push`) にも一致する。`git` のように 1 語だけのパターンは、その語だけのコマンドにしか一致しない |
| 何もしない | sandbox が無効、パターンが無い、設定や入力が読めない、jq か perl が無い。止める側へ倒さない (使いやすさの補助で、セキュリティのガードではない) |
| 設定 | 外す設定は無い |

限界: 引用符などが閉じておらず最後まで読めないときは、何もしない (止めない)。次の形は見落とす: `$(...)` や `bash -c "..."` の中の連結、環境変数の接頭辞 (`FOO=1 git push && ls`)、サブシェル (`(git push) && ls`)、`if ...; then git add; fi`。除外の照合はハーネスの実装に合わせた推測で、パターンの解釈が違えば食い違う。

### MCP のガード

ツール名に削除・公開・秘密の変更を表す語 (`delete`、`destroy`、`drop`、`purge`、`remove`、`truncate`、`wipe`、`erase`、`deploy`、`publish`、`unpublish`、`rollback`、`secret`) か、ブランチへの書き込みを表す名前 (`merge_pull_request`、`merge_branch`、`push_files`、`push_branch`、`force_push`、ブランチに直接コミットする `create_or_update_file`、`update_file`、`create_commit`、ref を動かす `update_ref`) があれば ask。ブランチに書くツール (`push_files`、`push_branch`、`force_push`、`create_or_update_file`、`update_file`、`create_commit`、`update_ref`、指定したブランチにコミットする `delete_file`、`create_file`、`write_file`、`edit_file`、`commit_files`) は、引数の `branch` か `ref` (入力の入れ子の中も読む。前後の空白と、先頭の `refs/` と `heads/` は外す。空の値は無いのと同じ) が守るブランチなら block (Bash の守るブランチへの push と同じ)。引数が無いときは ask のまま。名前に `push` の語があるツール (`git_push`、`push`) も同じ扱いで (`refspec` は `:` の後ろの行き先を読む)、`branch`、`ref`、`refspec` の引数があるか、名前の最後の語が `push` なら ask (`push_notification` のように最後が別の語で引数も無ければ素通し)。SQL を受けるツール (`query`、`sql`、`execute`、`exec`、`statement`、`statements`、`migration`、`migrations`、`migrate`) で変更系の語 (`drop`、`delete`、`truncate`、`alter`、`update`、`insert`、`replace`、`create`、`merge`、`grant`、`revoke`、`rename`、`upsert`、`call`、`copy`) なら ask。`/* */` と `--` のコメントは外し、語の直後が空白・引用符・括弧の形も見る。引用符や角括弧で囲んだ一語の識別子 (`"update"`、`` `delete` ``、`[create]`) は名前として読み、語に数えない。ほかのツールは、項目名が `sql`、`statement`、`statements`、`stmt` (入れ子の中も。大文字小文字は区別しない) の値だけを、同じ変更系の語の規則で読み、ask (`run` のように名前に語が無いツールも拾うため)。`text`、`message`、`query`、`q` などほかの項目は読まないので、文の形に読める文章は通り、別の名前の項目に入れた SQL も通る (`query` は検索語のことが多い)。名前が読むだけの語 (`get`、`list`、`search`、`read`、`describe`、`fetch`、`find`、`view`、`show`) で始まるツールは、SQL を受けるツールと、名前に書く語 (`or`、`and`、`then`、`create`、`update`、`insert`、`upsert`、`set`、`put`、`write`、`add`、`apply`、`replace`、`save`、`edit`、`modify`、`send`) が混じるもの (`get_or_create`) を除き、入力を見ない。`jq` か `perl` が無いときは、MCP のツールをすべて block する。

### パック

特定のツールに向けた判定。既定ですべて有効にし、`userConfig` で外せる。そのツールを使わない人には当たらないので、有効のままでも害は無い。外すのは、パックの方針 (たとえば terraform の apply を保存した plan ファイルに限る) が自分の運用と合わないとき。

| パック | 判定 |
|---|---|
| `github` | block: `gh secret set/delete`、`gh variable delete`、`gh repo delete`、`gh release delete`、`gh pr merge --admin/--auto`、`gh repo edit --visibility` (`gh api` 経由の公開範囲の変更を外しているのと揃える)、`gh api` の変更系 (リポジトリ設定の経路への単独の呼び出しと、レビューのスレッドを resolve するだけの `gh api graphql -f query='mutation { … resolveReviewThread(input:{threadId:"PRRT_…"}) … }'` は ask。後者は、1 コマンドで、単一引用符のクエリが `resolveReviewThread` の mutation だけのときに限る。他の mutation の混在、`unresolveReviewThread`、他のオプション、展開、連結は block)。レビューのスレッドに返信するだけの `gh api repos/<所有者>/<リポジトリ>/pulls/<番号>/comments/<ID>/replies -f body='…'` も ask。単独のコマンドで、本文が単一引用符の 1 つの値 (改行は可) のときに限る (`-F`、二重引用符、他のオプション、連結は block)。返信の本文は投稿されるだけで実行されないので、中核のルールを含め、`guard-bash.sh` のほかの判定では読まない (形の確認は、前処理で書き換える前のコマンドで行う。語の間は空白かタブだけ)。push の前のフックも、この形のコマンドは止めない。判定は `scripts/lib/reply.sh` で共有する。ask: `gh pr merge`、`gh workflow run`、`gh release create`、`gh gist create` |
| `terraform` | block: `destroy`、`import`、`taint`、`untaint`、`force-unlock`、`state` の変更、plan と apply を 1 コマンドで、apply の `-auto-approve` など。ask: 保存した plan ファイルを指定した `apply`。Edit / Write の後に `terraform fmt` |
| `gcp` | block: ディスク・インスタンス・プロジェクト・ストレージ・SQL インスタンスの削除、`gsutil rm/rb`、Secret Manager の値とアクセストークンの出力 |
| `cloudflare` | block: `wrangler` の deploy / delete / rollback / secret の変更 |

機密値の読み出し (`~/.config/gcloud` など) はパックではなく中核に置く。パックを外しても、機密値は読ませない。

### push の確認

作業ブランチへの `git push` (force 無し) に確認を出すかは、`userConfig` の `confirm_push` で選べる (既定は無効)。守るブランチへの push の block と force push の ask は、この設定によらない。push 先が読めない形 (引数のブレース展開や `$@` / `$*`、`xargs`、`parallel`、`find -exec` から呼ぶ `git push`。コマンド名は大文字小文字を区別しない) も、この設定によらず ask。

### push の前のレビューの促し

PreToolUse(Bash) のフック `pre-push-review.sh` が、各コミットの最初の `git push` を止め、`/code-guard:review-loop` を求める。`pre_push_review` (既定は有効) で切れる。スキルには影響しない。

- 止めた後にレビューのループが走ったら、再試行を通す。
- そのコミットでレビューのループをすでに呼んでいれば、止めない (利用者がスラッシュコマンドで呼んだ分は数えない)。止めないのは、`cd <移り先> &&` と今のブランチを送る単純な push だけのコマンドで、各語はそのまま書くか、全体を引用符で包んだものに限る。ブランチ名 (refspec) を引用符で包んだ push は止める。
- レビューした中身をそのままコミットしたときも、同じ形の push なら止めない。条件は次のすべて。
  - HEAD は、レビューのループを呼んだ時の HEAD に足した 1 コミットで、マージではない (途中のコミットにだけある中身は、比べても見つからないため)。
  - HEAD の中身 (git の tree) が、記録した作業ツリーの中身と一致する。記録するのは、ループの最後に `record-review.sh done` を打った時だけ。呼んだ時の中身は、まだ読んでおらず、直しが要るかもしれないので記録しない。
- `record-review.sh done` は、単独の `bash <パス>/record-review.sh done` の形だけを受ける。コマンド自体は何もせず、`pre-push-review.sh` が見て記録する (サンドボックスの中の Bash からは記録先に書けないため)。その HEAD でループを呼んだ記録が無ければ、何も記録しない。同じ HEAD で打ち直すと新しいもので置き換え、ループを呼び直すと消す。
- スキルは、ループが途中で止まったときと、作業ツリーにレビューしていない変更があるとき (ループの間にほかの人が編集した。範囲を渡され、その外に未コミットの変更や未追跡ファイルがある) は、`done` を打たない。これはスキルの手順で、フックは確かめない。見落とした編集は、レビュー済みとして記録される。
- 作業ツリーの中身は、未追跡ファイルを含めないものと含めるものの 2 通りを記録する。未追跡ファイルの一部だけをコミットしたときは止める。未追跡ファイルが 1000 個か合計 50 MB を超えるときは、含めないものだけを記録する。計算は一時の index とオブジェクトの置き場で行い、リポジトリには書かない (Git LFS のような clean フィルタが自分で書くものは除く)。計算できなければ、中身は記録しない。
- レビューの後に足したほかのコミットには、上の扱いは無い。
- フックが一度止めた後にレビューのループが走った場合は、止めた HEAD の上に足したコミットを一度だけ通す。条件は次のすべて。足したコミットの中身は調べない。
  - 新しい HEAD が、止めた HEAD の子孫である。
  - ブランチと push の語が、止めたときと同じである。
  - 止めたセッションの記録で、ループが走ったことを確かめられる。
  - 止めた HEAD を含むリモート追跡 ref が無い。
  - ほかのブランチのコミットを送らない。
- 通した後は、HEAD と push の語が同じなら、push に失敗して打ち直しても通る。
- 記録するのはセッションの作業フォルダの HEAD。そこから別のリポジトリをレビューした場合も、作業フォルダ側のコミットがレビュー済みになる。
- 細かい規則は `scripts/pre-push-review.sh` の先頭のコメントにある。

### review-loop の範囲

`/code-guard:review-loop` は、引数で範囲 (例 `abc123..HEAD`) を渡されたとき、1 周目からその範囲 (`git diff <範囲>`) だけを見る。渡されなければ、1 周目はブランチ全体 (ベースとの差分、未コミットの変更、未追跡ファイル)。2 周目以降は、どちらも前の周で直した分だけ。

| 場面 | 動き |
|---|---|
| 範囲あり | 検証より先に、端が解決できるか・差分があるかを確かめる。失敗なら、検証も修正もせず止める |
| 範囲あり、未コミットの変更や未追跡ファイルがある | 範囲に含めない。範囲の外にあると報告する |
| 範囲の端が解決できない (存在しないコミット、不正な形) | どの端かを報告して止める。ブランチ全体には切り替えない |
| 範囲に差分がない | 見るものがないと報告して止める |

手順 5 (文書と実装の照合) と 6 (独立したレビューの要否) の「差分」も、この範囲を指す。手順 5 の照合は作業ツリーの実装を読むので、範囲を渡したときは、そのことを報告に書き、範囲の外の変更による食い違いは分けて報告して直さない。範囲を渡したときは、報告に範囲を書く。push の前のフックの判定は、範囲によらない (スキルを呼んだ HEAD と、終わりの作業ツリーの中身だけを見る)。

### review-loop の再レビューの省略

`/code-guard:review-loop` は、ある周の修正がすべて軽度なら、直した分を再レビューせず、検証 (承認済みの `verify.sh`) だけを走らせて周回を終える。1 つでも軽度でなければ、これまでどおり、検証と、その周で直した分のレビューに戻る。

軽度とするのは、その周の修正が次をすべて満たすとき。迷ったら軽度としない。

| 条件 | 内容 |
|---|---|
| 大きさ | その周の修正が合計で 10 行程度まで |
| 影響 | 実行時の動きを変えない (コメント、文言、名前、整形、未使用コードの削除)。または 1 か所で完結し、呼び出し側に影響しない |
| 領域 | 判定ロジック (ガード、パーサー、正規表現)、データの削除や上書き、認証や機密値、外部サービスへの書き込みに触れない |

- 検証が失敗したら、直して検証をやり直す。その直しもその周の修正に数え、合わせて軽度でなくなれば再レビューする。
- 検証を走らせられないとき (`verify.sh` が無い、未承認) も、軽度なら再レビューしない。報告の 1 行目に、検証していないことが出る。
- 独立したレビューの指摘を直したときも、同じ基準で決める。
- 省いたときは、報告に理由を 1 行で書く。
- 軽度かどうかは、直した Claude が判断する。スクリプトでは確かめない。

### review-loop の独立したレビュー

差分だけを渡したサブエージェントに、変更を壊す入力・状態・順序を探させる。回すかどうかは、`/code-guard:review-loop` の手順 6 だけで決める。利用者の指示にある、push や PR の前の敵対的レビューもこれに当たるので、別に聞いたり回したりしない。

| 差分 | 動き |
|---|---|
| 回すかどうかを、利用者が会話か指示 (`CLAUDE.md` など) で決めている | それに従う (下の行より優先。会話を指示より優先する)。指示が「聞く」なら、ここで聞く |
| 文書だけ、または危ない領域に触れない (大きさによらない) | 聞かずに省く |
| そのブランチで、今の差分をすべて含む範囲を見せて回した後で、増えたのがその指摘の直しだけか、危ない領域に触れない変更 | 聞かずに省く |
| 危ない領域に触れる (迷うときも) | 1 度聞く。回すほうを推奨にする |

- 危ない領域は「再レビューの省略」の表の「領域」と同じ。
- 省いたときは、報告に理由を 1 行で書く。
- 利用者の指示 (`CLAUDE.md` など) がこのレビュー用のスキルを指定していれば、サブエージェントにそのスキルを使わせる。無ければ、手順 6 に書いた見方と、プロジェクトの `.claude/review/checklist.md` で見る。
- 回したかどうかは会話の記録で判断する。ファイルには残さないので、別のセッションではもう一度聞くことがある。

## 検証ループ

ファイルを変えたまま Claude が応答を終えようとしたら、プロジェクトの `.claude/verify.sh` を走らせる。失敗したら出力を Claude に返し、直させる。

| 項目 | 仕様 |
|---|---|
| 走る条件 | プロジェクトに `.claude/verify.sh` があり、回の始め (UserPromptSubmit) から作業ツリーが変わっている (回の中のコミットを含む) |
| `verify.sh` が無いとき | 検証はしない。git のプロジェクトでセッションを開いた時 (SessionStart、`verify-loop.sh start`) に、`systemMessage` で「何も検証されない、`/code-guard:setup-verify` で作れる」と知らせる。git の外では、回の始めから作業ツリーが変わっているときだけ Stop で同じことを知らせる。どちらもセッションにつき 1 回 (記録は共通なので、開始時に出したら Stop では出さない。jq が無いときと、出した記録を書けないときも出さない)。`userConfig` の `verify_missing_notice` を `false` にすると出さない |
| 承認されていないとき | 開始時にも知らせる (同じ内容につき 1 回。Stop と記録を共有する) |
| 変わったかの判定 | HEAD、追跡中のファイルの差分、追跡外のファイルの名前と中身をまとめた指紋で比べる。コミットがまだ無いリポジトリでは、HEAD との差分の代わりに index と作業ツリーの差分を使う。git の外では、回の始めに置いた印のファイルより後に変わったファイルがあるか、ファイルの一覧 (名前の変更と削除) が変わったかで決める |
| 失敗したとき | exit 2 で止め、出力の末尾 80 行を Claude に返す |
| やり直しの回数 | `userConfig` の `verify_max_retry` (既定 3)。最後の回では、直せなければ報告して終えるよう伝える。超えたらユーザーに systemMessage で知らせて通す |
| 時間切れ | 600 秒 |
| 状態の置き場所 | `${CLAUDE_PLUGIN_DATA}/verify/<session_id>.*` |
| `verify.sh` の編集 | ガードが ask にする (テストを消して通すのを防ぐ) |
| `verify.sh` の承認 | クローンしたリポジトリの `verify.sh` は他人のコードなので、利用者が承認した内容のときだけ走らせる。承認は `scripts/trust-verify.sh` (利用者がターミナルで実行) が、ファイルの全体 (制御文字は `cat -v` と同じく `^X` で、表示できる UTF-8 の文字 (日本語など) はそのまま、ESC・方向を変える文字・幅のない文字などは `<U+XXXX>` で、UTF-8 でないバイトは `M-X` で見える形にする) と SHA-256 を見せ、標準入力の `yes` で記録する。記録は `~/.claude/code-guard/verify-trust/` の下に、プロジェクトの実パスの SHA-256 を名前にした 1 ファイル。`CLAUDE_PLUGIN_DATA` の下には置かない (フックにはあり、利用者の端末には無いので、書く場所と読む場所が食い違う)。同じ理由で `CLAUDE_CONFIG_DIR` も見ない。内容が変わると外れる。シンボリックリンクの `verify.sh` は承認も実行もしない。未承認のときは走らせず、承認の手順を `systemMessage` で知らせる (同じ内容につきセッションで 1 回。内容が変わればまた知らせる)。perl が無いときは、そう知らせる。Bash のガードは、`trust-verify.sh` や承認のコード (`lib/verify-trust.sh`) を名指しする区間を、読むだけのコマンド (`cat`、`grep` など) 以外なら ask にする (引用符は外して読み、`trust-v*.sh` のグロブも見る)。承認の記録 (`verify-trust/`) を Bash から書くのは block。ファイルのツールは `~/.claude` の下なので ask |

雛形は `/code-guard:setup-verify` のスキルで作る。スキルはプロジェクトの言語とビルドの設定 (`package.json`、`pyproject.toml`、`go.mod` など) を見て、速く終わる lint とテストを入れた `.claude/verify.sh` を提案する。書き込む前にユーザーに中身を見せる。

検証ループは Claude に直させるための仕組みで、強制ではない。`verify.sh` を通さずに終える方法は残る。承認が及ぶのは `verify.sh` 自身で、それが呼ぶファイル (`make`、`npm test`、`bash scripts/ci.sh`) は及ばない。承認は、ループが走らせる直前にハッシュを照らすだけで、照らした後からの差し替えは見ない。ask の判定は補助で、実行時に組み立てた名前は通る。Claude が自分で打つ `bash .claude/verify.sh` は止めない (承認が止めるのは、ループによる自動実行)。

### トークンの消費

コンテキストを食わないように作る。

- ガードと、回の始めを記録するフックは、通ったときは何も出力しない。block と ask のときだけ数行が足される。
- セッションに常に載るのは、スキル 3 つ (`setup-verify`、`review-loop`、`doc-code-consistency`) の 1 行の説明だけにする。手順の本文は、実行したときだけ読み込まれる。
- 失敗した `verify.sh` が返すのは、80 行かつ 6000 バイトまでにする。`verify.sh` は成功時に静かで、速く終わるものにする。

## 設定 (userConfig)

| キー | 型 | 既定 | 内容 |
|---|---|---|---|
| `protected_branches` | `string` (`multiple: true`) | `["main", "master"]` | push を block するブランチ。`*` はブランチ名に使う文字の任意の並びに合う (`release/*`) |
| `confirm_push` | 真偽値 | `false` | 作業ブランチへの push に確認を出す |
| `pr_title_prefixes` | `string` (`multiple: true`) | `[]` (無効) | `gh pr create` / `gh pr edit` のタイトルが始まるべきプレフィックス。空のあいだは検査しない |
| `pack_github` | 真偽値 | `true` | github パック |
| `pack_terraform` | 真偽値 | `true` | terraform パック |
| `pack_gcp` | 真偽値 | `true` | gcp パック |
| `pack_cloudflare` | 真偽値 | `true` | cloudflare パック |
| `verify_missing_notice` | 真偽値 | `true` | `.claude/verify.sh` が無いまま作業ツリーが変わったとき、作り方を 1 回知らせる |
| `verify_max_retry` | 数値 (1〜10) | `3` | 検証ループのやり直しの回数 |

`userConfig` の型は `string`、`number`、`boolean`、`directory`、`file` の 5 つで、配列は `string` に `multiple: true` を付けて表す。`multiple` の項目は `/config` の一覧に出ないので、`/plugin` の設定の画面から変える。

フックは値を環境変数 `CLAUDE_PLUGIN_OPTION_<KEY>` (`<KEY>` は大文字) で受け取る。値が読めないときや不正なときは既定値を使う。`multiple` の項目は、値をカンマでつないだ 1 つの文字列 (`main,release/*`) で入る。設定していない `multiple` の項目は変数そのものが無く (`plugin.json` の `default` は渡されない。`boolean` など他の型は確かめていない)、空の一覧は空文字になる。どちらもフックの側の既定値 (`protected_branches` なら `main` と `master`) を使う。このため、`default` を変えるときは、フックの側の既定値も同じにする (`multiple` について 2.1.306 で確かめた)。

値は `pluginConfigs` に入る。公式ドキュメント (settings の `pluginConfigs`) によると、読まれるのはユーザーと managed の settings だけで、プロジェクトとローカルの settings に書いても無視される (クローンしたリポジトリから値を差し込めないようにするため)。守るブランチなどをプロジェクトごとに変えることはできないので、v1 の「対象外」のままにする。

Claude が設定を書き換えてガードを緩めることを防ぐため、`~/.claude/settings.json` (値の置き場所の `pluginConfigs` と、プラグインの有効・無効の `enabledPlugins` を含む) の Edit は ask、Bash での書き換えは block にする。

`enabledPlugins` は `pluginConfigs` と違い、プロジェクトの `.claude/settings.json` とローカルの `.claude/settings.local.json` からも読まれ、ユーザーの settings より優先される。そのため、リポジトリの settings に `"code-guard@claude-code-guard": false` があると、ガードは外れる。Claude による書き換えは、ファイルのツールのガード (`.claude/settings*` の Edit は ask) と中核のルール (Bash での書き換えは block) で止まる。クローンした時点で入っている設定は止められない。

無効にされたプラグインはフックを一つも動かさないので、プラグイン自身は気づけない。知るための手段として、プラグインの外 (利用者の `~/.claude/settings.json`) に SessionStart のフックとして登録する `scripts/check-enabled.sh` を置く。カレントのプロジェクトの `.claude/settings.json` と `.claude/settings.local.json` を読み、`enabledPlugins` で `code-guard@…` が `false` で、かつ利用者の settings とプロジェクトの settings をキーごとに重ねた結果に有効な `code-guard@…` が他に無ければ (別の id で入れた code-guard が動いていれば黙る)、`systemMessage` (利用者向け) と `additionalContext` (Claude 向け) で警告する。止めない。`disableAllHooks: true` も同じ穴なので、警告する。`jq` が要り、壊れた JSON は黙って通す (Claude Code が無視するものとして)。managed settings など、その 2 つ以外の場所での無効化は見ない。登録は利用者が行う (Claude の `~/.claude` への書き込みは止まる)。上書きされないようにするには `enabledPlugins` を managed settings に置く。

## 配布

リポジトリ自体をマーケットプレイスにする。

```bash
/plugin marketplace add https://github.com/103kaz/claude-code-guard.git
/plugin install code-guard@claude-code-guard
```

マーケットプレイスの名前 (`marketplace.json` の `name`) は `claude-code-guard` にする。プラグイン名と違い、マーケットプレイス名は `claude-` で始まっても使える。予約されているのは公式のマーケットプレイスの名前と、それを装う名前 (`claude-plugins-v2` など) だけだ (公式ドキュメント marketplace-reference の「Reserved names」)。Claude Code 2.1.293 で、`claude-code-guard` という名前のマーケットプレイスをローカルのディレクトリから追加し、`code-guard@claude-code-guard` をインストールできることを確かめた。同じ手順で `claude-plugins-v2` は `Marketplace name impersonates an official Anthropic/Claude marketplace` で拒まれた。`claude plugin validate` は名前の予約を調べないので、名前を変えたときは追加まで試す。

装う名前の判定は版ごとに厳しくなっている。将来の版で `claude-code-guard` が装う名前とみなされると、登録済みのマーケットプレイスが読み込まれなくなり、外すとプラグインの設定も消える。

`plugin.json` の `version` を上げて配る。安定したら Anthropic のディレクトリに申請する。

サンドボックスはプラグインから設定できない。`docs/setup.md` と `docs/setup.ja.md` で、サンドボックスと併用する設定例を示す。サンドボックスは OS のレベルで書き込みと通信を絞り、このガードは操作の意味 (main への push、terraform destroy など) で止める。

## テストと CI

| 対象 | 方法 |
|---|---|
| ガード | `tests/test-guard.sh`。Bash のガード、ファイルのツールのガード、パックの有効・無効、曖昧な形の確認を試す |
| 検証ループ | `tests/test-verify.sh` |
| 依存の確認 | `tests/test-check-deps.sh` |
| 無効化の警告 | `tests/test-check-enabled.sh` |
| 連結と git のグローバルオプションの検知 | `tests/test-chain.sh` |
| PR タイトル | `tests/test-pr-title.sh` |
| 設定の既定の一致 | `tests/test-defaults.sh` (plugin.json の default と、設定が無いときのフックの動作が同じか) |
| onFailure の実機確認 | `tests/manual-check-onfailure.sh` (ログイン済みの claude が要る。手で流し、CI では流さない) |
| multiple の設定の形の確認 | `tests/manual-check-multiple.sh` (ログイン済みの claude が要る。手で流し、CI では流さない) |
| マニフェスト | `claude plugin validate --strict` |
| CI | GitHub Actions。PR では ubuntu、main への push では ubuntu と macOS。macOS は `/bin/bash` (3.2) で流す。public リポジトリなので無料 |

ガードの判定を変えたら、`test-guard.sh` にケースを足して通す。

## 保証しないこと

README に書く。

- ガードはコマンドの文字列とファイルのパスを見る判定で、サンドボックスではない。python などを経由した同じ操作は止められない。
- 検証ループは Claude に直させる仕組みで、強制ではない。
- リポジトリの `.claude/settings.json` や `.claude/settings.local.json` が `enabledPlugins` でこのプラグインを無効にしていると、ガードは働かない。
- Claude Code のフックの入力の形や、プラグインの仕組みが変わると壊れうる。動作を確かめた Claude Code の版を README に書く。

## 対象外 (v1)

- 運用ルール (PR の書き方、コミットメッセージ、文章の方針)
- コードレビューのスキル (`adversarial-review`) と `/retro`、`/address-comments`
- pre-push の gitleaks
- サンドボックスの設定 (`docs/setup.md` の例だけ)
- Windows
- プロジェクトごとの設定の上書き

## 決めていないこと

確かめて決めたもの (日付と版を書いていない項目は、2026-10-15、Claude Code 2.1.293 で確かめた):

- マーケットプレイスの名前は `claude-code-guard` (「配布」)。
- `pluginConfigs` はプロジェクトの settings から読まれない (「設定」)。
- block は exit 2 で返す (「判定の種類」)。
- フックの `onFailure: "block"` は、2.1.306 で止まることを確かめた (2026-10-24、`tests/manual-check-onfailure.sh`)。古い版ではこのキーが無視され、終了コードの動作になる。
- `multiple` の項目は、カンマでつないだ 1 つの文字列で渡る (2.1.306、`tests/manual-check-multiple.sh`)。「設定」の節に詳細を書いた。
- メッセージの文面は下の「メッセージの案」。block の 2 行目は候補 1 にした。

まだ決めていないもの:

- `permissionDecision: "deny"` の画面の表示。exit 2 の表示はこの環境で見た (`PreToolUse:Bash hook error: [<コマンド>]: <stderr>`。「hook error」と出る)。deny を返すテスト用のプラグインを `claude -p --plugin-dir` で動かそうとしたが、`claude -p` の認証が切れていて (`OAuth session expired`) 動かせなかった。どちらで止めるかは exit 2 に決めたので、残るのは表示の違いを README に書くかどうかだけだ。
- マーケットプレイスの名前は `claude plugin validate --strict` を通した。公開時の登録で弾かれるかは未確認。
- Read への deny と、フックの exit 2 で、画面の表示や Claude に届く文面がどう違うか。どちらで止めるかは exit 2 に決めてあり、違いは未確認。
- リポジトリの settings の `enabledPlugins` でこのプラグインが無効にされている場合の扱い。無効だとこのプラグインのフックは一つも動かないので、プラグイン自身では知らせられない。「保証しないこと」に書くほか、プラグインの外に置く `scripts/check-enabled.sh` で警告できるようにした (上の「設定」の節)。managed settings など別の場所での無効化は見ない。

### メッセージの案

block (exit 2 の stderr、Claude が読む)。1 行目に理由、2 行目に決まった文を付ける。画面では「hook error」の後に出るので、ガードの故障ではないことも書く。

```text
BLOCKED by code-guard: <reason>
This is a policy block, not a hook failure. Do not retry it another way (another command, a script, python). Tell the user why it was blocked and give them the command to run themselves.
```

理由の例 (書き方の例。実際の文面はスクリプトにある):

| 判定 | 文面 |
|---|---|
| 守るブランチへの push | `pushing to a protected branch (main) is not allowed. Push a work branch and open a pull request.` |
| push の形 | `git push with --no-verify, --mirror, --prune or --all is not allowed.` |
| 機密値 | `reading secret files (.env, *.tfvars, *.tfstate, keys) is not allowed.` |
| CLI の認証情報 | `reading CLI credentials (~/.aws, ~/.config/gcloud, gh tokens, ~/.kube, ~/.docker, ~/.netrc, keychain) is not allowed.` |
| ハーネス | `changing hooks or settings (~/.claude, .claude/settings*, .githooks, .git/config, .git/hooks) from Bash is not allowed.` |
| フックの回避 | `changing core.hooksPath, git aliases or includes is not allowed. It can disable hooks and push checks.` |
| 取得したコードの実行 | `piping curl/wget output into a shell is not allowed.` |
| 依存が無い | `jq was not found, so code-guard cannot read this tool call and blocks it. Install jq (macOS: brew install jq, Debian/Ubuntu: apt install jq).` |
| terraform | `terraform apply must name a saved plan file: terraform apply <planfile>.` |

ask (`permissionDecisionReason`、確認の画面でユーザーが読む)。何が起きるかと、どういうときに承認するかを書く。下の表も書き方の例で、実際の文面はスクリプトにある。

| 判定 | 文面 |
|---|---|
| force push | `git push --force overwrites remote history. Approve only if you asked for a force push of this branch.` |
| 空のリモートへの初回 push | `First push to an empty remote (main). Approve only if you meant to publish this branch to this repository.` |
| 作業ブランチへの push | `git push to <branch>. Approve if you want this pushed.` |
| `git clean`、`reset --hard` など | `This discards uncommitted or untracked files. Approve only if you asked for it.` |
| terraform apply | `terraform apply <planfile>. Approve only if you reviewed this plan.` |
| `.claude/verify.sh` の編集 | `Editing .claude/verify.sh changes what the verify loop checks. Approve only if you asked for this change.` |
| 誤検知がありうる判定 | 理由の後に `If this is a false positive, approve it.` を付ける |

block の 2 行目の書き方の候補 (1 に決めた):

1. 上の案。ガードの故障ではないことと、別の手段で試さないことを書く。
2. 短くする: `Do not work around this. Tell the user why, and give them the command to run themselves.`
3. 短い命令形だけにしたもの: `A human must do this. If needed, tell the user why and the command to run. Do not look for a workaround.`
