import { normalizeLog } from './log';

export const UNDO_HISTORY_MAX_ENTRIES = 20;
export const UNDO_HISTORY_MAX_AGE_MS = 24 * 60 * 60 * 1000;

export interface UndoFrontmatterSnapshot {
  notePath: string;
  status: unknown;
  completeDate: unknown;
  actualHours?: unknown;
}

export type UndoActionKind = 'session' | 'completion';

export interface UndoHistoryEntry {
  /** undo 前のログ全文。redo でこの内容を書き戻す。 */
  logBefore: string;
  /** undo 後のログ全文。完了操作をredoした後のundoに使う。 */
  logAfter: string;
  /** undo によって変更された frontmatter の undo 前の値。 */
  frontmatter: UndoFrontmatterSnapshot | null;
  /** 完了操作の実行前に戻すfrontmatter。通常のセッションundoではnull。 */
  frontmatterBefore: UndoFrontmatterSnapshot | null;
  /** 通常のセッション操作か、非最終行を変更し得る完了操作か。 */
  action: UndoActionKind;
  /** undo を実行した時刻（エポックミリ秒）。 */
  undoneAt: number;
}

export interface UndoHistory {
  /** 現在のログがこの正規形と一致するときだけ、次の redo を許可する。 */
  expectedLog: string | null;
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
  currentLog: string,
  logBefore: string,
  logAfter: string,
  frontmatter: UndoFrontmatterSnapshot | null,
  undoneAt: number,
  action: UndoActionKind = 'session',
  frontmatterBefore: UndoFrontmatterSnapshot | null = null,
): UndoHistory {
  const pruned = pruneUndoHistory(history, undoneAt);
  const normalizedCurrent = normalizeLog(currentLog);
  const canContinue = pruned.entries.length > 0 && pruned.expectedLog === normalizedCurrent;
  const base = canContinue ? pruned : createUndoHistory();
  const entries = [
    ...base.entries,
    { logBefore, logAfter, frontmatter, frontmatterBefore, action, undoneAt },
  ].slice(-UNDO_HISTORY_MAX_ENTRIES);

  return {
    expectedLog: normalizeLog(logAfter),
    entries,
  };
}

/** 次のredoを1段だけ取得する。失敗時は入力履歴を変更せず、ログ不一致時だけ全消去する。 */
export function takeRedo(history: UndoHistory, currentLog: string, now: number): TakeRedoResult {
  const pruned = pruneUndoHistory(history, now);
  if (pruned.entries.length === 0) {
    return { kind: 'none', history: pruned };
  }

  if (pruned.expectedLog !== normalizeLog(currentLog)) {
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
      expectedLog: normalizeLog(entry.logBefore),
      entries: remainingEntries,
    },
    entry,
  };
}
