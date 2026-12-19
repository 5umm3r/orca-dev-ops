[English](README.md) | 日本語

# orca-dev-ops

Orca（Orca CLI）を使った複数デバイス開発のマスターセッション手順を、Claude Code と Codex の
プラグインとして配布するリポジトリ。計画を親ワークツリーで行い、実装を Claude または
Codex の子ワークツリーに委ねる分業を前提とする。

## 構成

| パス | 役割 |
| --- | --- |
| `skills/orca-dev-ops/SKILL.md` | マスターセッションの手順本体 |
| `skills/progress-report/SKILL.md` | コーディネーターの進捗報告。「進捗報告」「progress report」で、実行中の子タスクごとに推定 % を 1 行ずつ表示する |
| `skills/orca-init/SKILL.md` | 共通の初期化手順。Claude Code では `/orca-init`、Codex では `$orca-init` で呼び出す |
| `hooks/orca-role-context.sh` | SessionStart。master / child のどちらかをセッションへ通知する |
| `hooks/orca-role-guard.sh` | PreToolUse。master の直接編集と child のコミットを禁止する。master の小さな変更の上限は Bash にも効く。文書以外のファイルへの見て分かる書き換え（`sed -i`、`>`、`tee`、`cp`/`mv`、`git apply`、ファイルを書き込みで開くインタープリタのコード）は止め、それ以外のコマンドで増えた分は PostToolUse / PostToolUseFailure で数えて上限を超えたら知らせる。上限を超えたままターンを終えると、Stop で状態ごとに一度だけ止める |
| `hooks/orca-child-control.sh` | PostToolUse。`orca worktree create` 後に制御手順を注入する |
| `hooks/orca-coordinator-inbox.sh` | UserPromptSubmit。コーディネーターでユーザーが入力するたびに Run のメールボックスを既読にせず確認し、未読のオーケストレーションメッセージがあれば知らせる。起床が止まったり届かなかったりしても、そのターンで処理できる |
| `hooks/orca-launch-gate.sh` | PreToolUse。このセッションでユーザーが Agent・Model・Effort の質問に回答するまで、子エージェントの起動（`terminal create --command`、`orca-terminal-create.sh`、`worker-start --agent`、`orca agent launch`、`worktree create --agent`）をブロックする（Claude と Codex） |
| `hooks/orca-lib.sh` | ロール判定と設定読み込みの共通関数 |
| `scripts/orca-init.sh` | worktree rules と Codex 用の起動ゲートを設置するスクリプト |
| `scripts/orca-terminal-create.sh` | 子のエージェントターミナルを作成し、起動コマンドに稼働中の開発プラグインの `agent.launch.before` hook（`terminal create` では呼ばれない）を適用し、`terminal create` のハンドル待ちタイムアウトでは再作成せずに待ち、重複したエージェントターミナルを検出する |
| `scripts/orca-run.sh` | `ensure`: コーディネーター自身の Orca ターミナルに Run を紐付け（紐付け済みならそれを使い、無ければ作成する）、その ID を出力する。以後、ワーカーが報告すると Orca がそのターミナルを起こす |
| `scripts/orca-task-create.sh` | 呼び出したコーディネーターのターミナルとしてタスクを作成し、`.result.taskId`（古い Orca では `.result.task.id`）から読んだタスク ID だけを出力する。それ以外のレシートはエラーにする |
| `scripts/orca-worker-start.sh` | タスク ID が Run に存在することを確認し、エージェントのヘッダーが画面に出てから子ターミナルでディスパッチワーカーを起動する。起動直後の競合では一度だけ再試行し、ディスパッチ ID のない起動はエラーにする |
| `scripts/orca-progress.sh` | 進捗報告用の読み取り専用スナップショット。Run の未完了タスクごとに画面末尾、worktree の差分量、`TASKS.md` のチェック数、未読メッセージ（peek）を出し、未完了タスクのない worktree も挙げる |
| `scripts/orca-heavy.sh` | 重いコマンド（テストスイート、ビルド）を、リポジトリの worktree が共有する少数の枠の 1 つで実行する。枠の数はマシンのコア数とメモリから決まり、負荷やメモリの逼迫が高い間も開始を待つ。制限時間を超えたコマンドや、数分 CPU を使わないコマンドは止めて 124 で終わる |
| `scripts/orca-config.sh` | 有効なリポジトリ設定（`.orca-dev-ops.json`）を表示し、検証エラーを報告する |
| `scripts/orca-usage.sh` | 子 worktree のトークン使用量を Claude と Codex のローカル transcript から集計する |
| `docs/config.ja.md` | リポジトリ設定ファイルのリファレンス |
| `schemas/orca-dev-ops.schema.json` | リポジトリ設定ファイルの JSON Schema。エディターでの補完と検査に使う（`$schema`） |
| `templates/worktree-rules.md` | 設置される汎用ルールブロック |
| `templates/child-settings.json` | 子の Claude セッションに `--settings` で渡す設定。Claude Code のプッシュ通知を無効にする |

フックは `${CLAUDE_PLUGIN_ROOT}` 経由で起動し、`orca-lib.sh` を自身の位置から解決する。
`~/.claude/settings.json` への記述は不要。
このプラグインの Codex 向け起動ゲートは、後述の初期化手順で各リポジトリへ設置する。

## インストール

Claude Code の場合は [5umm3r/cccx-plugins](https://github.com/5umm3r/cccx-plugins) マーケットプレースから入れる:

```
/plugin marketplace add 5umm3r/cccx-plugins
/plugin install orca-dev-ops@cccx-plugins
```

Codex ではプラグインマネージャーから `orca-dev-ops` をインストールする。
パッケージの `.codex-plugin/plugin.json` が `skills/` 内のすべてのスキルを公開する。

## リポジトリへの適用

対象リポジトリのセッションで、次の方法で呼び出す。

| エージェント | 呼び出し方 |
| --- | --- |
| Claude Code | `/orca-init` |
| Codex | `$orca-init`、または `/skills` から `orca-init` を選択 |

Codex の候補にプラグイン名付きで表示される場合は、`$` を入力し、このプラグインの
`orca-init` スキルを選択する。インストール・更新後に候補へ出ない場合は、新しい
セッションを開始する。

両方とも[同じ初期化手順](skills/orca-init/SKILL.md)を参照する。読み込んだスキルの
実際のパスからプラグインルートを解決し、対象リポジトリを `scripts/orca-init.sh` へ
明示的に渡す。Codex では `CLAUDE_PLUGIN_ROOT` や固定のキャッシュパスは不要。

初期化すると、`.claude/CLAUDE.md` に子ワークツリー向けの
汎用ルールブロックを設置し、`AGENTS.md` をそこへリンクする。

- ファイルが無い場合: 新規作成する。
- マーカーブロックがある場合: ブロック内のみ置換する（プラグイン更新時の再配布用）。
- マーカーが無い既存ファイルの場合: 差分を提示し、`--apply` の確認を求める。

あわせて Codex のコーディネーター向けに起動ゲートを設置する。`.codex/hooks/` に
`orca-launch-gate.sh` と `orca-lib.sh` のコピーを置き（実行のたびに更新）、
`.codex/hooks.json` に `PreToolUse` の `Bash` エントリを追加する。`hooks.json` が無ければ
新規作成し、エントリの無い既存ファイルは `--apply` を求めたうえで他のフックを残して
マージする。JSON が壊れている場合は報告のみで変更しない。Codex は次回起動時に、
新規または変更されたフックを信頼するかを一度だけユーザーに確認する。

メインチェックアウトに `.orca-dev-ops.json` が無ければ、すべてのデフォルト値を書いた
ファイルを作成する（「設定」を参照）。`--no-settings` を付けると作成しない。既存の
設定ファイルは検証し、新しいプラグインで追加されたキーも報告する。変更するのは
`--settings=add`（不足しているキーを追加）か `--settings=reset`（`.bak` に
バックアップしてデフォルト値に戻す）を付けたときだけ。

設置されるのは汎用ブロックのみ。並行編集禁止ファイルの一覧や検証コマンドなど、
リポジトリ固有のルールはマーカーの外に人手で追記する。

## 設定

リポジトリのトップレベルに任意の `.orca-dev-ops.json` を置くと、ワークフローモード
（`worktree`: 子がタスク用ワークツリーで実装する。デフォルト。`direct`: 子ワークツリーを
使わず、コーディネーターがメインチェックアウトで編集の上限なしに実装し、base ref に
直接コミットする。`auto`: コーディネーターがタスクごとに選ぶ。タスク用ワークツリーが
ないあいだはメインチェックアウトの編集に上限がなく、上限を超えたままターンを終えると
コミットの `Direct-Reason:` trailer を求める。振り分けの基準はスキルの
「Choosing where a task runs」にある）、起動モード（`ask`:
起動のたびに質問する。デフォルト。`semi-auto`: 質問せず、決まったエージェント・モデル・
エフォートで起動し、任意のエスカレート先の段階と、その上の任意の最上位の段階だけ
`Model` の質問を 1 問出す。`auto`:
同じく決まった値で起動し、段階もコーディネーターが選んで一切質問しない）、ワークツリー数と
小さな変更の上限を
設定できる。ファイルはメインチェックアウトからのみ読み、不正な場合は警告を出して
無視する。以前のバージョンの `monitor` セクションは 1.12.0 から無視される（ファイルは
有効なまま、非推奨の警告を出す）。削除してよい。ファイルが無ければ動作は変わらない。初期化時にすべてのデフォルト値で
このファイルを作成する。書き込まれた値は、後のプラグインのバージョンでデフォルト値が
変わってもそのまま残る。先頭のキー `$schema` は、補完と説明表示のためにエディターへ
[schemas/orca-dev-ops.schema.json](schemas/orca-dev-ops.schema.json) を示す。
プラグインを更新したら、各リポジトリで `/orca-init` を実行し直す。古いプラグインは
`workflow` や `$schema` を持つファイルを不正とみなす。詳細は
[docs/config.ja.md](docs/config.ja.md) を参照。`scripts/orca-config.sh show` で
有効な設定を表示できる。

## 前提

- `orca` CLI が `PATH` 上にあること。
- `jq` が利用可能であること。
- Claude のコーディネーターは Claude Code の設定 `promptSuggestionEnabled: false` で
  動かすこと。Orca はプロンプト候補の薄い文字を下書きとして扱い、コーディネーターの
  起床を最大 10 分止めてしまう。

Orca とは: ワークツリーとエージェントのターミナルを管理するマルチエージェントアプリで、
本プラグインはその `orca` CLI を操作する。スキルは Orca 1.4.206 と 1.4.209 で、コーディネーターの起床は Orca 1.4.246 で動作確認している
（`skills/orca-dev-ops/SKILL.md` の「Known constraints」を参照）。

## アップグレード

プラグインの更新で worktree rules のテンプレートやフックが変わったら、それを使っている
すべてのリポジトリで初期化を実行し直す（Claude Code は `/orca-init`、Codex は
`$orca-init`）。置換されるのはマーカーブロックと Codex 用
フックのコピーのみで、マーカーの外の内容と他の Codex フックは保持される。

## 動作

- hooks が働くのは、`.claude/CLAUDE.md` または `AGENTS.md` にマーカーブロックが
  あるリポジトリだけ。マーカーが無いリポジトリは制限を受けない。スコープ内で
  ロールを判定できない場合は、書き込み系の操作をブロックする（fail closed）。
- 統合先（integration ref）は `scripts/orca-base-ref.sh` が返す値（Orca の
  base ref、無ければリモートの HEAD）を使う。判定できない場合は
  `orca repo set-base-ref` で設定する。
- 子は `orca orchestration worker-start --terminal` によるディスパッチワーカー
  として起動する。レビュー指摘の修正は新しい Dispatch として渡す。
- Run はコーディネーター自身の Orca ターミナルが持つ（`scripts/orca-run.sh ensure`）。
  コーディネーターは子を起動したらターンを終える。ワーカーが報告すると Orca が
  コーディネーターのターミナルへ `check` コマンドを入力して送信し、コーディネーターは
  すべてのメッセージを処理してから再びターンを終える。メッセージは 1 通ごとに
  コーディネーターを起こすため、子は定型の `status` を送らない。ルールを読んだことの
  確認と検証の出力は `worker_done` の本文に含めるので、通常 1 回の Dispatch で起床は
  1 回（`ask` があればその回数だけ追加）になる。起床が止まったり届かなかったりした
  場合は、ユーザーの次の入力時に受信箱フックが未読のメッセージを知らせる。
- 子の Claude セッションは `templates/child-settings.json`（`--settings`）付きで
  起動するため、プッシュ通知を送るのはコーディネーターだけになる。Orca アプリの
  通知は影響を受けない。
- 起動モード `ask`（デフォルト。「設定」を参照）では、子を起動するたびに、コーディネーターは子のエージェント・モデル・エフォートについて
  1 問ずつ（ヘッダー `Agent`・`Model`・`Effort`）ユーザーに質問する。起動ゲートは
  セッションのトランスクリプトを読み、直前の成功した起動より後にその回答が揃うまで
  起動をブロックする。失敗した起動は質問し直さずに再試行できる。`semi-auto` と
  `auto` では、設定した値（とエスカレート先・最上位の段階。`semi-auto` では `Model` の質問への
  回答後、`auto` では回答なし）だけを許可する。Claude に適用され、初期化手順を通じて
  Codex のコーディネーターにも適用される。
- 起動ゲートを除き、Codex のエージェントには Claude の hooks が適用されない。Codex の
  子エージェントでは、サンドボックスフラグと `AGENTS.md` のルールが唯一のガードになる。
- 最初の子を起動する前に、Claude と Codex それぞれで各リポジトリを一度は
  信頼済みにしておく。リポジトリは `/tmp` や `$TMPDIR` 配下に置かない
  （Codex のサンドボックスからも書き込み可能なため）。

## 進捗報告

子が作業している間にコーディネーターのセッションで「進捗報告」（または
「progress report」）と入力する。`progress-report` スキルが
`scripts/orca-progress.sh` を実行し（読み取りのみ。ターミナルへの入力、
`status` の要求、メッセージの既読化はしない）、子タスクごとに推定 %、
今していること、差分量を表の 1 行で返す。% は画面と worktree（あれば
`TASKS.md` のチェック数）からの推定で、計測値ではない。workflow mode
`direct` では子タスクがないので報告対象もない。

## 重いコマンド

並行する子が同時にテストスイートやビルドを走らせると、Mac が重くなる。
そうしたコマンドは `sh "<plugin root>/scripts/orca-heavy.sh" run --
<command>` で包む。リポジトリの worktree 全体で同時に走るのは少数に限られ
（既定ではマシンごとに計算し、12 コア・32GB なら 2）、負荷平均やメモリの
逼迫が高い間も開始を待つ。`.orca-dev-ops.json` の `heavy.commands` に
リポジトリの重いコマンドを書くと、ロールガードが Claude の子にラッパーを
使わせる。数値はマシンごとに `~/.config/orca-dev-ops/heavy.json` で上書き
できる。[docs/config.ja.md](docs/config.ja.md) の `heavy` を参照。

## テストの実行

```sh
for t in tests/*.test.sh; do sh "$t"; done
```

## ライセンス

MIT。[LICENSE](LICENSE) を参照。
