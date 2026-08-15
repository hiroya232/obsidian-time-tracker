import { describe, expect, it } from 'vitest';
import {
  createUndoHistory,
  recordUndo,
  takeRedo,
  UNDO_HISTORY_MAX_AGE_MS,
  UNDO_HISTORY_MAX_ENTRIES,
  UndoHistory,
} from './undo';
import { normalizeLog } from './log';

function pushUndo(
  history: UndoHistory,
  currentLog: string,
  logBefore: string,
  logAfter: string,
  undoneAt: number,
): UndoHistory {
  return recordUndo(history, currentLog, logBefore, logAfter, null, undoneAt);
}

describe('Undo履歴', () => {
  it('連続undoをredoで新しい順に1段ずつ復元する', () => {
    let history = createUndoHistory();
    history = recordUndo(
      history,
      'state-3',
      'state-3',
      'state-2',
      {
        notePath: 'task.md',
        status: 'Done',
        completeDate: '2026-08-14',
      },
      1,
    );
    history = recordUndo(
      history,
      'state-2',
      'state-2',
      'state-1',
      {
        notePath: 'task.md',
        status: 'Doing',
        completeDate: undefined,
      },
      2,
    );
    history = recordUndo(history, 'state-1', 'state-1', 'state-0', null, 3);

    const first = takeRedo(history, 'state-0', 4);
    expect(first.kind).toBe('ready');
    if (first.kind !== 'ready') return;
    expect(first.entry.logBefore).toBe('state-1');
    expect(first.entry.frontmatter).toBeNull();

    const second = takeRedo(first.history, 'state-1', 4);
    expect(second.kind).toBe('ready');
    if (second.kind !== 'ready') return;
    expect(second.entry.logBefore).toBe('state-2');
    expect(second.entry.frontmatter).toEqual({
      notePath: 'task.md',
      status: 'Doing',
      completeDate: undefined,
    });

    const third = takeRedo(second.history, 'state-2', 4);
    expect(third.kind).toBe('ready');
    if (third.kind !== 'ready') return;
    expect(third.entry.logBefore).toBe('state-3');
    expect(third.entry.frontmatter).toEqual({
      notePath: 'task.md',
      status: 'Done',
      completeDate: '2026-08-14',
    });
    expect(third.history).toEqual(createUndoHistory());
  });

  it('21件目を記録すると最古の履歴を削除し、20件を保持する', () => {
    let history = createUndoHistory();
    for (let i = 0; i < UNDO_HISTORY_MAX_ENTRIES + 1; i += 1) {
      history = pushUndo(history, `state-${i}`, `state-${i}`, `state-${i + 1}`, i);
    }

    expect(history.entries).toHaveLength(UNDO_HISTORY_MAX_ENTRIES);
    expect(history.entries[0].logBefore).toBe('state-1');

    let currentLog = 'state-21';
    let redoCount = 0;
    while (true) {
      const result = takeRedo(history, currentLog, 21);
      if (result.kind !== 'ready') break;
      redoCount += 1;
      currentLog = result.entry.logBefore;
      history = result.history;
    }

    expect(redoCount).toBe(UNDO_HISTORY_MAX_ENTRIES);
    expect(currentLog).toBe('state-1');
  });

  it('undoから24時間未満は有効で、24時間以上は失効する', () => {
    const now = 100_000_000;
    let history = createUndoHistory();
    history = pushUndo(history, 'state-1', 'state-1', 'state-0', now - UNDO_HISTORY_MAX_AGE_MS + 1);

    const valid = takeRedo(history, 'state-0', now);
    expect(valid.kind).toBe('ready');

    history = createUndoHistory();
    history = pushUndo(history, 'state-1', 'state-1', 'state-0', now - UNDO_HISTORY_MAX_AGE_MS);
    const expired = takeRedo(history, 'state-0', now);
    expect(expired).toEqual({ kind: 'none', history: createUndoHistory() });
  });

  it('現在ログが変更されていればredoを拒否して履歴を全消去する', () => {
    let history = createUndoHistory();
    history = pushUndo(history, 'state-1', 'state-1', 'state-0', 1);

    expect(takeRedo(history, 'changed', 2)).toEqual({
      kind: 'mismatch',
      history: createUndoHistory(),
    });
  });

  it('履歴と異なるログ上で新しくundoすると旧履歴を破棄して開始する', () => {
    let history = createUndoHistory();
    history = pushUndo(history, 'state-1', 'state-1', 'state-0', 1);
    history = pushUndo(history, 'unrelated', 'unrelated', 'new-state', 2);

    expect(history.entries).toHaveLength(1);
    expect(history.entries[0].logBefore).toBe('unrelated');
    expect(history.expectedLog).toBe(normalizeLog('new-state'));
  });

  it('一部redo後の新しいundoは残りの履歴と両立する', () => {
    let history = createUndoHistory();
    history = pushUndo(history, 'state-3', 'state-3', 'state-2', 1);
    history = pushUndo(history, 'state-2', 'state-2', 'state-1', 2);
    history = pushUndo(history, 'state-1', 'state-1', 'state-0', 3);

    const redone = takeRedo(history, 'state-0', 4);
    expect(redone.kind).toBe('ready');
    if (redone.kind !== 'ready') return;

    history = pushUndo(redone.history, 'state-1', 'state-1', 'state-new', 5);
    let currentLog = 'state-new';
    const restored: string[] = [];
    while (true) {
      const result = takeRedo(history, currentLog, 6);
      if (result.kind !== 'ready') break;
      restored.push(result.entry.logBefore);
      currentLog = result.entry.logBefore;
      history = result.history;
    }

    expect(restored).toEqual(['state-1', 'state-2', 'state-3']);
    expect(currentLog).toBe('state-3');
  });

  it('ログの表記ゆれだけなら履歴を継続できる', () => {
    let history = createUndoHistory();
    history = recordUndo(
      history,
      '| 開始 | 終了 | 分 | ノート | 切替 |\n| --- | --- | --- | --- | --- |\n',
      'before',
      '| 開始 | 終了 | 分 | ノート | 切替 |\n| --- | --- | --- | --- | --- |\n',
      null,
      1,
    );
    const variant = '|開始|終了|分|ノート|切替|\n| :--- | ---: | --- | --- | :--- |\n';
    const next = recordUndo(history, variant, 'after', 'next', null, 2);
    expect(next.entries).toHaveLength(2);
  });

  it('非最終行を閉じる完了操作は、redo後のundo用に前後の状態を保持する', () => {
    const beforeFrontmatter = {
      notePath: 'task-a.md',
      status: 'Doing',
      completeDate: undefined,
      actualHours: 1.5,
    };
    const afterFrontmatter = {
      notePath: 'task-a.md',
      status: 'Done',
      completeDate: '2026-08-14',
      actualHours: 2,
    };
    let history = createUndoHistory();
    history = recordUndo(
      history,
      'after-completion',
      'after-completion',
      'before-completion',
      afterFrontmatter,
      1,
      'completion',
      beforeFrontmatter,
    );

    const redone = takeRedo(history, 'before-completion', 2);
    expect(redone.kind).toBe('ready');
    if (redone.kind !== 'ready') return;
    expect(redone.entry).toMatchObject({
      action: 'completion',
      logBefore: 'after-completion',
      logAfter: 'before-completion',
      frontmatter: afterFrontmatter,
      frontmatterBefore: beforeFrontmatter,
    });
  });
});
