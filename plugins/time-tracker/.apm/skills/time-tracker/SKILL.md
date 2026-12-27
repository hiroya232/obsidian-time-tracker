---
name: time-tracker
description: Obsidian の Time Tracker プラグインと同じ計測の開始・停止・タスクの完了を、vault のファイルを直接書き換えて行う。「〇〇の計測を始めて」「計測を止めて」「〇〇を完了にして」「今何を計測中？」など、作業時間の計測を Obsidian の外から操作する依頼で使用する。
codd:
  node_id: "doc:time-tracker-skill"
  type: document
  modules: ["src"]
  depends_on:
    - id: "design:obsidian-time-tracker"
  depended_by: []
---

# time-tracker

同梱の CLI（`scripts/time-tracker.cjs`）が、プラグインと同じコード（`src/app/tracking.ts`）で `time-log.md` とタスクノートの frontmatter を書き換える。  
ログの行・累計（`actual_workload`）・日別内訳（`daily_minutes`）・ステータス・着手日・完了日は、プラグインのコマンドを実行したときと同じ値になる。  
`time-log.md` やノートを手で編集せず、必ず CLI を使う。

## 実行方法

vault は、`OBSIDIAN_VAULT_PATH` があればそれ、無ければ `$HOME/obsidian/` の直下、作業ディレクトリの並び、作業ディレクトリの直下の順に、`.obsidian/` を持つフォルダを探す。  
同じ場所に複数あれば、`.obsidian/plugins/time-tracker/` を持つものを選ぶ。  
見つからなければ、計測できないことを伝えて終わる。  

vault のルートをカレントディレクトリにして、このスキルのディレクトリにある CLI を Node.js で実行する。

```bash
cd <vault のルート>
TZ=<Obsidian を使う端末のタイムゾーン> node <このスキルのディレクトリ>/scripts/time-tracker.cjs <command> [note]
```

- 時刻は実行したプロセスのローカル時刻で記録する。  
  シェルのタイムゾーンが Obsidian を使う端末と違う（クラウドや VM で `date` が UTC を返すなど）ときは、`TZ` を付ける（例: `TZ=Asia/Tokyo`）。
- 設定は `.obsidian/plugins/time-tracker/data.json`（プラグインの設定タブで保存した値）を読む。  
  ログのパスや対象フォルダを変えていても、そのまま従う。
- ログが無いと、CLI は「ログが見つかりません」のエラーで終わる。  
  vault を同期中なら、完了を待って再実行する。  
  空のログが同期されると他の端末の記録を上書きするため、ログを手で作らない。

## コマンド

| コマンド | 動作 |
| --- | --- |
| `start <note>` | `note` の計測を開始する。別のノートを計測中なら、その行を「自動切替」で閉じてから切り替える。`note` は対象フォルダ（既定 `_Tasks/`）配下に限る |
| `stop` | 計測中のノートを停止する |
| `complete <note>` | `note` を完了にする。`note` を計測中なら先に停止する |
| `status` | 計測中のノートと経過分数を表示する |

- `note` は vault からのパス（`_Tasks/タスク名`、拡張子は省略可）か、vault 内で一意なノート名。  
  同名のノートが複数あるときは、パスで指定する。
- 依頼にタスク名がはっきり書かれていないときは、対象フォルダのノート名から候補を探し、1件に絞れなければユーザーに確認する。
- 各コマンドは最後に、計測中のノート（または「計測中のノートはありません」）を表示する。  
  ユーザーには、どのノートの計測を始めた・止めたかと、その表示を伝える。

## 扱わない操作

取り消し（undo・redo）・累計の再計算・ログの並べ替えは CLI に無い。  
Obsidian のコマンドパレットから実行するよう伝える。  
CLI の操作はプラグインの操作履歴に積まれないため、CLI の操作の後に Obsidian で「直前の操作を取り消す」を実行すると、ログと累計だけが戻り、ステータス・着手日・完了日は戻らない。  
Obsidian を開いていれば、プラグインは `time-log.md` の変更を検知して累計を再計算し、ステータスバーのタイマーも更新する。
