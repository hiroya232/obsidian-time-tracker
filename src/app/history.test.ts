import { describe, expect, it } from 'vitest';
import { Frontmatter } from '../core/frontmatter';
import { normalizeLog } from '../core/log';
import { STATUS_COMPLETED, STATUS_IN_PROGRESS, STATUS_PAUSED } from '../core/status';
import { UNDO_HISTORY_MAX_AGE_MS, UNDO_HISTORY_MAX_ENTRIES } from '../core/undo';
import { PluginDisposedError } from './operation-runner';
import { createHarness, Harness, LOG_PATH } from './testing/harness';
import { noteRefOf } from './testing/in-memory-ports';

const ALPHA = '_Tasks/Alpha.md';
const BETA = '_Tasks/Beta.md';
const UNRELATED = '_Tasks/Unrelated.md';

const HEADER = '| 開始 | 終了 | 分 | 対象ノート | 終了理由 |';
const SEPARATOR = '| --- | --- | --- | --- | --- |';
const MULTIPLE_OPEN_WARNING = '⚠️ 未終了のセッションが複数あります。time-log.md を確認してください';
const NO_SNAPSHOT_SUFFIX =
  '（記録が無いため status・start_date・completion_date は変更していません）';
const NOTHING_TO_REDO = 'やり直せる操作がありません';
const REDO_REFUSED = 'ログが変更されているため、やり直せません';
const REDONE = '取り消しをやり直しました';

// ログ本体の正規形（シリアライザの出力と同じ書式）。
const ALPHA_0816 = '| 2026-08-16 09:00 | 2026-08-16 09:30 | 30 | [[Alpha]] |  |';
const ALPHA_0817 = '| 2026-08-17 09:00 | 2026-08-17 10:00 | 60 | [[Alpha]] |  |';
const ALPHA_OPEN = '| 2026-08-18 09:00 |  |  | [[Alpha]] |  |';
const ALPHA_SWITCHED = '| 2026-08-18 09:00 | 2026-08-18 10:00 | 60 | [[Alpha]] | 自動切替 |';
const BETA_OPEN = '| 2026-08-18 10:00 |  |  | [[Beta]] |  |';
const BETA_OPEN_EARLY = '| 2026-08-18 08:00 |  |  | [[Beta]] |  |';

function logOf(...lines: string[]): string {
  return [HEADER, SEPARATOR, ...lines].join('\n') + '\n';
}

/** 計測中のノート（累計 1 時間、日別内訳あり）。 */
const ALPHA_WORKING: Frontmatter = {
  task_status: STATUS_IN_PROGRESS,
  start_date: '2026-08-17',
  actual_workload: 1,
  daily_minutes: ['2026-08-17 60'],
};

function setup(log: string, notes: { alpha?: Frontmatter; beta?: Frontmatter } = {}) {
  return createHarness(log, { notes: { [ALPHA]: notes.alpha ?? {}, [BETA]: notes.beta ?? {} } });
}

/** ログ全文と、全ノートの frontmatter。undo・redo で元の状態へ戻ったことの比較に使う。 */
function stateOf(t: Harness) {
  return {
    log: t.logStore.currentContent(),
    alpha: t.taskNotes.frontmatterOf(ALPHA),
    beta: t.taskNotes.frontmatterOf(BETA),
  };
}

/** ログ（正本）から導いた累計と日別内訳が、ノートの frontmatter と一致することを確かめる。 */
function expectDerivedValuesMatchLog(t: Harness, path: string): void {
  const derived = t.derivedValuesFromLog(path);
  const frontmatter = t.taskNotes.frontmatterOf(path);
  expect(frontmatter.actual_workload).toBe(derived.actualHours);
  expect(frontmatter.daily_minutes).toEqual(derived.dailyMinutes);
}

// --- 開始・停止・完了の操作 ---
// 実際のユースケース（Tracking）で操作し、結果は History へ記録される。時刻は操作の時刻に固定する。

async function startTracking(t: Harness, path: string, at: string): Promise<void> {
  t.setNow(at);
  await t.tracking.start(noteRefOf(path));
}

async function stopTracking(t: Harness, at: string): Promise<void> {
  t.setNow(at);
  await t.tracking.stop();
}

async function completeTask(t: Harness, path: string, at: string): Promise<void> {
  t.setNow(at);
  await t.tracking.complete(noteRefOf(path));
}

describe('History.undo（操作スタックに対応する操作がある場合）', () => {
  it('停止を取り消すと、ログと frontmatter が操作前に戻り、累計と daily_minutes がログの集計と一致する', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    const before = stateOf(t);

    await stopTracking(t, '2026-08-18 10:30');
    // 停止後: ステータスは保留、累計は 60 + 90 分 = 2.5 時間。
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_PAUSED,
      start_date: '2026-08-17',
      actual_workload: 2.5,
      daily_minutes: ['2026-08-18 90', '2026-08-17 60'],
    });
    t.refreshedEntries.length = 0;

    await t.history.undo();

    expect(stateOf(t)).toStrictEqual(before);
    expectDerivedValuesMatchLog(t, ALPHA);
    expect(t.notifier.messages).toEqual(['「Alpha」の終了を取り消し、計測を再開しました']);
    // 計測中セッションの表示は、復元したログの未終了行へ戻る。
    expect(t.refreshedEntries).toHaveLength(1);
    expect(t.refreshedEntries[0].map((entry) => entry.end)).toEqual([null, '2026-08-17 10:00']);
  });

  it('自動切替を伴う開始を取り消すと、前のノートも対象ノートも操作前に戻る', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), {
      alpha: ALPHA_WORKING,
      beta: { task_status: '10_Todo' },
    });
    const before = stateOf(t);

    await startTracking(t, BETA, '2026-08-18 10:00');
    expect(t.taskNotes.frontmatterOf(ALPHA).task_status).toBe(STATUS_PAUSED);
    expect(t.taskNotes.frontmatterOf(BETA)).toStrictEqual({
      task_status: STATUS_IN_PROGRESS,
      start_date: '2026-08-18',
    });
    t.journal.length = 0;

    await t.history.undo();

    // 操作前に無かった start_date は削除される（undefined のキーも残さない）。
    expect(stateOf(t)).toStrictEqual(before);
    expectDerivedValuesMatchLog(t, ALPHA);
    expect(t.notifier.messages).toEqual(['「Beta」の開始を取り消しました']);
    // 書き込みは、ログ1回 → ノートごとに（復元1回 + 派生値の同期1回）。同期する値が無いノートは復元だけ。
    expect(t.journal).toEqual(['log', `note:${ALPHA}`, `note:${ALPHA}`, `note:${BETA}`]);
  });

  it('完了を取り消すと、ステータスと完了日が操作前に戻る', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    const before = stateOf(t);

    await completeTask(t, ALPHA, '2026-08-18 10:30');
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_COMPLETED,
      start_date: '2026-08-17',
      completion_date: '2026-08-18',
      actual_workload: 2.5,
      daily_minutes: ['2026-08-18 90', '2026-08-17 60'],
    });

    await t.history.undo();

    expect(stateOf(t)).toStrictEqual(before);
    expectDerivedValuesMatchLog(t, ALPHA);
    expect(t.notifier.messages).toEqual(['「Alpha」の完了を取り消しました']);
  });

  it('対象のノートが無いスナップショットは飛ばし、通知にノート名を付けない', async () => {
    const t = setup(logOf(ALPHA_0817));
    const logBefore = normalizeLog(logOf(ALPHA_0817));
    const logAfter = normalizeLog(logOf(BETA_OPEN, ALPHA_0817));
    t.logStore.editExternally(logAfter);
    t.history.record({
      kind: 'start',
      logBefore,
      logAfter,
      beforeFrontmatters: [
        {
          notePath: '_Tasks/Missing.md',
          status: '10_Todo',
          startDate: undefined,
          completeDate: undefined,
          actualHours: undefined,
        },
      ],
      afterFrontmatters: [],
    });
    t.journal.length = 0;

    await t.history.undo();

    expect(t.logStore.currentContent()).toBe(logBefore);
    expect(t.notifier.messages).toEqual(['開始を取り消しました']);
    expect(t.journal).toEqual(['log']);
  });

  it('復元後のログに未終了行が複数あると、重複の警告を出してから取り消しを通知する', async () => {
    const t = setup(logOf(ALPHA_OPEN, BETA_OPEN_EARLY, ALPHA_0817), { alpha: ALPHA_WORKING });

    await stopTracking(t, '2026-08-18 10:30');
    expect(t.notifier.messages).toEqual([]);

    await t.history.undo();

    expect(t.notifier.messages).toEqual([
      MULTIPLE_OPEN_WARNING,
      '「Alpha」の終了を取り消し、計測を再開しました',
    ]);
  });

  it('操作がまったく無いログでは、取り消す操作が無いことを通知して何も書かない', async () => {
    const t = setup(logOf());

    await t.history.undo();

    expect(t.notifier.messages).toEqual(['取り消す操作がありません']);
    expect(t.logStore.writes).toEqual([]);
    expect(t.taskNotes.mutations).toEqual([]);
  });

  it('dispose 後はログも frontmatter も書かずに PluginDisposedError で中断する', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    await stopTracking(t, '2026-08-18 10:30');
    const afterStop = stateOf(t);
    t.notifier.messages.length = 0;

    t.dispose();

    await expect(t.history.undo()).rejects.toBeInstanceOf(PluginDisposedError);
    expect(stateOf(t)).toStrictEqual(afterStop);
    expect(t.notifier.messages).toEqual([]);
  });
});

describe('History.redo', () => {
  it('取り消した操作をやり直すと、操作後のログと frontmatter に戻る', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), {
      alpha: ALPHA_WORKING,
      beta: { task_status: '10_Todo' },
    });
    // 操作の影響を受けないノートは、累計がログと食い違っていても触らない。
    t.taskNotes.add(UNRELATED, { actual_workload: 9 });
    await startTracking(t, BETA, '2026-08-18 10:00');
    const afterOperation = stateOf(t);
    await t.history.undo();
    t.notifier.messages.length = 0;
    t.journal.length = 0;

    await t.history.redo();

    expect(stateOf(t)).toStrictEqual(afterOperation);
    expectDerivedValuesMatchLog(t, ALPHA);
    expect(t.notifier.messages).toEqual([REDONE]);
    expect(t.journal).toEqual(['log', `note:${ALPHA}`, `note:${ALPHA}`, `note:${BETA}`]);
    expect(t.taskNotes.frontmatterOf(UNRELATED)).toStrictEqual({ actual_workload: 9 });
  });

  it('やり直した操作は操作スタックへ積み直され、直後の undo で frontmatter ごと戻せる', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    const before = stateOf(t);
    await stopTracking(t, '2026-08-18 10:30');
    await t.history.undo();
    await t.history.redo();
    t.notifier.messages.length = 0;

    await t.history.undo();

    expect(stateOf(t)).toStrictEqual(before);
    // スナップショットを使う取り消しなので、フォールバックの注記は付かない。
    expect(t.notifier.messages).toEqual(['「Alpha」の終了を取り消し、計測を再開しました']);
  });

  it('3操作を連続で undo し、redo で逆順に1段ずつ復元する', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    const states = [stateOf(t)];
    await stopTracking(t, '2026-08-18 10:30');
    states.push(stateOf(t));
    await startTracking(t, ALPHA, '2026-08-18 11:00');
    states.push(stateOf(t));
    await completeTask(t, ALPHA, '2026-08-18 11:30');
    states.push(stateOf(t));

    for (const expected of [states[2], states[1], states[0]]) {
      await t.history.undo();
      expect(stateOf(t)).toStrictEqual(expected);
      expectDerivedValuesMatchLog(t, ALPHA);
    }
    for (const expected of [states[1], states[2], states[3]]) {
      await t.history.redo();
      expect(stateOf(t)).toStrictEqual(expected);
      expectDerivedValuesMatchLog(t, ALPHA);
    }

    t.notifier.messages.length = 0;
    await t.history.redo();
    expect(t.notifier.messages).toEqual([NOTHING_TO_REDO]);
  });

  it('一部だけ redo した後に新しく undo しても、残りの履歴を維持して往復できる', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), {
      alpha: ALPHA_WORKING,
      beta: { task_status: '10_Todo' },
    });
    await stopTracking(t, '2026-08-18 10:30');
    const afterStop = stateOf(t);
    await startTracking(t, BETA, '2026-08-18 11:00');
    const afterStart = stateOf(t);
    await t.history.undo();
    await t.history.undo();
    await t.history.redo();
    expect(stateOf(t)).toStrictEqual(afterStop);

    await t.history.undo();
    await t.history.redo();
    await t.history.redo();

    expect(stateOf(t)).toStrictEqual(afterStart);
  });

  it('undo も redo もまだ無いときは、やり直せる操作が無いことを通知して何も書かない', async () => {
    const t = setup(logOf(ALPHA_0817));

    await t.history.redo();

    expect(t.notifier.messages).toEqual([NOTHING_TO_REDO]);
    expect(t.logStore.writes).toEqual([]);
  });

  it('スナップショットの無いフォールバック undo のやり直しは、vault 全体の累計を再計算する', async () => {
    // Beta はログに記録が無いのに、累計と日別内訳が残っている。
    const t = setup(logOf(ALPHA_0817), {
      alpha: { task_status: STATUS_PAUSED },
      beta: { actual_workload: 9, daily_minutes: ['2026-08-01 540'] },
    });
    await t.history.undo();
    expect(t.taskNotes.frontmatterOf(BETA).actual_workload).toBe(9);
    t.notifier.messages.length = 0;

    await t.history.redo();

    expect(t.logStore.currentContent()).toBe(logOf(ALPHA_0817));
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_PAUSED,
      actual_workload: 1,
      daily_minutes: ['2026-08-17 60'],
    });
    expect(t.taskNotes.frontmatterOf(BETA)).toStrictEqual({ actual_workload: 0 });
    expect(t.notifier.messages).toEqual([REDONE]);
  });

  it('復元するログに未終了行が複数あると、警告を出してからやり直しを通知する', async () => {
    const t = setup(logOf(ALPHA_OPEN));
    const logBefore = normalizeLog(logOf(ALPHA_OPEN));
    const logAfter = normalizeLog(logOf(BETA_OPEN, ALPHA_OPEN));
    t.logStore.editExternally(logAfter);
    t.history.record({
      kind: 'start',
      logBefore,
      logAfter,
      beforeFrontmatters: [],
      afterFrontmatters: [],
    });
    await t.history.undo();
    t.notifier.messages.length = 0;

    await t.history.redo();

    expect(t.logStore.currentContent()).toBe(logAfter);
    expect(t.notifier.messages).toEqual([MULTIPLE_OPEN_WARNING, REDONE]);
  });
});

describe('履歴の失効', () => {
  it('新しい操作を記録すると、redo 履歴は失効する', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), {
      alpha: ALPHA_WORKING,
      beta: { task_status: '10_Todo' },
    });
    await stopTracking(t, '2026-08-18 10:30');
    await t.history.undo();
    await startTracking(t, BETA, '2026-08-18 11:00');
    const afterNewOperation = stateOf(t);
    t.notifier.messages.length = 0;

    await t.history.redo();

    expect(t.notifier.messages).toEqual([NOTHING_TO_REDO]);
    expect(stateOf(t)).toStrictEqual(afterNewOperation);
  });

  it('操作スタックは20件までで、21件目以降はフォールバックの取り消しになる', async () => {
    const t = setup(logOf(), { alpha: { task_status: '10_Todo' } });
    const states: ReturnType<typeof stateOf>[] = [];
    for (let i = 0; i < UNDO_HISTORY_MAX_ENTRIES + 1; i += 1) {
      const hour = String(8 + Math.floor(i / 2)).padStart(2, '0');
      if (i % 2 === 0) {
        await startTracking(t, ALPHA, `2026-08-18 ${hour}:00`);
      } else {
        await stopTracking(t, `2026-08-18 ${hour}:30`);
      }
      states.push(stateOf(t));
    }

    for (let i = 0; i < UNDO_HISTORY_MAX_ENTRIES + 1; i += 1) {
      await t.history.undo();
    }

    const notices = t.notifier.messages;
    expect(notices).toHaveLength(UNDO_HISTORY_MAX_ENTRIES + 1);
    // 先頭の20件はスナップショットで取り消し、最古の操作はフォールバックになる。
    expect(
      notices.slice(0, UNDO_HISTORY_MAX_ENTRIES).some((m) => m.includes(NO_SNAPSHOT_SUFFIX)),
    ).toBe(false);
    expect(notices[UNDO_HISTORY_MAX_ENTRIES]).toBe(
      `「Alpha」の開始を取り消しました${NO_SNAPSHOT_SUFFIX}`,
    );
    expect(t.logStore.currentContent()).toBe(logOf());

    // redo 履歴も20件までで、最も新しい undo は残らない（操作20の取り消しが失効する）。
    for (let i = 0; i < UNDO_HISTORY_MAX_ENTRIES; i += 1) {
      await t.history.redo();
    }
    expect(stateOf(t)).toStrictEqual(states[UNDO_HISTORY_MAX_ENTRIES - 1]);
    t.notifier.messages.length = 0;
    await t.history.redo();
    expect(t.notifier.messages).toEqual([NOTHING_TO_REDO]);
  });

  it('記録から24時間未満の操作はスナップショットで取り消せる', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    const before = stateOf(t);
    await stopTracking(t, '2026-08-18 10:30');

    t.advance(UNDO_HISTORY_MAX_AGE_MS - 1);
    await t.history.undo();

    expect(stateOf(t)).toStrictEqual(before);
    expect(t.notifier.messages).toEqual(['「Alpha」の終了を取り消し、計測を再開しました']);
  });

  it('記録から24時間経った操作は失効し、フォールバックでログだけを巻き戻す', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    await stopTracking(t, '2026-08-18 10:30');

    t.advance(UNDO_HISTORY_MAX_AGE_MS);
    await t.history.undo();

    expect(t.logStore.currentContent()).toBe(logOf(ALPHA_OPEN, ALPHA_0817));
    // ステータスは推測で戻さない。累計はログから再計算する。
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_PAUSED,
      start_date: '2026-08-17',
      actual_workload: 1,
      daily_minutes: ['2026-08-17 60'],
    });
    expect(t.notifier.messages).toEqual([
      `「Alpha」の終了を取り消し、計測を再開しました${NO_SNAPSHOT_SUFFIX}`,
    ]);
  });

  it('undo から24時間未満の redo は実行でき、やり直した操作の有効期限は仕切り直される', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    const before = stateOf(t);
    await stopTracking(t, '2026-08-18 10:30');
    const afterStop = stateOf(t);
    await t.history.undo();

    t.advance(UNDO_HISTORY_MAX_AGE_MS - 1);
    await t.history.redo();
    expect(stateOf(t)).toStrictEqual(afterStop);

    // 記録からは24時間を超えているが、redo で積み直した時点から数えるため取り消せる。
    t.advance(UNDO_HISTORY_MAX_AGE_MS - 1);
    await t.history.undo();
    expect(stateOf(t)).toStrictEqual(before);
  });

  it('undo から24時間経った redo は失効し、何も書かない', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    await stopTracking(t, '2026-08-18 10:30');
    await t.history.undo();
    const afterUndo = stateOf(t);
    t.notifier.messages.length = 0;

    t.advance(UNDO_HISTORY_MAX_AGE_MS);
    await t.history.redo();

    expect(t.notifier.messages).toEqual([NOTHING_TO_REDO]);
    expect(stateOf(t)).toStrictEqual(afterUndo);
  });
});

describe('History.reset（ログファイルのパス変更・unload）', () => {
  it('reset 後は、新しいログに取り消す行が無ければ undo できない', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    await stopTracking(t, '2026-08-18 10:30');

    t.history.reset();
    // ログファイルのパスを変えると、読み込み先は別の（空の）ログになる。
    t.logStore.editExternally(logOf());
    const writesBefore = t.logStore.writes.length;
    const mutationsBefore = t.taskNotes.mutations.length;
    t.notifier.messages.length = 0;
    await t.history.undo();

    expect(t.notifier.messages).toEqual(['取り消す操作がありません']);
    expect(t.logStore.writes).toHaveLength(writesBefore);
    expect(t.taskNotes.mutations).toHaveLength(mutationsBefore);
  });

  it('reset 後は、同じログでもスナップショットを使わず、ログの巻き戻しだけを行う', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    await stopTracking(t, '2026-08-18 10:30');

    t.history.reset();
    t.notifier.messages.length = 0;
    await t.history.undo();

    expect(t.taskNotes.frontmatterOf(ALPHA).task_status).toBe(STATUS_PAUSED);
    expect(t.notifier.messages).toEqual([
      `「Alpha」の終了を取り消し、計測を再開しました${NO_SNAPSHOT_SUFFIX}`,
    ]);
  });

  it('reset 後は redo もできない', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    await stopTracking(t, '2026-08-18 10:30');
    await t.history.undo();
    const afterUndo = stateOf(t);

    t.history.reset();
    t.notifier.messages.length = 0;
    await t.history.redo();

    expect(t.notifier.messages).toEqual([NOTHING_TO_REDO]);
    expect(stateOf(t)).toStrictEqual(afterUndo);
  });

  it('並べ替えでログ全文が変わると、操作スタックと redo 履歴が消える', async () => {
    // エントリ行が昇順に並んでいるため、並べ替えでログ全文が変わる。
    const t = setup(logOf(ALPHA_0816, ALPHA_0817), { alpha: { task_status: STATUS_PAUSED } });
    await startTracking(t, BETA, '2026-08-18 09:00');
    await t.history.undo();

    await t.recalculation.sortLogDescending();
    t.notifier.messages.length = 0;
    await t.history.redo();

    // 履歴が残っていれば「ログが変更されている」という拒否になる。
    expect(t.notifier.messages).toEqual([NOTHING_TO_REDO]);
  });
});

describe('現在のログが履歴の記録と一致しない場合', () => {
  /** 操作後のログに対して、プラグイン外から Alpha の過去のセッションを 15 分延ばす。 */
  function editExternally(t: Harness): void {
    const edited = t.logStore
      .currentContent()
      .replace('| 2026-08-17 10:00 | 60 |', '| 2026-08-17 10:15 | 75 |');
    expect(edited).not.toBe(t.logStore.currentContent());
    t.logStore.editExternally(edited);
  }

  it('undo は、操作スタックを全消去してフォールバックの取り消しになる', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), {
      alpha: ALPHA_WORKING,
      beta: { task_status: '10_Todo' },
    });
    await stopTracking(t, '2026-08-18 10:30');
    await startTracking(t, BETA, '2026-08-18 11:00');
    editExternally(t);
    t.notifier.messages.length = 0;

    await t.history.undo();
    await t.history.undo();

    // Beta の開始は取り消されるが、status・start_date は戻らない。下位の stop 操作にも到達できない。
    expect(t.taskNotes.frontmatterOf(BETA)).toStrictEqual({
      task_status: STATUS_IN_PROGRESS,
      start_date: '2026-08-18',
    });
    expect(t.notifier.messages).toEqual([
      `「Beta」の開始を取り消しました${NO_SNAPSHOT_SUFFIX}`,
      `「Alpha」の終了を取り消し、計測を再開しました${NO_SNAPSHOT_SUFFIX}`,
    ]);
    // 手修正した内容（75 分）は保たれ、累計はそこから再計算される。
    expect(t.taskNotes.frontmatterOf(ALPHA).actual_workload).toBe(1.25);
  });

  it('redo は、実行せずに履歴を全消去する', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    await stopTracking(t, '2026-08-18 10:30');
    await t.history.undo();
    editExternally(t);
    const edited = stateOf(t);
    t.notifier.messages.length = 0;

    await t.history.redo();
    await t.history.redo();

    expect(t.notifier.messages).toEqual([REDO_REFUSED, NOTHING_TO_REDO]);
    expect(stateOf(t)).toStrictEqual(edited);
  });

  it('redo は、設定のログファイルが存在しないときも実行せずに履歴を全消去する', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { alpha: ALPHA_WORKING });
    await stopTracking(t, '2026-08-18 10:30');
    await t.history.undo();
    const afterUndo = stateOf(t);
    t.notifier.messages.length = 0;

    t.settings.logFilePath = 'moved.md';
    await t.history.redo();
    t.settings.logFilePath = LOG_PATH;
    await t.history.redo();

    expect(t.notifier.messages).toEqual([REDO_REFUSED, NOTHING_TO_REDO]);
    expect(stateOf(t)).toStrictEqual(afterUndo);
  });
});

describe('フォールバックの取り消し（操作スタックに対応する操作が無い場合）', () => {
  it('終了を取り消すと、ログを再オープンし、累計だけを再計算する', async () => {
    const t = setup(logOf(ALPHA_0817), {
      alpha: { task_status: STATUS_PAUSED, actual_workload: 9 },
    });

    await t.history.undo();

    expect(t.logStore.currentContent()).toBe(logOf('| 2026-08-17 09:00 |  |  | [[Alpha]] |  |'));
    // 未終了行は集計に含まれないため、累計は 0 に戻る。ステータスは変えない。
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_PAUSED,
      actual_workload: 0,
    });
    expect(t.notifier.messages).toEqual([
      `「Alpha」の終了を取り消し、計測を再開しました${NO_SNAPSHOT_SUFFIX}`,
    ]);
  });

  it('自動切替で始めた計測を取り消すと、前のノートの計測を再開し、両方の累計を再計算する', async () => {
    const t = setup(logOf(BETA_OPEN, ALPHA_SWITCHED, ALPHA_0817), {
      alpha: { task_status: STATUS_PAUSED, actual_workload: 2, daily_minutes: ['stale'] },
      beta: { task_status: STATUS_IN_PROGRESS, actual_workload: 3, daily_minutes: ['stale'] },
    });

    await t.history.undo();

    expect(t.logStore.currentContent()).toBe(logOf(ALPHA_OPEN, ALPHA_0817));
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_PAUSED,
      actual_workload: 1,
      daily_minutes: ['2026-08-17 60'],
    });
    expect(t.taskNotes.frontmatterOf(BETA)).toStrictEqual({
      task_status: STATUS_IN_PROGRESS,
      actual_workload: 0,
    });
    expect(t.notifier.messages).toEqual([`「Beta」の開始を取り消しました${NO_SNAPSHOT_SUFFIX}`]);
  });
});
