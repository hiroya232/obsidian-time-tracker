import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { Frontmatter } from '../core/frontmatter';
import { normalizeLog } from '../core/log';
import type { TimeTrackerSettings } from '../core/settings';
import { STATUS_COMPLETED, STATUS_IN_PROGRESS, STATUS_PAUSED } from '../core/status';
import { createHarness, Harness } from './testing/harness';
import { noteRefOf } from './testing/in-memory-ports';

const ALPHA = '_Tasks/Alpha.md';
const BETA = '_Tasks/Beta.md';
const OUTSIDE = 'Inbox/Outside.md';

const HEADER = '| 開始 | 終了 | 分 | 対象ノート | 終了理由 |';
const SEPARATOR = '| --- | --- | --- | --- | --- |';
const MULTIPLE_OPEN_WARNING = '⚠️ 未終了のセッションが複数あります。time-log.md を確認してください';
const NO_SNAPSHOT_SUFFIX =
  '（記録が無いため status・start_date・completion_date は変更していません）';
const FRONTMATTER_FAILURE_LOG =
  'Time tracker: frontmatter update failed after the log was committed';
const RECALCULATION_FAILURE_LOG =
  'Time tracker: recalculation after frontmatter failure also failed';

// ログ本体の正規形（シリアライザの出力と同じ書式）。
const ALPHA_0817 = '| 2026-08-17 09:00 | 2026-08-17 10:00 | 60 | [[Alpha]] |  |';
const ALPHA_OPEN = '| 2026-08-18 09:00 |  |  | [[Alpha]] |  |';
const ALPHA_OPEN_EARLY = '| 2026-08-18 08:00 |  |  | [[Alpha]] |  |';
/** ALPHA_OPEN を 2026-08-18 10:30 に停止した行。 */
const ALPHA_CLOSED = '| 2026-08-18 09:00 | 2026-08-18 10:30 | 90 | [[Alpha]] |  |';
/** ALPHA_OPEN を 2026-08-18 10:00 に自動切替で閉じた行。 */
const ALPHA_SWITCHED = '| 2026-08-18 09:00 | 2026-08-18 10:00 | 60 | [[Alpha]] | 自動切替 |';
const BETA_OPEN = '| 2026-08-18 10:00 |  |  | [[Beta]] |  |';
const BETA_OPEN_EARLY = '| 2026-08-18 08:00 |  |  | [[Beta]] |  |';
const GHOST_OPEN = '| 2026-08-18 07:00 |  |  | [[Ghost]] |  |';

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

function setup(
  log: string,
  notes: Record<string, Frontmatter> = {},
  settings: Partial<TimeTrackerSettings> = {},
) {
  return createHarness(log, { notes, settings });
}

/** ログ全文と、Alpha・Beta の frontmatter。undo で元の状態へ戻ったことの比較に使う。 */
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

beforeEach(() => {
  vi.spyOn(console, 'error').mockImplementation(() => undefined);
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe('Tracking.stop', () => {
  it('停止すると、着手中が保留へ変わり、累計と daily_minutes がログの集計値と一致する', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { [ALPHA]: ALPHA_WORKING });
    const record = vi.spyOn(t.history, 'record');
    t.setNow('2026-08-18 10:30');

    await t.tracking.stop();

    expect(t.logStore.currentContent()).toBe(logOf(ALPHA_CLOSED, ALPHA_0817));
    // 終了理由は空（自動切替ではない）。累計は 60 + 90 分 = 2.5 時間で、日別内訳は日付の降順。
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_PAUSED,
      start_date: '2026-08-17',
      actual_workload: 2.5,
      daily_minutes: ['2026-08-18 90', '2026-08-17 60'],
    });
    expectDerivedValuesMatchLog(t, ALPHA);
    // 書き込みはログ（正本）が先で、ノートは1回だけ。
    expect(t.journal).toEqual(['log', `note:${ALPHA}`]);
    expect(t.notifier.messages).toEqual([]);
    // 計測中セッションの表示は、閉じた後のログへ合わせる。
    expect(t.refreshedEntries).toHaveLength(1);
    expect(t.refreshedEntries[0].map((entry) => entry.end)).toEqual([
      '2026-08-18 10:30',
      '2026-08-17 10:00',
    ]);
    expect(record).toHaveBeenCalledTimes(1);
    expect(record).toHaveBeenCalledWith(expect.objectContaining({ kind: 'stop' }));
  });

  it('着手中以外のステータスは上書きせず、実績だけを更新する', async () => {
    const t = setup(logOf(ALPHA_OPEN), { [ALPHA]: { task_status: '10_Backlog' } });
    t.setNow('2026-08-18 10:30');

    await t.tracking.stop();

    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: '10_Backlog',
      actual_workload: 1.5,
      daily_minutes: ['2026-08-18 90'],
    });
  });

  it('同じノートの未終了行が他に残っていれば、ステータスを保留にせず実績だけを更新する', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_OPEN_EARLY), {
      [ALPHA]: { task_status: STATUS_IN_PROGRESS },
    });
    t.setNow('2026-08-18 10:30');

    await t.tracking.stop();

    // 開始時刻が最も新しい未終了行（09:00）だけが閉じる。
    expect(t.logStore.currentContent()).toBe(logOf(ALPHA_CLOSED, ALPHA_OPEN_EARLY));
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_IN_PROGRESS,
      actual_workload: 1.5,
      daily_minutes: ['2026-08-18 90'],
    });
  });

  it('日別内訳を作らない設定では、daily_minutes に触らない', async () => {
    const t = setup(
      logOf(ALPHA_OPEN),
      { [ALPHA]: { task_status: STATUS_IN_PROGRESS, daily_minutes: ['手で書いた値'] } },
      { dailyMinutesEnabled: false },
    );
    t.setNow('2026-08-18 10:30');

    await t.tracking.stop();

    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_PAUSED,
      actual_workload: 1.5,
      daily_minutes: ['手で書いた値'],
    });
  });

  it('計測中でないときは、通知だけ出して何も書かない', async () => {
    const t = setup(logOf(ALPHA_0817), { [ALPHA]: { task_status: STATUS_PAUSED } });
    const record = vi.spyOn(t.history, 'record');

    await t.tracking.stop();

    expect(t.notifier.messages).toEqual(['計測中のノートはありません']);
    expect(t.logStore.writes).toEqual([]);
    expect(t.taskNotes.mutations).toEqual([]);
    expect(t.refreshedEntries).toEqual([]);
    expect(record).not.toHaveBeenCalled();
  });

  it('止め忘れて長時間経っていても自動では止めず、停止時に実際の経過時間をそのまま記録する', async () => {
    const t = setup(logOf('| 2026-08-15 09:00 |  |  | [[Alpha]] |  |'), {
      [ALPHA]: { task_status: STATUS_IN_PROGRESS },
    });
    t.setNow('2026-08-18 10:30');

    await t.tracking.stop();

    // 3日と 1.5 時間 = 4410 分 → 73.5 時間。
    expect(t.logStore.currentContent()).toBe(
      logOf('| 2026-08-15 09:00 | 2026-08-18 10:30 | 4410 | [[Alpha]] |  |'),
    );
    expect(t.taskNotes.frontmatterOf(ALPHA).actual_workload).toBe(73.5);
  });

  it('計測中の行がリンク解決できないノートを指していても、ログだけを閉じて frontmatter には触れない', async () => {
    const t = setup(logOf(GHOST_OPEN), { [ALPHA]: {} });
    t.setNow('2026-08-18 10:30');

    await t.tracking.stop();

    expect(t.logStore.currentContent()).toBe(
      logOf('| 2026-08-18 07:00 | 2026-08-18 10:30 | 210 | [[Ghost]] |  |'),
    );
    expect(t.taskNotes.mutations).toEqual([]);
    expect(t.notifier.messages).toEqual([]);
    expect(t.refreshedEntries).toHaveLength(1);
  });

  it('対象フォルダの外のノートも、通常どおり停止できる', async () => {
    const t = setup(logOf('| 2026-08-18 09:00 |  |  | [[Outside]] |  |'), {
      [OUTSIDE]: { task_status: STATUS_IN_PROGRESS },
    });
    t.setNow('2026-08-18 10:30');

    await t.tracking.stop();

    expect(t.taskNotes.frontmatterOf(OUTSIDE)).toStrictEqual({
      task_status: STATUS_PAUSED,
      actual_workload: 1.5,
      daily_minutes: ['2026-08-18 90'],
    });
  });

  it('書き込み後に未終了行が複数残るときは、重複の警告を出す', async () => {
    const t = setup(logOf(ALPHA_OPEN, BETA_OPEN_EARLY, GHOST_OPEN), { [ALPHA]: {}, [BETA]: {} });
    t.setNow('2026-08-18 10:30');

    await t.tracking.stop();

    expect(t.notifier.messages).toEqual([MULTIPLE_OPEN_WARNING]);
  });
});

describe('Tracking.start', () => {
  it('着手中にし、着手日は初回だけ設定する', async () => {
    const t = setup(logOf(), { [BETA]: { task_status: '20_Todo' } });
    const record = vi.spyOn(t.history, 'record');
    t.setNow('2026-08-18 09:00');

    await t.tracking.start(noteRefOf(BETA));

    expect(t.logStore.currentContent()).toBe(logOf('| 2026-08-18 09:00 |  |  | [[Beta]] |  |'));
    expect(t.taskNotes.frontmatterOf(BETA)).toStrictEqual({
      task_status: STATUS_IN_PROGRESS,
      start_date: '2026-08-18',
    });
    expect(t.journal).toEqual(['log', `note:${BETA}`]);
    expect(t.notifier.messages).toEqual([]);
    expect(t.refreshedEntries).toHaveLength(1);
    expect(t.refreshedEntries[0].map((entry) => entry.end)).toEqual([null]);
    expect(record).toHaveBeenCalledTimes(1);
    expect(record).toHaveBeenCalledWith(expect.objectContaining({ kind: 'start' }));
  });

  it('着手日が既にあれば上書きせず、完了日は削除する', async () => {
    const t = setup(logOf(), {
      [ALPHA]: {
        task_status: STATUS_COMPLETED,
        start_date: '2026-08-01',
        completion_date: '2026-08-10',
        actual_workload: 1,
      },
    });
    t.setNow('2026-08-18 09:00');

    await t.tracking.start(noteRefOf(ALPHA));

    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_IN_PROGRESS,
      start_date: '2026-08-01',
      actual_workload: 1,
    });
  });

  it('計測中に別ノートを開始すると、前の行が自動切替で閉じられ、前のノートが保留になる', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), {
      [ALPHA]: ALPHA_WORKING,
      [BETA]: { task_status: '10_Todo' },
    });
    t.setNow('2026-08-18 10:00');

    await t.tracking.start(noteRefOf(BETA));

    // 新しい行は最上部。前の行は開始した時刻で閉じ、終了理由は「自動切替」になる。
    expect(t.logStore.currentContent()).toBe(logOf(BETA_OPEN, ALPHA_SWITCHED, ALPHA_0817));
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_PAUSED,
      start_date: '2026-08-17',
      actual_workload: 2,
      daily_minutes: ['2026-08-18 60', '2026-08-17 60'],
    });
    expectDerivedValuesMatchLog(t, ALPHA);
    expect(t.taskNotes.frontmatterOf(BETA)).toStrictEqual({
      task_status: STATUS_IN_PROGRESS,
      start_date: '2026-08-18',
    });
    // 書き込みはログ → 前のノート → 対象ノートの順に1回ずつ。
    expect(t.journal).toEqual(['log', `note:${ALPHA}`, `note:${BETA}`]);
    // 計測中セッションの表示は、新しく開始した行だけが未終了になる。
    expect(t.refreshedEntries).toHaveLength(1);
    expect(
      t.refreshedEntries[0].filter((entry) => entry.end === null).map((entry) => entry.noteLink),
    ).toEqual(['Beta']);
  });

  it('前の行がリンク解決できないノートでも、行を閉じて対象ノートだけを更新する', async () => {
    const t = setup(logOf(GHOST_OPEN), { [ALPHA]: { task_status: '20_Todo' } });
    t.setNow('2026-08-18 09:00');

    await t.tracking.start(noteRefOf(ALPHA));

    expect(t.logStore.currentContent()).toBe(
      logOf(
        '| 2026-08-18 09:00 |  |  | [[Alpha]] |  |',
        '| 2026-08-18 07:00 | 2026-08-18 09:00 | 120 | [[Ghost]] | 自動切替 |',
      ),
    );
    expect(t.taskNotes.mutations).toEqual([ALPHA]);
  });

  it('対象フォルダの外のノートは開始せず、通知だけを出す', async () => {
    const t = setup(logOf(BETA_OPEN), {
      [BETA]: { task_status: STATUS_IN_PROGRESS },
      [OUTSIDE]: {},
    });
    const record = vi.spyOn(t.history, 'record');
    const before = t.logStore.currentContent();

    await t.tracking.start(noteRefOf(OUTSIDE));

    expect(t.notifier.messages).toEqual(['_Tasks/ 配下のノートでのみ計測を開始できます']);
    // 別ノートを計測中でも、その計測は止めない。
    expect(t.logStore.currentContent()).toBe(before);
    expect(t.logStore.writes).toEqual([]);
    expect(t.taskNotes.mutations).toEqual([]);
    expect(t.refreshedEntries).toEqual([]);
    expect(record).not.toHaveBeenCalled();
  });

  it('対象フォルダの設定は表記ゆれを吸収して通知に出す', async () => {
    const t = setup(logOf(), { [OUTSIDE]: {} }, { targetFolder: ' /Projects ' });

    await t.tracking.start(noteRefOf(OUTSIDE));

    expect(t.notifier.messages).toEqual(['Projects/ 配下のノートでのみ計測を開始できます']);
  });

  it('対象フォルダを空欄にすると、フォルダの外のノートでも開始できる', async () => {
    const t = setup(logOf(), { [OUTSIDE]: {} }, { targetFolder: '' });
    t.setNow('2026-08-18 09:00');

    await t.tracking.start(noteRefOf(OUTSIDE));

    expect(t.notifier.messages).toEqual([]);
    expect(t.logStore.currentContent()).toBe(logOf('| 2026-08-18 09:00 |  |  | [[Outside]] |  |'));
    expect(t.taskNotes.frontmatterOf(OUTSIDE).task_status).toBe(STATUS_IN_PROGRESS);
  });

  it('既に計測中のノートを再度開始しても、何も書かず通知も出さない', async () => {
    // 手修正でステータスを変えたノートも、再開始では着手中へ戻らない。
    const t = setup(logOf(ALPHA_OPEN), { [ALPHA]: { task_status: '10_Backlog' } });
    const record = vi.spyOn(t.history, 'record');
    t.setNow('2026-08-18 10:00');

    await t.tracking.start(noteRefOf(ALPHA));
    await t.tracking.start(noteRefOf(ALPHA));

    expect(t.logStore.currentContent()).toBe(logOf(ALPHA_OPEN));
    expect(t.logStore.writes).toEqual([]);
    expect(t.taskNotes.mutations).toEqual([]);
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({ task_status: '10_Backlog' });
    expect(t.notifier.messages).toEqual([]);
    expect(t.refreshedEntries).toEqual([]);
    expect(record).not.toHaveBeenCalled();
  });

  it('対象フォルダの外で計測中のノートを再度開始すると、通常と同じブロック通知になる', async () => {
    const t = setup(logOf('| 2026-08-18 09:00 |  |  | [[Outside]] |  |'), { [OUTSIDE]: {} });

    await t.tracking.start(noteRefOf(OUTSIDE));

    expect(t.notifier.messages).toEqual(['_Tasks/ 配下のノートでのみ計測を開始できます']);
    expect(t.logStore.writes).toEqual([]);
  });

  it('書き込み後に未終了行が複数残るときは、重複の警告を出す', async () => {
    // 新しい未終了行（Beta 08:00）だけが自動切替で閉じ、Ghost の行と新しい行が未終了のまま残る。
    const t = setup(logOf(BETA_OPEN_EARLY, GHOST_OPEN), { [ALPHA]: {}, [BETA]: {} });
    t.setNow('2026-08-18 09:00');

    await t.tracking.start(noteRefOf(ALPHA));

    expect(t.notifier.messages).toEqual([MULTIPLE_OPEN_WARNING]);
  });
});

describe('Tracking.complete', () => {
  it('計測中のノートを完了すると、先に計測が止まり、ステータス・完了日・累計が更新される', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { [ALPHA]: ALPHA_WORKING });
    const record = vi.spyOn(t.history, 'record');
    t.setNow('2026-08-18 10:30');

    await t.tracking.complete(noteRefOf(ALPHA));

    // 終了理由は記録しない。
    expect(t.logStore.currentContent()).toBe(logOf(ALPHA_CLOSED, ALPHA_0817));
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_COMPLETED,
      start_date: '2026-08-17',
      completion_date: '2026-08-18',
      actual_workload: 2.5,
      daily_minutes: ['2026-08-18 90', '2026-08-17 60'],
    });
    expectDerivedValuesMatchLog(t, ALPHA);
    // 保留を経由せず、ノートへの書き込みは1回だけ。
    expect(t.journal).toEqual(['log', `note:${ALPHA}`]);
    expect(t.refreshedEntries).toHaveLength(1);
    expect(t.refreshedEntries[0].some((entry) => entry.end === null)).toBe(false);
    expect(record).toHaveBeenCalledTimes(1);
    expect(record).toHaveBeenCalledWith(expect.objectContaining({ kind: 'completion' }));
  });

  it('計測中でないノートを完了しても、ログは書き換えず、記録済みの累計で更新する', async () => {
    const t = setup(logOf(ALPHA_0817), { [ALPHA]: { task_status: STATUS_PAUSED } });
    t.setNow('2026-08-18 10:30');

    await t.tracking.complete(noteRefOf(ALPHA));

    expect(t.logStore.writes).toEqual([]);
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_COMPLETED,
      completion_date: '2026-08-18',
      actual_workload: 1,
      daily_minutes: ['2026-08-17 60'],
    });
  });

  it('ログに記録が無いノートには、累計も日別内訳も新規に書かない', async () => {
    const t = setup(logOf(ALPHA_0817), { [BETA]: { task_status: '20_Todo' } });
    t.setNow('2026-08-18 10:30');

    await t.tracking.complete(noteRefOf(BETA));

    expect(t.taskNotes.frontmatterOf(BETA)).toStrictEqual({
      task_status: STATUS_COMPLETED,
      completion_date: '2026-08-18',
    });
  });

  it('別のノートを計測中でも、その計測は止めない', async () => {
    const t = setup(logOf(BETA_OPEN, ALPHA_0817), {
      [ALPHA]: { task_status: STATUS_PAUSED },
      [BETA]: { task_status: STATUS_IN_PROGRESS },
    });
    t.setNow('2026-08-18 10:30');

    await t.tracking.complete(noteRefOf(ALPHA));

    expect(t.logStore.currentContent()).toBe(logOf(BETA_OPEN, ALPHA_0817));
    expect(t.logStore.writes).toEqual([]);
    expect(t.taskNotes.frontmatterOf(BETA)).toStrictEqual({ task_status: STATUS_IN_PROGRESS });
    expect(t.taskNotes.frontmatterOf(ALPHA).task_status).toBe(STATUS_COMPLETED);
    // 計測中セッションの表示は、Beta の未終了行のまま。
    expect(
      t.refreshedEntries[0].filter((entry) => entry.end === null).map((entry) => entry.noteLink),
    ).toEqual(['Beta']);
  });

  it('対象フォルダの外のノートも、通常どおり完了できる', async () => {
    const t = setup(logOf(), { [OUTSIDE]: { task_status: '20_Todo' } });
    t.setNow('2026-08-18 10:30');

    await t.tracking.complete(noteRefOf(OUTSIDE));

    expect(t.notifier.messages).toEqual([]);
    expect(t.taskNotes.frontmatterOf(OUTSIDE)).toStrictEqual({
      task_status: STATUS_COMPLETED,
      completion_date: '2026-08-18',
    });
  });

  it('設定された完了のステータス値とプロパティ名に従う', async () => {
    const t = setup(
      logOf(),
      { [ALPHA]: { state: 'Todo' } },
      { statusProperty: 'state', statusCompleted: 'Done', completeDateProperty: 'done_on' },
    );
    t.setNow('2026-08-18 10:30');

    await t.tracking.complete(noteRefOf(ALPHA));

    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      state: 'Done',
      done_on: '2026-08-18',
    });
  });
});

describe('frontmatter の書き込みに失敗したときの復旧', () => {
  it('停止: ログは確定したまま再計算が1回呼ばれ、元の例外が再送出される', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { [ALPHA]: ALPHA_WORKING });
    const recalculateAll = vi.spyOn(t.recalculation, 'recalculateAll');
    const record = vi.spyOn(t.history, 'record');
    t.taskNotes.failingOncePaths.add(ALPHA);
    t.setNow('2026-08-18 10:30');

    await expect(t.tracking.stop()).rejects.toThrow(`mutate failed: ${ALPHA}`);

    expect(t.logStore.currentContent()).toBe(logOf(ALPHA_CLOSED, ALPHA_0817));
    expect(recalculateAll).toHaveBeenCalledTimes(1);
    // 累計と日別内訳は再計算で追随するが、ステータスは再計算の対象外で復旧されない。
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_IN_PROGRESS,
      start_date: '2026-08-17',
      actual_workload: 2.5,
      daily_minutes: ['2026-08-18 90', '2026-08-17 60'],
    });
    expect(console.error).toHaveBeenCalledWith(FRONTMATTER_FAILURE_LOG, expect.any(Error));
    // 失敗の通知は呼び出し元（コマンド共通の失敗通知）の責務で、ここでは出さない。
    expect(t.notifier.messages).toEqual([]);
    // 計測中セッションの表示は、閉じた後のログへ合わせる。
    expect(t.refreshedEntries[0].map((entry) => entry.end)).toEqual([
      '2026-08-18 10:30',
      '2026-08-17 10:00',
    ]);
    // 操作スタックには積まない。
    expect(record).not.toHaveBeenCalled();
  });

  it('開始（自動切替）: 前のノートの書き込みに失敗すると、対象ノートは更新せず再計算して再送出する', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), {
      [ALPHA]: ALPHA_WORKING,
      [BETA]: { task_status: '10_Todo' },
    });
    const recalculateAll = vi.spyOn(t.recalculation, 'recalculateAll');
    const record = vi.spyOn(t.history, 'record');
    t.taskNotes.failingOncePaths.add(ALPHA);
    t.setNow('2026-08-18 10:00');

    await expect(t.tracking.start(noteRefOf(BETA))).rejects.toThrow(`mutate failed: ${ALPHA}`);

    expect(t.logStore.currentContent()).toBe(logOf(BETA_OPEN, ALPHA_SWITCHED, ALPHA_0817));
    expect(recalculateAll).toHaveBeenCalledTimes(1);
    expect(t.taskNotes.frontmatterOf(ALPHA).actual_workload).toBe(2);
    expectDerivedValuesMatchLog(t, ALPHA);
    expect(t.taskNotes.frontmatterOf(BETA)).toStrictEqual({ task_status: '10_Todo' });
    expect(record).not.toHaveBeenCalled();
  });

  it('開始: 対象ノートの書き込みに失敗しても、ログに追加した行は残る', async () => {
    const t = setup(logOf(), { [BETA]: { task_status: '10_Todo' } });
    const recalculateAll = vi.spyOn(t.recalculation, 'recalculateAll');
    t.taskNotes.failingPaths.add(BETA);
    t.setNow('2026-08-18 10:00');

    await expect(t.tracking.start(noteRefOf(BETA))).rejects.toThrow(`mutate failed: ${BETA}`);

    expect(t.logStore.currentContent()).toBe(logOf(BETA_OPEN));
    expect(recalculateAll).toHaveBeenCalledTimes(1);
    expect(t.refreshedEntries[0].map((entry) => entry.end)).toEqual([null]);
  });

  it('完了: 未終了行を閉じたログは確定したまま、再計算して元の例外を再送出する', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { [ALPHA]: ALPHA_WORKING });
    const recalculateAll = vi.spyOn(t.recalculation, 'recalculateAll');
    const record = vi.spyOn(t.history, 'record');
    t.taskNotes.failingOncePaths.add(ALPHA);
    t.setNow('2026-08-18 10:30');

    await expect(t.tracking.complete(noteRefOf(ALPHA))).rejects.toThrow(`mutate failed: ${ALPHA}`);

    expect(t.logStore.currentContent()).toBe(logOf(ALPHA_CLOSED, ALPHA_0817));
    expect(recalculateAll).toHaveBeenCalledTimes(1);
    // ステータス・完了日は再計算の対象外で、完了にならない。
    expect(t.taskNotes.frontmatterOf(ALPHA)).toStrictEqual({
      task_status: STATUS_IN_PROGRESS,
      start_date: '2026-08-17',
      actual_workload: 2.5,
      daily_minutes: ['2026-08-18 90', '2026-08-17 60'],
    });
    expect(record).not.toHaveBeenCalled();
  });

  it('復旧の再計算も失敗したときは、その失敗を記録したうえで元の例外を投げる', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { [ALPHA]: ALPHA_WORKING });
    vi.spyOn(t.recalculation, 'recalculateAll').mockRejectedValue(new Error('recalc failed'));
    t.taskNotes.failingOncePaths.add(ALPHA);
    t.setNow('2026-08-18 10:30');

    await expect(t.tracking.stop()).rejects.toThrow(`mutate failed: ${ALPHA}`);

    expect(console.error).toHaveBeenCalledWith(FRONTMATTER_FAILURE_LOG, expect.any(Error));
    expect(console.error).toHaveBeenCalledWith(RECALCULATION_FAILURE_LOG, expect.any(Error));
    expect(t.logStore.currentContent()).toBe(logOf(ALPHA_CLOSED, ALPHA_0817));
    // 再計算が失敗しても、計測中セッションの表示は復旧の先頭でログに合わせ済み。
    expect(t.refreshedEntries).toHaveLength(1);
    expect(t.refreshedEntries[0].some((entry) => entry.end === null)).toBe(false);
  });

  it('失敗した操作は履歴に積まれず、直後の undo はスナップショットの無い取り消しになる', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { [ALPHA]: ALPHA_WORKING });
    t.taskNotes.failingOncePaths.add(ALPHA);
    t.setNow('2026-08-18 10:30');
    await expect(t.tracking.stop()).rejects.toThrow();
    t.notifier.messages.length = 0;

    await t.history.undo();

    expect(t.logStore.currentContent()).toBe(logOf(ALPHA_OPEN, ALPHA_0817));
    expect(t.notifier.messages).toEqual([
      `「Alpha」の終了を取り消し、計測を再開しました${NO_SNAPSHOT_SUFFIX}`,
    ]);
  });
});

describe('History との結合', () => {
  it('自動切替を伴う開始は両ノートのスナップショットとともに記録され、undo で元に戻る', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), {
      [ALPHA]: ALPHA_WORKING,
      [BETA]: { task_status: '10_Todo' },
    });
    const record = vi.spyOn(t.history, 'record');
    const before = stateOf(t);
    t.setNow('2026-08-18 10:00');

    await t.tracking.start(noteRefOf(BETA));

    // 前のノート、対象ノートの順に、書き換え前後の値を持つ。
    expect(record).toHaveBeenCalledTimes(1);
    expect(record.mock.calls[0][0]).toEqual({
      kind: 'start',
      logBefore: normalizeLog(logOf(ALPHA_OPEN, ALPHA_0817)),
      logAfter: normalizeLog(logOf(BETA_OPEN, ALPHA_SWITCHED, ALPHA_0817)),
      beforeFrontmatters: [
        {
          notePath: ALPHA,
          status: STATUS_IN_PROGRESS,
          startDate: '2026-08-17',
          completeDate: undefined,
          actualHours: 1,
        },
        {
          notePath: BETA,
          status: '10_Todo',
          startDate: undefined,
          completeDate: undefined,
          actualHours: undefined,
        },
      ],
      afterFrontmatters: [
        {
          notePath: ALPHA,
          status: STATUS_PAUSED,
          startDate: '2026-08-17',
          completeDate: undefined,
          actualHours: 2,
        },
        {
          notePath: BETA,
          status: STATUS_IN_PROGRESS,
          startDate: '2026-08-18',
          completeDate: undefined,
          actualHours: undefined,
        },
      ],
    });

    await t.history.undo();

    expect(stateOf(t)).toStrictEqual(before);
    expectDerivedValuesMatchLog(t, ALPHA);
    expect(t.notifier.messages).toEqual(['「Beta」の開始を取り消しました']);
  });

  it('停止と完了も記録され、undo で1段ずつ元に戻る', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_0817), { [ALPHA]: ALPHA_WORKING, [BETA]: {} });
    const beforeStop = stateOf(t);
    t.setNow('2026-08-18 10:30');
    await t.tracking.stop();
    const afterStop = stateOf(t);
    t.setNow('2026-08-18 11:00');
    await t.tracking.start(noteRefOf(ALPHA));
    t.setNow('2026-08-18 11:30');
    await t.tracking.complete(noteRefOf(ALPHA));

    await t.history.undo();
    await t.history.undo();
    expect(stateOf(t)).toStrictEqual(afterStop);

    await t.history.undo();
    expect(stateOf(t)).toStrictEqual(beforeStop);
    expect(t.notifier.messages).toEqual([
      '「Alpha」の完了を取り消しました',
      '「Alpha」の開始を取り消しました',
      '「Alpha」の終了を取り消し、計測を再開しました',
    ]);
  });
});
