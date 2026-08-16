import { describe, expect, it } from 'vitest';
import {
  createUndoHistory,
  recordUndo,
  takeRedo,
  UNDO_HISTORY_MAX_AGE_MS,
  UNDO_HISTORY_MAX_ENTRIES,
  UndoHistory,
} from './undo';
import { normalizeLog, NormalizedLog } from './log';

/**
 * 履歴の比較は正規形どうしで行う（正規化は vault から読んだ文字列に対して呼び出し側が1度だけ行う）。
 * テストでも同じ約束に合わせ、ログ文字列は normalizeLog を通してから渡す。
 */
const log = (value: string) => normalizeLog(value);

function pushUndo(
  history: UndoHistory,
  currentLog: string,
  logBefore: string,
  logAfter: string,
  undoneAt: number,
): UndoHistory {
  return recordUndo(history, log(currentLog), log(logBefore), log(logAfter), null, undoneAt);
}

describe('Undo履歴', () => {
  it('連続undoをredoで新しい順に1段ずつ復元する', () => {
    let history = createUndoHistory();
    history = recordUndo(
      history,
      log('state-3'),
      log('state-3'),
      log('state-2'),
      {
        notePath: 'task.md',
        status: 'Done',
        completeDate: '2026-08-14',
      },
      1,
    );
    history = recordUndo(
      history,
      log('state-2'),
      log('state-2'),
      log('state-1'),
      {
        notePath: 'task.md',
        status: 'Doing',
        completeDate: undefined,
      },
      2,
    );
    history = recordUndo(history, log('state-1'), log('state-1'), log('state-0'), null, 3);

    const first = takeRedo(history, log('state-0'), 4);
    expect(first.kind).toBe('ready');
    if (first.kind !== 'ready') return;
    expect(first.entry.logBefore).toBe(log('state-1'));
    expect(first.entry.frontmatter).toBeNull();

    const second = takeRedo(first.history, log('state-1'), 4);
    expect(second.kind).toBe('ready');
    if (second.kind !== 'ready') return;
    expect(second.entry.logBefore).toBe(log('state-2'));
    expect(second.entry.frontmatter).toEqual({
      notePath: 'task.md',
      status: 'Doing',
      completeDate: undefined,
    });

    const third = takeRedo(second.history, log('state-2'), 4);
    expect(third.kind).toBe('ready');
    if (third.kind !== 'ready') return;
    expect(third.entry.logBefore).toBe(log('state-3'));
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
    history = recordUndo(
      history,
      log('| 開始 | 終了 | 分 | ノート | 切替 |\n| --- | --- | --- | --- | --- |\n'),
      log('before'),
      log('| 開始 | 終了 | 分 | ノート | 切替 |\n| --- | --- | --- | --- | --- |\n'),
      null,
      1,
    );
    const variant = '|開始|終了|分|ノート|切替|\n| :--- | ---: | --- | --- | :--- |\n';
    const next = recordUndo(history, log(variant), log('after'), log('next'), null, 2);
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
      log('after-completion'),
      log('after-completion'),
      log('before-completion'),
      afterFrontmatter,
      1,
      'completion',
      beforeFrontmatter,
    );

    const redone = takeRedo(history, log('before-completion'), 2);
    expect(redone.kind).toBe('ready');
    if (redone.kind !== 'ready') return;
    expect(redone.entry).toMatchObject({
      action: 'completion',
      logBefore: log('after-completion'),
      logAfter: log('before-completion'),
      frontmatter: afterFrontmatter,
      frontmatterBefore: beforeFrontmatter,
    });
  });
});
