# ステータス値（着手中・保留・完了）を設定画面から変更できるようにする

Issue: https://github.com/hiroya232/obsidian-time-tracker/issues/16

## スコープ

単一フェーズで実装する。

- 理由: Issue自体が「着手中・保留・完了の3値のみ」「一括変換なし」「他ステータス対象外」「形式チェックなし」と対象外を明示しており、これ以上分割できる副機能が残っていない。
- 主要ユースケース（設定画面でステータス値を変更 → 開始・停止・完了の書き込みに反映 → Undoスナップショット無効化 → ドキュメント更新）が1本の変更で端から端まで動く。

## 変更対象

### 1. `src/status.ts`

- リスト型プロパティ（配列）には要素数1の配列という形を保って書き込む処理を、共有の純粋関数 `wrapLikeCurrent(current: unknown, value: string): unknown` として切り出す（`Array.isArray(current) ? [value] : value`）。
  現状この配列包み直しロジックは `main.ts` の開始処理（`main.ts:542-544`）・停止処理の呼び出し側（`main.ts:523-525`）・`applyFrontmatterUpdates` の汎用分岐（`main.ts:483-488`）の3箇所に重複しており、今回の変更で停止・完了に設定値を渡す口を増やすタイミングでこの重複も解消する。
- `startStatusFor(current: unknown, inProgressValue: string): unknown` を追加する。中身は `wrapLikeCurrent(current, inProgressValue)`。計測開始時にどの値・どの形（配列/スカラー）で書き込むかを決める。
- `pausedStatusFor` のシグネチャを `pausedStatusFor(current: unknown, inProgressValue: string, pausedValue: string): unknown | null` に変更する。
  比較対象を引数化した上で、一致したときの返り値も `wrapLikeCurrent(current, pausedValue)` に変更する（従来はスカラーの `pausedValue` を返し、呼び出し側の `main.ts` が別途配列包み直しをしていた。以後はこの関数が形まで含めて返す）。
- `STATUS_IN_PROGRESS` / `STATUS_PAUSED` / `STATUS_COMPLETED` の3定数は残す（`DEFAULT_SETTINGS` の初期値の一次情報源として `settings.ts` から参照する）。
- `wrapLikeCurrent` / `startStatusFor` / `pausedStatusFor` をすべて export する（`wrapLikeCurrent` は `main.ts` の `applyFrontmatterUpdates` からも使う）。

### 2. `src/settings.ts`

- `TimeTrackerSettings` に `statusInProgress: string` / `statusPaused: string` / `statusCompleted: string` を追加する（`settings.ts:8` 付近、`statusProperty` の次）。
- `DEFAULT_SETTINGS` に3項目を追加し、値は `status.ts` から import した `STATUS_IN_PROGRESS` / `STATUS_PAUSED` / `STATUS_COMPLETED` を充てる（`settings.ts:16-26`）。
- `display()` 内、「ステータスプロパティ名」の設定項目（`settings.ts:71-77`）の直後に3つのテキスト項目を追加する。
  既存の `statusProperty` と同一パターン（空なら `DEFAULT_SETTINGS.X` にフォールバック、`this.plugin.invalidateUndoSnapshot()` を呼ぶ）を踏襲する。
  項目名: 「着手中ステータス値」「保留ステータス値」「完了ステータス値」。

### 3. `src/main.ts`

- `main.ts:22` の import を `pausedStatusFor` に加えて `startStatusFor`, `wrapLikeCurrent` を追加する形にする（`STATUS_COMPLETED`, `STATUS_IN_PROGRESS` は外す）。
- `applyFrontmatterUpdates` の汎用分岐（`main.ts:483-488`）: 独自の配列判定をやめ、`typeof value === 'string'` のときだけ `frontmatter[key] = wrapLikeCurrent(frontmatter[key], value)` を呼ぶ形にする（`value` が文字列でない＝undo/redo復元などで既に配列の形で渡された場合はそのまま代入する従来の分岐を維持）。
  この関数は `completeTask` からも呼ばれるため、`completedStatusValue` のような専用関数は追加せず、既存の汎用分岐だけで完了時のステータス値の形（配列/スカラー）を担保する。
- `applyStopFrontmatterUpdates`（`main.ts:519-526`）:
  ```
  const currentStatus = frontmatter[this.settings.statusProperty];
  const paused = pausedStatusFor(currentStatus, this.settings.statusInProgress, this.settings.statusPaused);
  if (paused !== null) {
    frontmatter[this.settings.statusProperty] = paused;
  }
  ```
  （`pausedStatusFor` が形まで含めて返すようになるため、呼び出し側の配列包み直しは削除する）
- `applyStartFrontmatterUpdates`（`main.ts:541-544`）:
  ```
  const currentStatus = frontmatter[this.settings.statusProperty];
  frontmatter[this.settings.statusProperty] = startStatusFor(currentStatus, this.settings.statusInProgress);
  ```
- `completeTask`（`main.ts:907`）: `STATUS_COMPLETED` を `this.settings.statusCompleted` に置き換える（配列包み直しは上記の `applyFrontmatterUpdates` の汎用分岐が担う）。
- `main.ts:554` のコメントは `STATUS_IN_PROGRESS` / `STATUS_PAUSED` という識別子名で説明しているが、この2定数への直接依存がなくなるため「着手中の値」「保留の値」という表現に修正する（コードの現状と矛盾させないための修正であり、経緯の記述ではない）。

### 4. テスト

- `src/status.test.ts`: `pausedStatusFor` の既存12ケースをシグネチャ変更に合わせて更新する（`inProgressValue`/`pausedValue` を明示引数化、配列入力時の期待値を `STATUS_PAUSED` から `[STATUS_PAUSED]` に修正）。
- `startStatusFor` の新規テストを追加する: スカラー入力→スカラーで返る、配列入力→要素数1の配列で返る。
- `wrapLikeCurrent` の新規テストを追加する: 配列/非配列それぞれの入力で期待した形になることを確認する。
- 上記3関数それぞれに、デフォルト値（`STATUS_IN_PROGRESS` 等）とは異なる任意の文字列（例: `'InProgress'` / `'OnHold'` / `'Finished'`）を渡すケースを最低1件ずつ追加し、戻り値が定数ではなく引数（＝設定値）に追従することを検証する。
- 受け入れ条件「設定値を変えた場合の開始・停止・完了の挙動がテストで検証されている」について: 開始（`startStatusFor`）・停止（`pausedStatusFor`）・完了（`applyFrontmatterUpdates` が委譲する `wrapLikeCurrent`）は、いずれも「どの値をどの形で書き込むか」を決める純粋関数に集約されるため、この3関数を `status.test.ts` で直接検証することでカバーする。
  `main.ts` 側で `this.settings.statusInProgress` 等を正しく参照して関数に渡している配線部分（Obsidian の `App`/`TFile` に依存するコード）自体は、既存の `main.ts`/`settings.ts` と同様に自動テストの対象外とする。
  このリポジトリには Obsidian 実行時モックの前例・基盤が一切なく（`obsidian` パッケージは型定義のみで実行時解決不能）、新設は本Issueの要件を満たす上で必須ではないためスコープに含めない。

### 5. `docs/spec.md`

- `docs/spec.md:210-225`（2.7 設定項目）の表に、着手中・保留・完了のステータス値設定3項目を追加する。
- `docs/spec.md:109` の「ログファイル／frontmatterプロパティ名などの設定変更時も履歴と照合用ログを消去する」という記述に、ステータス値の変更も対象である旨を含める。
- `docs/spec.md:72-84`（ステータスの語彙）の表が `30_Paused`/`40_Doing`/`50_Done` を固定値であるかのように記載している箇所を、設定可能なデフォルト値である旨が伝わる表現に更新する。
- `docs/spec.md:187-208`（2.6 コマンド一覧）で `40_Doing`/`30_Paused`/`50_Done` をハードコードして説明している箇所（計測開始・停止・完了のステータス遷移の記述）も同様にデフォルト値である旨が伝わる表現に更新する。

## 対象外（Issueの対象外節と同じ）

- 既存ノートのステータス値の一括変換
- 着手中・保留・完了以外のステータスの設定項目
- 設定値の形式チェック
