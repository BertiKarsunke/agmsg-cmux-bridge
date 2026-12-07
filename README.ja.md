[English](README.md) | [한국어](README.ko.md) | 日本語

# agmsg-cmux-bridge

[fujibee/agmsg](https://github.com/fujibee/agmsg) にターミナルのペイン連携と planner/scout/executor ワークフローを追加したフォークです。

このフォークは、メッセージ送信時のペイン通知、ターミナル標準機能によるエージェントの起動・終了、セッションに応じたロールのルーティング、3エージェントの一括起動を追加します。基本のメッセージング、配信モード、一般的な使い方、FAQ、スクリプトリファレンス、サンドボックス設定、アーキテクチャ、プラグイン、ビルド・拡張、貢献方法については [upstream README](https://github.com/fujibee/agmsg/blob/main/README.md) を参照してください。

## 対応ターミナル

| ターミナル | Pane-push | Spawn: ペイン / タブ | `despawn --force` | 命名規則 | 検出 / ルーティング |
| --- | --- | --- | --- | --- | --- |
| tmux | 対応 | デフォルトは分割。`--window` で新しい window を作成 | `kill-pane` / `kill-window` | 作成した window またはペイン = ロール | `TMUX`, `TMUX_PANE` |
| cmux | 対応 | `--split h` または `v` で分割。新しいタブの作成は非対応 | `close-surface` | workspace = チーム、タブ（surface）= ロール | `CMUX_SURFACE_ID`, `CMUX_WORKSPACE_ID`; `cmux identify` |
| WezTerm / Kaku | 対応 | `--split h` または `v` で分割 | `kill-pane` | 自動リネームなし | `WEZTERM_PANE`, `WEZTERM_UNIX_SOCKET` / `KAKU_UNIX_SOCKET` |
| herdr | 対応 | デフォルトは分割。`HERDR_WORKSPACE_ID` があれば `--window` でタブを作成し、なければ分割 | `pane close` | workspace = チーム、ペイン = ロール | `HERDR_ENV=1`, `HERDR_PANE_ID`, `HERDR_SOCKET_PATH` |
| Rex | 対応 | デフォルトは分割。`--window` で新しいタブを作成し、失敗時は分割に切り替え | `block close` | タブ（window）= チーム、ペイン（block）= ロール | `REX_BLOCK`, 必要に応じて `AGMSG_REX_BIN` |
| その他の OS ターミナル | 非対応 | `AGMSG_TERMINAL` / `--terminal` テンプレートで OS のウィンドウを作成 | 保証なし | 自動リネームなし | OS ターミナルの選択 / テンプレート |

`--split h` / `v` は分割方向を指定します。Rex ではそれぞれ `right` / `below` に対応し、明示した `--window` が優先されます。Rex の呼び出しには `--autostart=false` を使用します。生存確認では、プロセスが正常に動作しているかではなく block の存在を確認します。

cmux、herdr、Rex では、登録時に可能な範囲で名前を変更します。`AGMSG_PANE_RENAME=0` で無効にできます。Rex は複数のチームロールがタブを共有していてもタブ名を変更し、セッション名は維持します。tmux が spawn 時に付けるロール名は、この登録設定とは別です。

強制終了には `spawn` が記録した配置情報を使用します。手動で開いたエージェントにはこの記録がありません。通常の `despawn` には受信側の watcher が必要なため、watcher のない Codex セッションでは `--force` が必要になる場合があります。

## フォーク独自の機能

### メッセージ送信時の pane-push

メッセージの保存後、`send.sh` が受信者の登録済みペインを確認し、inbox の確認を促すプロンプトを入力します。ペインの生存確認を行い、複数のロールが同じアドレスを共有していれば警告します。pane-push が失敗しても、保存済みのメッセージは引き続き確認できます。

`AGMSG_PANE_PUSH=0` でプロンプトの入力を無効にできます。`AGMSG_PANE_COMMIT_DELAY` はテキスト入力と2回の Enter キー送信の間隔を指定します（デフォルト: `0.4` 秒）。

ロールのペイン登録を確認・修復するには、次のコマンドを使用します。

```bash
bash ~/.agents/skills/agmsg/scripts/pane.sh register <team> <role> [type] [project] [owner]
bash ~/.agents/skills/agmsg/scripts/pane.sh status <team> <role>
bash ~/.agents/skills/agmsg/scripts/pane.sh doctor <team> <role>
bash ~/.agents/skills/agmsg/scripts/pane.sh test --timeout 15 <team> <role>
bash ~/.agents/skills/agmsg/scripts/pane.sh unregister <team> <role>
```

`status` と `doctor` は、デフォルトでは現在のプロジェクトに関連するチームを対象にします。すべての登録を確認するには `--all` を使用してください。`test` はエージェントが確認用メッセージを読むかを検査します。デフォルトのタイムアウトは `15` 秒です（`AGMSG_PANE_TEST_TIMEOUT`）。

### ペインのライフサイクルとチームの範囲

チームへの参加、`actas`、セッションに紐づいた turn inbox チェックの際に、ロールの現在のペインを登録・更新します。正常終了時には、そのセッションのペイン登録を削除し、別のセッションが所有する登録は保持します。所有者が生存している登録は、別の所有者や所有者情報のない呼び出しでは上書きできません。所有者が終了していれば置き換えられます。

`AGMSG_JOIN_REGISTER_PANE=0` は参加時のペイン登録を省略します。`AGMSG_PANE_OWNER` は所有者トークンを指定し、`AGMSG_PANE_BACKEND` と `AGMSG_PANE_SELF` はバックエンドの検出とペインの選択を上書きします。

チームは、明示した `--team`、有効なセッションの紐づけ、解決されたプロジェクトのディレクトリ名の順で選択します。1つのプロジェクトに複数のチームやロールを置けます。ロールを選ぶと、送信・受信・ペイン更新の範囲はそのチームとロールの組に限定されます。保存済みの登録だけでは、セッションのロールは選択されません。

### ターミナル標準機能による spawn と despawn

このフォークは、cmux、WezTerm/Kaku、herdr、Rex の標準機能によるペイン配置に対応します。子ペインは即座に登録します。cmux は新しい surface が利用可能になるまで再試行し、最終的に失敗した場合は残った分割を閉じます。workspace ID があれば、ペインサイズの均等化も試みます。`AGMSG_CMUX_EQUALIZE=0` で均等化を省略できます。

Spawn は **デフォルトで新しいセッションを開始**します。ロールの以前の会話を復元できる場合は `--resume` を使用してください。子エージェントの起動プロンプトには `--team` が含まれます。起動する Codex には、CLI が対応しており、確認済みの配信モードが `monitor` 以外の場合に `--no-daemon` を渡します。

たとえば、Claude Code の planner セッションでは次のように使用します。

```text
/agmsg spawn codex reviewer --team myteam
/agmsg spawn codex reviewer --team myteam --resume
/agmsg despawn reviewer --force
```

最初の2つのコマンドは、異なる起動方法を示しています。ターミナルごとの配置と強制終了の動作は上の表を参照してください。共通のコマンド構文は [upstream の使い方](https://github.com/fujibee/agmsg/blob/main/README.md) にあります。

### 3ロールの一括起動とロール指針

`agmsg-setup.sh` は `spawn.sh` を通じて、Claude Code の `planner`、Codex の `scout`、Codex の `executor` を順に起動します。最初の spawn 失敗時に停止し、失敗したタイプとロールを報告します。プロジェクトのデフォルトは現在のディレクトリです。

インストーラーは [role-docs/](role-docs/) の管理対象ロール指針を、[scripts/lib/role-docs-install.sh](scripts/lib/role-docs-install.sh) を使って Claude と Codex のエントリーポイントにも追加します。ロールは明示的な割り当て、またはチームの起動要求があった場合にのみ有効になります。管理ブロック外のユーザーの内容と、競合する管理対象外の参照ファイルは保持します。

### ロール別の spawn オプション

新規インストールと更新時には、次のファイルが存在しない場合にだけ作成し、既存の設定を保持します。

| `~/.agmsg/config/` 配下のファイル | Codex の推論レベル | 含まれる権限オプション |
| --- | --- | --- |
| `spawn_options.scout.yaml` | `medium` | `--dangerously-bypass-approvals-and-sandbox` |
| `spawn_options.executor.yaml` | `high` | `--dangerously-bypass-approvals-and-sandbox` |

ファイルを編集して、必要な権限を選んでください。ロールを個別に起動する際に、`AGMSG_SPAWN_OPTIONS_FILE` で使用するファイルを選択します。

```bash
AGMSG_SPAWN_OPTIONS_FILE="$HOME/.agmsg/config/spawn_options.scout.yaml" \
  bash ~/.agents/skills/agmsg/scripts/spawn.sh codex scout --team myteam --project "$PWD"
```

一括起動では、これらのファイルをロールごとに自動選択しません。上書き指定がなければ、spawn は共有の `~/.agmsg/config/spawn_options.yaml` を読みます。

### チームの状態と通知

`team` はメンバーに `[live]`、`[stale]`、`[unknown]` を表示します。デフォルトでは一覧表示は読み取り専用です。`AGMSG_GC_ON_LIST=1` にすると、このホストで終了したことを確認できたメンバーも削除します。状態不明のメンバーや、別ホストのペインは保持します。

新規参加時には、可能であれば `AGMSG_TEAM_LEADER`（デフォルト: `planner`）へ通知します。`AGMSG_ANNOUNCE_JOIN=0` で無効にできます。`AGMSG_LEAVE_ON_EXIT=1` を指定すると、セッションの正常終了時にプロジェクトとタイプの登録を削除します。クラッシュには対応せず、複数の identity によりロールが曖昧な場合は何もしません。このチーム所属情報の削除は、所有者を保護するペイン登録の削除とは別です。

## このフォークのインストール

必要なのは `bash`、`sqlite3`、起動する各エージェントの CLI です。3ロールの一括起動には Claude Code と Codex が必要です。

```bash
git clone https://github.com/BertiKarsunke/agmsg-cmux-bridge.git
cd agmsg-cmux-bridge
bash install.sh --cmd agmsg
```

スキルのデフォルトの配置先は `~/.agents/skills/agmsg/` です。インストール後にエージェント CLI を再起動してください。upstream の npm パッケージ、marketplace 経由のインストール、このチェックアウトの `setup.sh` は upstream をインストールします。このフォークには、チェックアウトの `install.sh` を使用してください。

インストール済みのフォークを更新するには、次を実行します。

```bash
git pull
bash install.sh --update
```

## クイックスタート: planner / scout / executor

対応ターミナルでプロジェクトのディレクトリに移動し、次を実行してください。

```bash
bash ~/.agents/skills/agmsg/scripts/agmsg-setup.sh myteam --project "$PWD"
```

対応する環境では、ターミナル標準のペインに3つのロールを起動します。planner の Claude Code セッションでは `/agmsg` で worker にタスクを送り、Codex では `$agmsg` を使用してください。インストールされるロール指針は、planner の委任フロー、scout の簡潔な MAP 報告、executor の TASK/DONE 規約を定めます。ロールを切り替える際には、`$agmsg actas executor --team myteam` のようにチームを明示してください。

別のコマンド名でインストールした場合は、スキルのパスとエージェントのコマンドに含まれる `agmsg` をその名前に置き換えてください。

## フォークの環境変数

| 変数 | デフォルト | 動作 |
| --- | --- | --- |
| `AGMSG_PANE_PUSH` | `1` | 送信時にペインへプロンプトを入力。`0` で無効にします。 |
| `AGMSG_PANE_COMMIT_DELAY` | `0.4` | 入力したテキストと2回の Enter キー送信の間隔（秒）。 |
| `AGMSG_PANE_TEST_TIMEOUT` | `15` | 確認用メッセージのタイムアウト（秒）。`pane.sh test --timeout` で上書きします。 |
| `AGMSG_PANE_RENAME` | `1` | cmux、herdr、Rex の登録時に可能な範囲で名前を変更。`0` で無効にします。 |
| `AGMSG_REX_BIN` | 未設定 | Rex 実行ファイルのパスを上書き。未設定時は `PATH`、macOS アプリバンドルの順に検索します。 |
| `AGMSG_JOIN_REGISTER_PANE` | `1` | 参加時のペイン登録。`0` で省略します。 |
| `AGMSG_PANE_OWNER` | 未設定 | 明示的な指定がない場合のペイン登録の所有者トークン。 |
| `AGMSG_PANE_BACKEND` | 自動検出 | ペインのバックエンドを上書きします。 |
| `AGMSG_PANE_SELF` | 自動検出 | 現在のペインアドレスを上書きします。 |
| `AGMSG_CMUX_EQUALIZE` | `1` | spawn 後、可能であれば cmux のペインサイズを均等化。`0` で無効にします。 |
| `AGMSG_SPAWN_OPTIONS_FILE` | `~/.agmsg/config/spawn_options.yaml` | フォークの scout/executor テンプレートなど、使用するオプションファイルを選択します。 |
| `AGMSG_TEAM_LEADER` | `planner` | 可能な場合に送る新規メンバー通知の宛先。 |
| `AGMSG_ANNOUNCE_JOIN` | `1` | 参加通知。`0` で無効にします。 |
| `AGMSG_LEAVE_ON_EXIT` | `0` | `1` で正常終了時にチーム所属情報を削除します。 |
| `AGMSG_GC_ON_LIST` | `0` | `1` で `team` の一覧表示時にローカルの終了済みメンバーを削除します。 |

ターミナルが提供する変数は対応表に記載しています。共通の upstream 設定については [upstream README](https://github.com/fujibee/agmsg/blob/main/README.md) を参照してください。

## Upstream との同期

`upstream` remote が `https://github.com/fujibee/agmsg.git` を指し、作業ツリーがクリーンなチェックアウトで実行してください。

```bash
bash update-upstream.sh
```

このツールは Git の `rerere` を有効にし、`upstream` を fetch して `upstream/main` をマージします。作業ツリーに変更がある場合は実行を拒否し、競合があれば手動で解決するよう報告します。競合処理とマージ後の確認手順は [MERGE.md](MERGE.md) を参照してください。

## クレジットとライセンス

[fujibee/agmsg](https://github.com/fujibee/agmsg) をベースにしています。ペイン連携のパターンは [paichi/cmux-bridge](https://github.com/paichi/cmux-bridge) に由来します。両プロジェクトとも MIT ライセンスです。

出典の詳細は [CREDITS.md](CREDITS.md)、MIT ライセンスの全文は [LICENSE](LICENSE) を参照してください。
