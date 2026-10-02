import type { NormalizedLog } from './log';

/**
 * ここで扱うログ全文はすべて正規形（NormalizedLog）である。書式のゆらぎの吸収は
 * ファイルから読んだ文字列を normalizeLog に通す呼び出し側の責務とし、
 * このモジュールでは正規化し直さない（ログが大きいほど正規化は高くつくため）。
 */
export const UNDO_HISTORY_MAX_ENTRIES = 20;
export const UNDO_HISTORY_MAX_AGE_MS = 24 * 60 * 60 * 1000;

/** 取り消し／やり直しの対象となる frontmatter の値。プロパティが存在しなかった場合は undefined。 */
export interface UndoFrontmatterSnapshot {
  notePath: string;
  status: unknown;
  startDate: unknown;
  completeDate: unknown;
  actualHours: unknown;
}

export interface FrontmatterPropertyKeys {
  status: string;
  startDate: string;
  completeDate: string;
}

/**
 * スナップショットを frontmatter への適用指示へ変換する。値が undefined のプロパティは
 * 「操作前に存在しなかった」ことを意味するため削除対象にする。`actual_workload` は対象外
 * （常にログから再計算するため、app/history.ts 側で個別に扱う）。
 */
export function frontmatterUpdatesForSnapshot(
  snapshot: UndoFrontmatterSnapshot,
  keys: FrontmatterPropertyKeys,
): { updates: Record<string, unknown>; removeKeys: string[] } {
  const updates: Record<string, unknown> = {};
  const removeKeys: string[] = [];
  const assign = (key: string, value: unknown): void => {
    if (value === undefined) {
      removeKeys.push(key);
    } else {
      updates[key] = value;
    }
  };
  assign(keys.status, snapshot.status);
  assign(keys.startDate, snapshot.startDate);
  assign(keys.completeDate, snapshot.completeDate);
  return { updates, removeKeys };
}

export type TrackedOperationKind = 'start' | 'stop' | 'completion';

/**
 * 「計測を開始」「計測を停止」「タスクを完了」の1回分の操作。
 * 影響を受けた全ノート分の操作前・操作後スナップショットを持つ（自動切替を伴う開始は前ノート分も含む）。
 */
export interface TrackedOperation {
  kind: TrackedOperationKind;
  logBefore: NormalizedLog;
  logAfter: NormalizedLog;
  beforeFrontmatters: UndoFrontmatterSnapshot[];
  afterFrontmatters: UndoFrontmatterSnapshot[];
  recordedAt: number;
}

export interface OperationHistory {
  /** 古い操作から新しい操作の順に保持する。取り消しは末尾から取り出す。 */
  entries: TrackedOperation[];
}

export function createOperationHistory(): OperationHistory {
  return { entries: [] };
}

export function pruneOperationHistory(history: OperationHistory, now: number): OperationHistory {
  const validEntries = history.entries
    .filter((entry) => now - entry.recordedAt < UNDO_HISTORY_MAX_AGE_MS)
    .slice(-UNDO_HISTORY_MAX_ENTRIES);
  return { entries: validEntries };
}

export function recordOperation(
  history: OperationHistory,
  operation: TrackedOperation,
): OperationHistory {
  return { entries: [...history.entries, operation].slice(-UNDO_HISTORY_MAX_ENTRIES) };
}

export type TakeOperationResult =
  | { kind: 'none'; history: OperationHistory }
  | { kind: 'ready'; history: OperationHistory; operation: TrackedOperation };

/**
 * 「直前の操作を取り消す」用に操作スタックの最上位を1件取り出す。
 * 最上位の操作後ログが現在ログと一致する場合のみ成功する。不一致（ログを手修正した、
 * スナップショットの無いフォールバック undo を挟んだ、など）なら、下位の履歴も現在の
 * ログには到達できないためスタックを全消去する。
 */
export function takeOperation(
  history: OperationHistory,
  currentLog: NormalizedLog,
  now: number,
): TakeOperationResult {
  const pruned = pruneOperationHistory(history, now);
  if (pruned.entries.length === 0) {
    return { kind: 'none', history: pruned };
  }

  const top = pruned.entries[pruned.entries.length - 1];
  if (top.logAfter !== currentLog) {
    return { kind: 'none', history: createOperationHistory() };
  }

  return {
    kind: 'ready',
    history: { entries: pruned.entries.slice(0, -1) },
    operation: top,
  };
}

export interface UndoHistoryEntry {
  /** undo 前のログ全文。redo でこの内容を書き戻す。 */
  logBefore: NormalizedLog;
  /** undo 後のログ全文。 */
  logAfter: NormalizedLog;
  /** redo によって frontmatter へ書き戻す、undo 前の値（影響ノートごと）。 */
  frontmatters: UndoFrontmatterSnapshot[];
  /** redo 後に操作スタックへ積み直す操作。スナップショットの無いフォールバック undo では null。 */
  operation: TrackedOperation | null;
  /** undo を実行した時刻（エポックミリ秒）。 */
  undoneAt: number;
}

export interface UndoHistory {
  /** 現在のログがこの正規形と一致するときだけ、次の redo を許可する。 */
  expectedLog: NormalizedLog | null;
  /** 古い履歴から新しい履歴の順に保持する。redo は末尾から取り出す。 */
  entries: UndoHistoryEntry[];
}

export type TakeRedoResult =
  | { kind: 'none'; history: UndoHistory }
  | { kind: 'mismatch'; history: UndoHistory }
  | { kind: 'ready'; history: UndoHistory; entry: UndoHistoryEntry };

export function createUndoHistory(): UndoHistory {
  return { expectedLog: null, entries: [] };
}

export function pruneUndoHistory(history: UndoHistory, now: number): UndoHistory {
  const validEntries = history.entries
    .filter((entry) => now - entry.undoneAt < UNDO_HISTORY_MAX_AGE_MS)
    .slice(-UNDO_HISTORY_MAX_ENTRIES);

  if (validEntries.length === 0) return createUndoHistory();
  return { expectedLog: history.expectedLog, entries: validEntries };
}

/** Undoを履歴へ積む。既存履歴と現在ログが不一致なら、そこから新しい履歴を開始する。 */
export function recordUndo(
  history: UndoHistory,
  currentLog: NormalizedLog,
  logBefore: NormalizedLog,
  logAfter: NormalizedLog,
  frontmatters: UndoFrontmatterSnapshot[],
  undoneAt: number,
  operation: TrackedOperation | null = null,
): UndoHistory {
  const pruned = pruneUndoHistory(history, undoneAt);
  const canContinue = pruned.entries.length > 0 && pruned.expectedLog === currentLog;
  const base = canContinue ? pruned : createUndoHistory();
  const entries = [
    ...base.entries,
    { logBefore, logAfter, frontmatters, operation, undoneAt },
  ].slice(-UNDO_HISTORY_MAX_ENTRIES);

  return {
    expectedLog: logAfter,
    entries,
  };
}

/** 次のredoを1段だけ取得する。失敗時は入力履歴を変更せず、ログ不一致時だけ全消去する。 */
export function takeRedo(
  history: UndoHistory,
  currentLog: NormalizedLog,
  now: number,
): TakeRedoResult {
  const pruned = pruneUndoHistory(history, now);
  if (pruned.entries.length === 0) {
    return { kind: 'none', history: pruned };
  }

  if (pruned.expectedLog !== currentLog) {
    return { kind: 'mismatch', history: createUndoHistory() };
  }

  const entry = pruned.entries[pruned.entries.length - 1];
  const remainingEntries = pruned.entries.slice(0, -1);
  if (remainingEntries.length === 0) {
    return { kind: 'ready', history: createUndoHistory(), entry };
  }

  return {
    kind: 'ready',
    history: {
      expectedLog: entry.logBefore,
      entries: remainingEntries,
    },
    entry,
  };
}
