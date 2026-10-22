import { describe, expect, it } from 'vitest';
import {
  createOperationHistory,
  createUndoHistory,
  frontmatterUpdatesForSnapshot,
  pruneOperationHistory,
  recordOperation,
  recordUndo,
  takeOperation,
  takeRedo,
  type TrackedOperation,
  UNDO_HISTORY_MAX_AGE_MS,
  UNDO_HISTORY_MAX_ENTRIES,
  type UndoFrontmatterSnapshot,
  type UndoHistory,
} from './undo';
import { normalizeLog, type NormalizedLog } from './log';
import { STATUS_COMPLETED, STATUS_IN_PROGRESS } from './status';

/**
 * 履歴の比較は正規形どうしで行う（正規化は vault から読んだ文字列に対して呼び出し側が1度だけ行う）。
 * テストでも同じ約束に合わせ、ログ文字列は normalizeLog を通してから渡す。
 */
const log = (value: string): NormalizedLog => normalizeLog(value);

const KEYS = { status: 'status', startDate: 'start_date', completeDate: 'completion_date' };

function snapshot(overrides: Partial<UndoFrontmatterSnapshot> = {}): UndoFrontmatterSnapshot {
  return {
    notePath: 'task.md',
    status: undefined,
    startDate: undefined,
    completeDate: undefined,
    actualHours: undefined,
    ...overrides,
  };
}

function operation(
  overrides: Partial<Omit<TrackedOperation, 'logBefore' | 'logAfter'>> & {
    logBefore?: string;
    logAfter?: string;
  } = {},
): TrackedOperation {
  const { logBefore = 'before', logAfter = 'after', ...rest } = overrides;
  return {
    kind: 'start',
    beforeFrontmatters: [],
    afterFrontmatters: [],
    recordedAt: 0,
    ...rest,
    logBefore: log(logBefore),
    logAfter: log(logAfter),
  };
}

function pushUndo(
  history: UndoHistory,
  currentLog: string,
  logBefore: string,
  logAfter: string,
  undoneAt: number,
): UndoHistory {
  return recordUndo(history, log(currentLog), log(logBefore), log(logAfter), [], undoneAt);
}

describe('frontmatterUpdatesForSnapshot', () => {
  it('値があるプロパティは更新指示になる', () => {
    const result = frontmatterUpdatesForSnapshot(
      snapshot({ status: STATUS_IN_PROGRESS, startDate: '2026-08-01', completeDate: '2026-08-10' }),
      KEYS,
    );
    expect(result).toEqual({
      updates: {
        status: STATUS_IN_PROGRESS,
        start_date: '2026-08-01',
        completion_date: '2026-08-10',
      },
      removeKeys: [],
    });
  });

  it('undefined のプロパティは削除指示になる', () => {
    const result = frontmatterUpdatesForSnapshot(
      snapshot({ status: STATUS_IN_PROGRESS, startDate: undefined, completeDate: undefined }),
      KEYS,
    );
    expect(result).toEqual({
      updates: { status: STATUS_IN_PROGRESS },
      removeKeys: ['start_date', 'completion_date'],
    });
  });

  it('リスト型（要素数1の配列）の値もそのまま更新指示になる', () => {
    const result = frontmatterUpdatesForSnapshot(snapshot({ status: [STATUS_IN_PROGRESS] }), KEYS);
    expect(result.updates.status).toEqual([STATUS_IN_PROGRESS]);
  });
});

describe('操作スタック', () => {
  it('積んだ操作を最新から1件ずつ取り出す', () => {
    let history = createOperationHistory();
    history = recordOperation(history, operation({ logBefore: 'state-0', logAfter: 'state-1' }));
    history = recordOperation(history, operation({ logBefore: 'state-1', logAfter: 'state-2' }));

    const first = takeOperation(history, log('state-2'), 0);
    expect(first.kind).toBe('ready');
    if (first.kind !== 'ready') return;
    expect(first.operation.logBefore).toBe(log('state-1'));

    const second = takeOperation(first.history, log('state-1'), 0);
    expect(second.kind).toBe('ready');
    if (second.kind !== 'ready') return;
    expect(second.operation.logBefore).toBe(log('state-0'));

    expect(takeOperation(second.history, log('state-0'), 0)).toEqual({
      kind: 'none',
      history: createOperationHistory(),
    });
  });

  it('現在ログが最上位の操作後ログと一致しなければ全消去する', () => {
    let history = createOperationHistory();
    history = recordOperation(history, operation({ logBefore: 'state-0', logAfter: 'state-1' }));

    expect(takeOperation(history, log('changed'), 0)).toEqual({
      kind: 'none',
      history: createOperationHistory(),
    });
  });

  it('ログの表記ゆれだけなら一致とみなす', () => {
    const before = '| 開始 | 終了 | 分 | ノート | 切替 |\n| --- | --- | --- | --- | --- |\n';
    const after = '|開始|終了|分|ノート|切替|\n| :--- | ---: | --- | --- | :--- |\n';
    let history = createOperationHistory();
    history = recordOperation(history, operation({ logBefore: before, logAfter: after }));

    expect(takeOperation(history, log(after), 0).kind).toBe('ready');
  });

  it('21件目を積むと最古の操作を削除し、20件を保持する', () => {
    let history = createOperationHistory();
    for (let i = 0; i < UNDO_HISTORY_MAX_ENTRIES + 1; i += 1) {
      history = recordOperation(
        history,
        operation({ logBefore: `state-${i}`, logAfter: `state-${i + 1}`, recordedAt: i }),
      );
    }
    expect(history.entries).toHaveLength(UNDO_HISTORY_MAX_ENTRIES);
    expect(history.entries[0].logBefore).toBe(log('state-1'));
  });

  it('記録から24時間以上経過した操作は失効する', () => {
    const now = 100_000_000;
    let history = createOperationHistory();
    history = recordOperation(
      history,
      operation({
        logBefore: 'state-0',
        logAfter: 'state-1',
        recordedAt: now - UNDO_HISTORY_MAX_AGE_MS,
      }),
    );
    expect(pruneOperationHistory(history, now).entries).toHaveLength(0);

    let stillValid = createOperationHistory();
    stillValid = recordOperation(
      stillValid,
      operation({
        logBefore: 'state-0',
        logAfter: 'state-1',
        recordedAt: now - UNDO_HISTORY_MAX_AGE_MS + 1,
      }),
    );
    expect(pruneOperationHistory(stillValid, now).entries).toHaveLength(1);
  });
});

describe('Undo履歴', () => {
  it('連続undoをredoで新しい順に1段ずつ復元する', () => {
    const doneSnapshot = snapshot({ status: STATUS_COMPLETED, completeDate: '2026-08-14' });
    const doingSnapshot = snapshot({ status: STATUS_IN_PROGRESS });

    let history = createUndoHistory();
    history = recordUndo(
      history,
      log('state-3'),
      log('state-3'),
      log('state-2'),
      [doneSnapshot],
      1,
    );
    history = recordUndo(
      history,
      log('state-2'),
      log('state-2'),
      log('state-1'),
      [doingSnapshot],
      2,
    );
    history = recordUndo(history, log('state-1'), log('state-1'), log('state-0'), [], 3);

    const first = takeRedo(history, log('state-0'), 4);
    expect(first.kind).toBe('ready');
    if (first.kind !== 'ready') return;
    expect(first.entry.logBefore).toBe(log('state-1'));
    expect(first.entry.frontmatters).toEqual([]);

    const second = takeRedo(first.history, log('state-1'), 4);
    expect(second.kind).toBe('ready');
    if (second.kind !== 'ready') return;
    expect(second.entry.logBefore).toBe(log('state-2'));
    expect(second.entry.frontmatters).toEqual([doingSnapshot]);

    const third = takeRedo(second.history, log('state-2'), 4);
    expect(third.kind).toBe('ready');
    if (third.kind !== 'ready') return;
    expect(third.entry.logBefore).toBe(log('state-3'));
    expect(third.entry.frontmatters).toEqual([doneSnapshot]);
    expect(third.history).toEqual(createUndoHistory());
  });

  it('21件目を記録すると最古の履歴を削除し、20件を保持する', () => {
    let history = createUndoHistory();
    for (let i = 0; i < UNDO_HISTORY_MAX_ENTRIES + 1; i += 1) {
      history = pushUndo(history, `state-${i}`, `state-${i}`, `state-${i + 1}`, i);
    }

    expect(history.entries).toHaveLength(UNDO_HISTORY_MAX_ENTRIES);
    expect(history.entries[0].logBefore).toBe(log('state-1'));

    let currentLog = log('state-21');
    let redoCount = 0;
    while (true) {
      const result = takeRedo(history, currentLog, 21);
      if (result.kind !== 'ready') break;
      redoCount += 1;
      currentLog = result.entry.logBefore;
      history = result.history;
    }

    expect(redoCount).toBe(UNDO_HISTORY_MAX_ENTRIES);
    expect(currentLog).toBe(log('state-1'));
  });

  it('undoから24時間未満は有効で、24時間以上は失効する', () => {
    const now = 100_000_000;
    let history = createUndoHistory();
    history = pushUndo(history, 'state-1', 'state-1', 'state-0', now - UNDO_HISTORY_MAX_AGE_MS + 1);

    const valid = takeRedo(history, log('state-0'), now);
    expect(valid.kind).toBe('ready');

    history = createUndoHistory();
    history = pushUndo(history, 'state-1', 'state-1', 'state-0', now - UNDO_HISTORY_MAX_AGE_MS);
    const expired = takeRedo(history, log('state-0'), now);
    expect(expired).toEqual({ kind: 'none', history: createUndoHistory() });
  });

  it('現在ログが変更されていればredoを拒否して履歴を全消去する', () => {
    let history = createUndoHistory();
    history = pushUndo(history, 'state-1', 'state-1', 'state-0', 1);

    expect(takeRedo(history, log('changed'), 2)).toEqual({
      kind: 'mismatch',
      history: createUndoHistory(),
    });
  });

  it('履歴と異なるログ上で新しくundoすると旧履歴を破棄して開始する', () => {
    let history = createUndoHistory();
    history = pushUndo(history, 'state-1', 'state-1', 'state-0', 1);
    history = pushUndo(history, 'unrelated', 'unrelated', 'new-state', 2);

    expect(history.entries).toHaveLength(1);
    expect(history.entries[0].logBefore).toBe(log('unrelated'));
    expect(history.expectedLog).toBe(log('new-state'));
  });

  it('一部redo後の新しいundoは残りの履歴と両立する', () => {
    let history = createUndoHistory();
    history = pushUndo(history, 'state-3', 'state-3', 'state-2', 1);
    history = pushUndo(history, 'state-2', 'state-2', 'state-1', 2);
    history = pushUndo(history, 'state-1', 'state-1', 'state-0', 3);

    const redone = takeRedo(history, log('state-0'), 4);
    expect(redone.kind).toBe('ready');
    if (redone.kind !== 'ready') return;

    history = pushUndo(redone.history, 'state-1', 'state-1', 'state-new', 5);
    let currentLog = log('state-new');
    const restored: NormalizedLog[] = [];
    while (true) {
      const result = takeRedo(history, currentLog, 6);
      if (result.kind !== 'ready') break;
      restored.push(result.entry.logBefore);
      currentLog = result.entry.logBefore;
      history = result.history;
    }

    expect(restored).toEqual([log('state-1'), log('state-2'), log('state-3')]);
    expect(currentLog).toBe(log('state-3'));
  });

  it('ログの表記ゆれだけなら履歴を継続できる', () => {
    let history = createUndoHistory();
    const canonical = '| 開始 | 終了 | 分 | ノート | 切替 |\n| --- | --- | --- | --- | --- |\n';
    history = recordUndo(history, log(canonical), log('before'), log(canonical), [], 1);
    const variant = '|開始|終了|分|ノート|切替|\n| :--- | ---: | --- | --- | :--- |\n';
    const next = recordUndo(history, log(variant), log('after'), log('next'), [], 2);
    expect(next.entries).toHaveLength(2);
  });

  it('操作つきで記録したエントリは、redo取り出し時に操作をそのまま返す', () => {
    const beforeFrontmatter = snapshot({ status: STATUS_IN_PROGRESS, actualHours: 1.5 });
    const afterFrontmatter = snapshot({
      status: STATUS_COMPLETED,
      completeDate: '2026-08-14',
      actualHours: 2,
    });
    const completion = operation({
      kind: 'completion',
      logBefore: 'before-completion',
      logAfter: 'after-completion',
      beforeFrontmatters: [beforeFrontmatter],
      afterFrontmatters: [afterFrontmatter],
      recordedAt: 1,
    });

    let history = createUndoHistory();
    history = recordUndo(
      history,
      log('after-completion'),
      log('after-completion'),
      log('before-completion'),
      [beforeFrontmatter],
      1,
      completion,
    );

    const redone = takeRedo(history, log('before-completion'), 2);
    expect(redone.kind).toBe('ready');
    if (redone.kind !== 'ready') return;
    expect(redone.entry).toMatchObject({
      logBefore: log('after-completion'),
      logAfter: log('before-completion'),
      frontmatters: [beforeFrontmatter],
      operation: completion,
    });
  });
});
