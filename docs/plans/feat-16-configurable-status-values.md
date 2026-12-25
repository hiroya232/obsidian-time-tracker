# ステータス値（着手中・保留・完了）を設定画面から変更できるようにする

## 背景

設定画面で変更できるのはステータスのプロパティ名だけで、値はコードの定数に固定されている。  
vault 側でステータス値の体系を変えるたびに、コードの変更・ビルド・vault への再配置が必要になる。  

## スコープ

単一フェーズで実装する。  

- 理由: 要件が「着手中・保留・完了の3値のみ」「一括変換なし」「他ステータス対象外」「形式チェックなし」と対象外を明示しており、これ以上分割できる副機能が残っていない。  
- 主要ユースケース（設定画面でステータス値を変更 → 開始・停止・完了の書き込みに反映 → Undoスナップショット無効化 → ドキュメント更新）が1本の変更で端から端まで動く。  

## 変更対象

### 1. `src/core/status.ts`

- リスト型プロパティ（配列）には要素数1の配列という形を保って書き込む処理を、共有の純粋関数 `wrapLikeCurrent(current: unknown, value: string): unknown` として切り出す（`Array.isArray(current) ? [value] : value`）。  
  開始・停止・完了の3つの書き込みで同じ包み直しが必要になるため、設定値を渡す口を増やす際にまとめて共有する。  
- `pausedStatusFor` のシグネチャを `pausedStatusFor(current: unknown, inProgressValue: string, pausedValue: string): unknown` にする。  
  比較対象を引数化し、一致したときの返り値は `wrapLikeCurrent(current, pausedValue)`、一致しなければ `null` にする。  
  形（配列/スカラー）まで含めて返すため、呼び出し側の配列包み直しは不要になる。  
- 開始用の専用関数は設けない。  
  開始は呼び出し側で `wrapLikeCurrent(currentStatus, settings.statusInProgress)` を直接使う。  
- `STATUS_IN_PROGRESS` / `STATUS_PAUSED` / `STATUS_COMPLETED` の3定数は残す（`DEFAULT_SETTINGS` の初期値の一次情報源として `src/core/settings.ts` から参照する）。  
- `wrapLikeCurrent` / `pausedStatusFor` を export する（`wrapLikeCurrent` は `src/core/frontmatter.ts` の `applyFrontmatterUpdates` と `applyStartUpdates` からも使う）。  

### 2. 設定の型・既定値・設定画面

`src/core/settings.ts`:

- `TimeTrackerSettings` に `statusInProgress: string` / `statusPaused: string` / `statusCompleted: string` を `statusProperty` の次に追加する。  
- `DEFAULT_SETTINGS` に3項目を追加し、値は `status.ts` から import した `STATUS_IN_PROGRESS` / `STATUS_PAUSED` / `STATUS_COMPLETED` を充てる。  

`src/ui/settings-tab.ts`:

- `TimeTrackerSettingTab.display()` で「ステータスプロパティ名」の設定項目の直後に3つのテキスト項目を追加する。  
  既存の `addTrimmedTextSetting` を使い、`statusProperty` と同一のパターン（前後の空白を除く、空なら `DEFAULT_SETTINGS.X` にフォールバック、`this.plugin.invalidateUndoSnapshot()` を呼ぶ）を踏襲する。  
  項目名: 「着手中ステータス値」「保留ステータス値」「完了ステータス値」。  

### 3. frontmatter の書き込み

`src/core/frontmatter.ts`:

- `FrontmatterSettings` の `Pick` に `statusInProgress` / `statusPaused` / `statusCompleted` を加える。  
- `applyFrontmatterUpdates` の汎用分岐: 独自の配列判定をやめ、ステータスプロパティへ文字列を書くときだけ `frontmatter[key] = wrapLikeCurrent(frontmatter[key], value)` を呼ぶ。  
  文字列でない値（undo/redo復元などで既に配列の形で渡された値）はそのまま代入する。  
  完了時の書き込みも `completionUpdatesFor` が返す updates をこの関数で適用するため、完了専用の値決定関数は追加せず、この汎用分岐だけで完了時のステータス値の形（配列/スカラー）を担保する。  
- `applyStopUpdates`: 現在のステータスと `settings.statusInProgress` / `settings.statusPaused` を `pausedStatusFor` に渡し、`null` でなければその返り値を書く。  
- `applyStartUpdates`: `wrapLikeCurrent(currentStatus, settings.statusInProgress)` を書く。  
- `completionUpdatesFor`: ステータスの値に `settings.statusCompleted` を使う。  

`src/app/tracking.ts`:

- 開始・停止・完了の各ユースケースが `getSettings()` の設定を上記の関数へ渡す。  
  - 開始は `mutateFrontmatter` で `applyStartUpdates` を呼ぶ。  
  - 停止（自動停止を含む）は `settleNoteAfterClose` が `mutateFrontmatter` で `applyCloseUpdates` を呼び、その中で `applyStopUpdates` に届く。  
  - 完了は `completionUpdatesFor` の updates を `src/app/frontmatter-mutation.ts` の `writeFrontmatterUpdates` 経由で `applyFrontmatterUpdates` に渡す。  

### 4. テスト

- `src/core/status.test.ts`: `pausedStatusFor` の既存ケースを新しいシグネチャに合わせる（`inProgressValue` / `pausedValue` を明示引数化し、配列入力時の期待値は `[STATUS_PAUSED]`）。  
- `wrapLikeCurrent` のテストを追加する: 配列/非配列それぞれの入力で期待した形になることを確認する。  
- `wrapLikeCurrent` / `pausedStatusFor` と、`src/core/frontmatter.test.ts` の `applyStopUpdates` / `completionUpdatesFor` それぞれに、デフォルト値とは異なる任意の文字列（例: `'InProgress'` / `'OnHold'` / `'Done'`）を渡すケースを最低1件ずつ追加し、戻り値が設定値に追従することを検証する。  
- 受け入れ条件「設定値を変えた場合の開始・停止・完了の挙動がテストで検証されている」は、次の2層でカバーする。  
  - 「どの値をどの形で書き込むか」を決める `src/core/` の純粋関数（`wrapLikeCurrent`・`pausedStatusFor`・`applyStopUpdates`・`completionUpdatesFor`）を直接検証する。  
    開始側の設定値への追従は `wrapLikeCurrent` のテストで担保する。  
  - 設定値を純粋関数へ渡す `src/app/tracking.ts` の配線のうち、完了は in-memory ports を使う `src/app/tracking.test.ts` が `statusCompleted` の追従を検証する。  
    開始・停止の配線は、`tracking.test.ts` に設定値を変えたケースがなく、自動テストでは検証されない。  
- 自動テストの対象外とするのは、Obsidian API に依存する `src/main.ts` と `src/adapters/` に限る。  

### 5. `docs/spec.md`

- 2.7 設定項目の表に、着手中・保留・完了のステータス値設定を追加する。  
- 2.2 の「取り消した操作をやり直す」コマンドの説明にある「設定変更時も履歴と照合用ログを消去する」という記述が、ステータス値の変更も対象に含むことを明示する。  
- 1.2 のステータスの語彙の表が `30_Paused` / `40_Doing` / `50_Done` を固定値であるかのように記載している箇所を、設定可能な既定値である旨が伝わる表現にする。  
- 2.6 コマンド一覧で `40_Doing` / `30_Paused` / `50_Done` をハードコードして説明している箇所（計測開始・停止・完了のステータス遷移の記述）も同様にする。  

## 対象外

- 既存ノートのステータス値の一括変換
- 着手中・保留・完了以外のステータスの設定項目
- 設定値の形式チェック
