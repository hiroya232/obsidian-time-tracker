---
codd:
  node_id: "doc:architecture"
  type: document
  modules: []
  depends_on: []
  depended_by: []
---

# アーキテクチャ

`src/` の層構成と依存ルールを定める。  
方針は Functional Core, Imperative Shell を主軸に、I/O の最小単位だけをポートにする薄い Ports & Adapters を組み合わせる。  

## 層と依存方向

```
core ← app ← adapters / ui ← main
core ← app ← cli
```

右の層は左の層を import できる。  
左の層から右の層への import は禁止し、Biome の `style/noRestrictedImports` で強制する（`biome.json`）。  

| 層 | 置き場所 | 責務 | 禁止する import |
| --- | --- | --- | --- |
| core | `src/core/` | 純粋ロジック・設定の型と既定値。入力から出力を返すだけで、I/O も時刻の取得も持たない。ライブの frontmatter を引数で受けてその場で書き換える関数（`core/frontmatter.ts` の `apply*`）を含む | `obsidian`、`app`、`adapters`、`ui`、`main` |
| app | `src/app/` | ユースケースとポート（interface）。ポートの背後にある I/O を呼び出して手順を組み立てる | `obsidian`、`adapters`、`ui`、`main` |
| adapters | `src/adapters/` | ポートの Obsidian 実装。I/O だけを行い、業務判定を持たない | `ui`、`main` |
| ui | `src/ui/` | 設定タブ・ステータスバー・表示モード制御など、画面に関わる配線。計測中セッションの保持もここに置く | `main` |
| cli | `src/cli/` | Obsidian の外（スキル）から開始・停止・完了を行う CLI。ポートの Node.js 実装（`node-ports.ts`）と、それで `Tracking` を組み立てる合成ルート（`main.ts`）。esbuild のエントリ | `obsidian`、`adapters`、`ui`、`main` |
| main | `src/main.ts` | 合成ルート。ライフサイクル、コマンド・イベントの登録、依存の組み立て、ファイル監視のデバウンスと設定の世代管理、アクティブファイルの取得。ユースケースの本体は持たない。esbuild のエントリのため `src/` 直下に置く | なし |

## ファイル構成

```
src/
  main.ts                      合成ルート
  styles.css
  core/
    aggregate.ts               ログの集計（ノート別の累計・日別内訳）
    duration.ts                日時の書式化・解析、分と 0.25 時間刻みの換算
    frontmatter.ts             frontmatter への書き込み判定（開始・停止・完了・スナップショット・派生値の同期・再計算の照合）
    link-resolver.ts           リンク解決の抽象とメモ化
    log.ts                     明細ログの解析・書式化と行の遷移（開始・停止・取り消し・並べ替え）
    recalculate.ts             再計算の更新判定とプロパティ値の読み取り
    settings.ts                設定の型と既定値
    status.ts                  ステータス値と、停止時の保留への遷移
    target-folder.ts           対象フォルダの正規化と判定
    undo.ts                    操作履歴・redo 履歴の状態遷移
    view-mode.ts               表示モード切替の判定
    *.test.ts
  app/
    ports.ts                   ポート（LogStore / TaskNoteStore / NoteResolverFactory / Notifier）
    operation-runner.ts        操作の直列キュー、dispose 判定、PluginDisposedError
    log-write.ts               ログの書き込みと、未終了行の重複通知
    frontmatter-mutation.ts    processFrontMatter 1回分の書き換えとスナップショット
    tracking.ts                開始・停止・完了、frontmatter 失敗時の復旧
    history.ts                 undo・redo・操作履歴
    recalculation.ts           全再計算、並べ替え、監視からの再計算
    testing/
      in-memory-ports.ts       ポートのインメモリ実装
      harness.ts               ユースケース一式をインメモリのポートで組み立てる
      fixtures.ts              app のテストが共有するログ文字列と検証ヘルパー
    *.test.ts
  adapters/
    note-ref.ts                TFile と NoteRef の変換
    vault-log-store.ts         LogStore の実装
    task-note-store.ts         TaskNoteStore の実装
    obsidian-note-resolver.ts  NoteResolverFactory の実装
    notice-notifier.ts         Notifier の実装
  cli/
    main.ts                    CLI の合成ルートと引数の解釈
    node-ports.ts              ポートの Node.js 実装（ファイルの読み書き、YAML の frontmatter の書き換え、リンク解決）
    *.test.ts
  ui/
    settings-tab.ts            設定タブ。SettingsHost を定義する
    status-bar.ts              計測中セッションの保持と表示
    view-mode-controller.ts    ログのソースモード強制と、ログから離れたタブの表示モード復元
```

## ユースケース

`app/` のユースケース（`Tracking`・`History`・`Recalculation`）は、`OperationRunner` の中で呼び、ログを読んで書く操作を1本ずつ直列に実行する。  
入力は `NoteRef` で受け取る。  
アクティブファイルの取得と Markdown ノートかどうかの確認は、`main.ts` の責務とする。  
ログを書き込んだ後は、`Tracking` が `onEntriesChanged`、`History` と `Recalculation` が `refreshActiveSession` のコールバックで、ログのエントリを呼び出し元へ通知する。  
ログの書き込みと未終了行の重複通知は、`app/log-write.ts` の `writeLogRows` を `Tracking` と `History` が共有する。  

計測中セッションは `ui/status-bar.ts` の `StatusBar` が持つ。  
`main.ts` はコールバックで受けたエントリを `StatusBar.refresh` へ渡し、リボンの開始/停止の切り替えを `StatusBar.isTracking()` への問い合わせで判定する。  
この判定は `OperationRunner` のキューの中で行い、連打しても開始が二重に積まれないようにする。  

## ポートの方針

- ポートは I/O の最小単位（ログの読み書き、ノートの frontmatter の読み書き、リンク解決、通知）だけにする。  
- 業務判定はポートの背後に置かず core に置く。  
  ポートをフェイクに差し替えたテストが、判定そのものを検証できるようにするため。  
- ファイルは `{ path, basename }` の値で表し、`TFile` を app に持ち込まない。  
  `NoteRef` はパスで保持するため、1操作の途中でノートがリネームされると書き込み時に `note not found` となる。  
  この失敗は frontmatter の失敗として復旧経路に入る。  
- 時刻は `now: () => Date` で注入する。  
- ポートの実装は `adapters/` に置き、`app` のテストではインメモリ実装を使う。  
- 明細ログを唯一の正本とし、frontmatter はログから導出した投影として扱う。  

## `app/testing/`

`src/app/testing/` は、ポートをメモリ上で実装したテスト専用のコードを置く（`in-memory-ports.ts`）。  
`harness.ts` は、そのポートで `Tracking`・`History`・`Recalculation` を組み立て、時刻の固定と、計測中セッションの表示への通知の記録を提供する。  
`fixtures.ts` は、`app` の複数のテストが共有するログ文字列と、`harness.ts` の状態を検証するヘルパーを置く。  
`app` のテストだけが import する。  
`main.ts` から辿れないため、本番のバンドルには含まれない。  
業務判定は持たず、ログの解釈と書式は core の関数をそのまま使う。  
ここで再現するのは、保存・書き込みの記録・自己書き込みの目印・dispose 後の書き込み拒否といった I/O の振る舞いだけにする。  

## CLI

`src/cli/` は、プラグインと同じユースケース（`Tracking`）を Node.js のポートで動かす。  
ログと frontmatter の書き換えをプラグインと同じコードで行うため、Obsidian の外から操作しても値が食い違わない。  
`node-ports.ts` の frontmatter の書き換えは、`processFrontMatter` と同じくライブの frontmatter を渡し、変わったキーだけを YAML の文書へ反映する。  
他の行の書式とコメントを保ち、Obsidian が書く行と差分を出さないため。  
リンク表記は、Obsidian の `fileToLinktext` と同じく basename が一意ならノート名、重複すればフルパスにする。  
undo・redo は、操作履歴がプロセスの終了で消えるため持たない。  

## `obsidian` を import できる範囲

`obsidian` は `adapters/`・`ui/`・`main.ts` だけが import する。  
core と app は `obsidian` に依存しないため、Vitest は `obsidian` のモックなしで実行できる。  

`main.ts` は core・app・adapters・ui のいずれからも import されない。  
Biome で強制する。  
`ui/` が本体の操作を必要とする場合は、`ui/` 側に interface を定義し、`main.ts` のクラスがそれを満たす（例: `src/ui/settings-tab.ts` の `SettingsHost`）。  

## 外部依存の禁止リスト

`requestUrl` を使うべき `axios`・`moment` などの import は、すべての `.ts` で `style/noRestrictedImports` の `paths` により `error` として検査する。  
層ごとの禁止は `biome.json` の `overrides` で `patterns` として重ねる。  
`overrides` は規則を上書きするため、層ごとの設定にも `paths` の禁止リストを含める。  
ルールを回避せずに import の向きを直す。  
