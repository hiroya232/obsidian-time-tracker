import { afterEach, describe, expect, it, vi } from 'vitest';
import { normalizeLog, type TimeLogEntry } from '../core/log';
import { DEFAULT_SETTINGS, type TimeTrackerSettings } from '../core/settings';
import { PluginDisposedError } from './operation-runner';
import { Recalculation } from './recalculation';
import { ALPHA_OPEN, BETA_OPEN, logOf, MULTIPLE_OPEN_WARNING } from './testing/fixtures';
import { LOG_PATH } from './testing/harness';
import {
  InMemoryLogStore,
  InMemoryNoteResolverFactory,
  InMemoryTaskNoteStore,
  noteRefOf,
  RecordingNotifier,
  type WriteJournal,
} from './testing/in-memory-ports';

const ALPHA = '_Tasks/Alpha.md';
const BETA = '_Tasks/Beta.md';
const ORPHAN = '_Tasks/Orphan.md';

// ログ本体の正規形（シリアライザの出力と同じ書式）。
const ALPHA_AFTERNOON = '| 2026-08-17 14:00 | 2026-08-17 14:30 | 30 | [[Alpha]] |  |';
const ALPHA_MORNING = '| 2026-08-17 10:00 | 2026-08-17 11:30 | 90 | [[Alpha]] |  |';
const ALPHA_EARLIER = '| 2026-08-15 09:00 | 2026-08-15 09:15 | 15 | [[Alpha]] |  |';
const BETA_SESSION = '| 2026-08-16 09:00 | 2026-08-16 09:40 | 40 | [[Beta]] |  |';
const GHOST_SESSION = '| 2026-08-14 09:00 | 2026-08-14 09:30 | 30 | [[Ghost]] |  |';

function setup(log: string, settings: Partial<TimeTrackerSettings> = {}) {
  const journal: WriteJournal = [];
  let disposed = false;
  const logStore = new InMemoryLogStore(LOG_PATH, log, { isDisposed: () => disposed, journal });
  const taskNotes = new InMemoryTaskNoteStore({ journal });
  const notifier = new RecordingNotifier();
  const refreshedEntries: TimeLogEntry[][] = [];
  let historyResets = 0;
  const recalculation = new Recalculation({
    logStore,
    taskNotes,
    resolvers: new InMemoryNoteResolverFactory(taskNotes),
    notifier,
    getSettings: () => ({ ...DEFAULT_SETTINGS, ...settings }),
    isDisposed: () => disposed,
    refreshActiveSession: (entries) => refreshedEntries.push(entries),
    resetHistories: () => {
      historyResets += 1;
    },
  });
  return {
    recalculation,
    logStore,
    taskNotes,
    notifier,
    journal,
    refreshedEntries,
    historyResets: () => historyResets,
    dispose: () => {
      disposed = true;
    },
  };
}

afterEach(() => {
  vi.restoreAllMocks();
});

describe('Recalculation.recalculateAll', () => {
  it('ログの集計値が、各ノートの累計と daily_minutes に反映される', async () => {
    const t = setup(logOf(ALPHA_AFTERNOON, ALPHA_MORNING, BETA_SESSION, ALPHA_EARLIER));
    t.taskNotes.add(ALPHA, { task_status: '30_Paused' });
    t.taskNotes.add(BETA, { actual_workload: 0.25, daily_minutes: ['2026-08-16 15'] });

    const summary = await t.recalculation.recalculateAll();

    // Alpha: 30 + 90 + 15 = 135 分 → 2.25 時間。日別は日付降順で、同日は合算する。
    expect(t.taskNotes.frontmatterOf(ALPHA)).toEqual({
      task_status: '30_Paused',
      actual_workload: 2.25,
      daily_minutes: ['2026-08-17 120', '2026-08-15 15'],
    });
    // Beta: 40 分 → 0.75 時間（ノート単位の合計を 0.25 刻みへ四捨五入）。
    expect(t.taskNotes.frontmatterOf(BETA)).toEqual({
      actual_workload: 0.75,
      daily_minutes: ['2026-08-16 40'],
    });
    expect(summary).toEqual({
      updatedCount: 2,
      resetCount: 0,
      unresolvedCount: 0,
      failedCount: 0,
      logRewriteFailed: false,
    });
    // 累計と日別内訳は1回の書き込みでまとめて更新する。
    expect(t.taskNotes.mutations).toEqual([ALPHA, BETA]);
  });

  it('値がすでに一致しているノートは書き込まない', async () => {
    const t = setup(logOf(ALPHA_MORNING));
    t.taskNotes.add(ALPHA, { actual_workload: 1.5, daily_minutes: ['2026-08-17 90'] });

    const summary = await t.recalculation.recalculateAll();

    expect(t.taskNotes.mutations).toEqual([]);
    expect(summary.updatedCount).toBe(0);
  });

  it('日別内訳を無効にした設定では、daily_minutes を読み書きしない', async () => {
    const t = setup(logOf(ALPHA_MORNING), { dailyMinutesEnabled: false });
    t.taskNotes.add(ALPHA, { daily_minutes: ['手で書いた値'] });
    t.taskNotes.add(ORPHAN, { daily_minutes: ['2026-08-01 60'] });

    await t.recalculation.recalculateAll();

    expect(t.taskNotes.frontmatterOf(ALPHA)).toEqual({
      daily_minutes: ['手で書いた値'],
      actual_workload: 1.5,
    });
    expect(t.taskNotes.mutations).toEqual([ALPHA]);
  });

  it('ログに記録がないノートは累計が 0 になり、daily_minutes は削除される', async () => {
    const t = setup(logOf(ALPHA_MORNING));
    t.taskNotes.add(ALPHA);
    t.taskNotes.add(ORPHAN, {
      task_status: '30_Paused',
      actual_workload: 3,
      daily_minutes: ['2026-08-01 180'],
    });

    const summary = await t.recalculation.recalculateAll();

    expect(t.taskNotes.frontmatterOf(ORPHAN)).toEqual({
      task_status: '30_Paused',
      actual_workload: 0,
    });
    expect(summary.resetCount).toBe(1);
  });

  it('ログに記録がないノートの累計・daily_minutes が既に 0 または無いなら書かない', async () => {
    const t = setup(logOf(ALPHA_MORNING));
    t.taskNotes.add(ALPHA);
    t.taskNotes.add('_Tasks/ZeroHours.md', { actual_workload: 0 });
    t.taskNotes.add('_Tasks/NoDerivedValues.md', { task_status: '20_Todo' });
    t.taskNotes.add('_Tasks/NoFrontmatter.md');

    const summary = await t.recalculation.recalculateAll();

    expect(t.taskNotes.mutations).toEqual([ALPHA]);
    expect(summary.resetCount).toBe(0);
  });

  it('ログに記録がないノートの daily_minutes だけが残っている場合、累計を新規に作らず削除だけする', async () => {
    const t = setup(logOf(ALPHA_MORNING));
    t.taskNotes.add(ALPHA);
    t.taskNotes.add(ORPHAN, { daily_minutes: ['2026-08-01 60'] });

    await t.recalculation.recalculateAll();

    expect(t.taskNotes.frontmatterOf(ORPHAN)).toEqual({});
  });

  it('解決できないリンクがあると、ログにないノートの巻き戻しは行わない', async () => {
    const t = setup(logOf(ALPHA_MORNING, GHOST_SESSION));
    t.taskNotes.add(ALPHA);
    t.taskNotes.add(ORPHAN, { actual_workload: 3 });

    const summary = await t.recalculation.recalculateAll();

    expect(t.taskNotes.frontmatterOf(ORPHAN)).toEqual({ actual_workload: 3 });
    expect(t.taskNotes.frontmatterOf(ALPHA)).toMatchObject({ actual_workload: 1.5 });
    expect(summary).toMatchObject({ updatedCount: 1, resetCount: 0, unresolvedCount: 1 });
  });

  it('エントリ行が1件も無いログでは、ノートの巻き戻しは行わない', async () => {
    const t = setup(logOf());
    const recorded = { actual_workload: 3, daily_minutes: ['2026-08-01 180'] };
    t.taskNotes.add(ORPHAN, recorded);

    const summary = await t.recalculation.recalculateAll();

    expect(t.taskNotes.frontmatterOf(ORPHAN)).toEqual(recorded);
    expect(summary.resetCount).toBe(0);
  });

  it('更新に失敗したノートだけを失敗として数え、残りの再計算を続ける', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const t = setup(logOf(ALPHA_MORNING, BETA_SESSION));
    t.taskNotes.add(ALPHA);
    t.taskNotes.add(BETA);
    t.taskNotes.failingPaths.add(ALPHA);

    const summary = await t.recalculation.recalculateAll({ notify: true });

    expect(t.taskNotes.frontmatterOf(BETA)).toMatchObject({ actual_workload: 0.75 });
    expect(summary).toMatchObject({ updatedCount: 1, failedCount: 1 });
    expect(t.notifier.messages).toEqual([
      '累計を再計算しました（更新 1件、0へ戻した 0件、更新失敗 1件）',
    ]);
  });

  it('notify を指定しない限り、完了の通知は出さない', async () => {
    const t = setup(logOf(ALPHA_MORNING));
    t.taskNotes.add(ALPHA);

    await t.recalculation.recalculateAll();

    expect(t.notifier.messages).toEqual([]);
  });

  it('読み込んだログのエントリを計測中セッションの更新へ渡す', async () => {
    const t = setup(logOf(ALPHA_OPEN, ALPHA_MORNING));
    t.taskNotes.add(ALPHA);

    await t.recalculation.recalculateAll();

    expect(t.refreshedEntries).toHaveLength(1);
    expect(t.refreshedEntries[0].map((entry) => entry.end)).toEqual([null, '2026-08-17 11:30']);
  });

  describe('ログ本体の書き戻し', () => {
    // 分列が古い（実際は90分）手修正後のログ。
    const staleMinutesLog = logOf('| 2026-08-17 10:00 | 2026-08-17 11:30 | 5 | [[Alpha]] |  |');

    it('rewriteLog を指定すると、正規形へ書き戻してから frontmatter を更新する', async () => {
      const t = setup(staleMinutesLog);
      t.taskNotes.add(ALPHA);

      await t.recalculation.recalculateAll({ rewriteLog: true });

      expect(t.logStore.writes).toEqual([logOf(ALPHA_MORNING)]);
      expect(t.journal).toEqual(['log', `note:${ALPHA}`]);
      expect(t.taskNotes.frontmatterOf(ALPHA)).toMatchObject({ actual_workload: 1.5 });
    });

    it('rewriteLog を指定しなければ、ログは書き換えない', async () => {
      const t = setup(staleMinutesLog);
      t.taskNotes.add(ALPHA);

      await t.recalculation.recalculateAll();

      expect(t.logStore.writes).toEqual([]);
      expect(t.taskNotes.frontmatterOf(ALPHA)).toMatchObject({ actual_workload: 1.5 });
    });

    it('すでに正規形のログは書き戻さない', async () => {
      const t = setup(logOf(ALPHA_MORNING));
      t.taskNotes.add(ALPHA);

      await t.recalculation.recalculateAll({ rewriteLog: true });

      expect(t.logStore.writes).toEqual([]);
    });

    it('エントリ行が1件も無いファイルは書き戻さない', async () => {
      const t = setup('ログではないノートの本文\n');

      await t.recalculation.recalculateAll({ rewriteLog: true });

      expect(t.logStore.writes).toEqual([]);
    });

    it('書き戻しに失敗しても frontmatter の再計算は続け、失敗を要約に含める', async () => {
      vi.spyOn(console, 'error').mockImplementation(() => undefined);
      const t = setup(staleMinutesLog);
      t.taskNotes.add(ALPHA);
      vi.spyOn(t.logStore, 'writeContent').mockRejectedValue(new Error('disk full'));

      const summary = await t.recalculation.recalculateAll({ rewriteLog: true, notify: true });

      expect(t.taskNotes.frontmatterOf(ALPHA)).toMatchObject({ actual_workload: 1.5 });
      expect(summary.logRewriteFailed).toBe(true);
      expect(t.notifier.messages).toEqual([
        '累計を再計算しました（更新 1件、0へ戻した 0件、ログの書き戻し失敗）',
      ]);
    });
  });

  describe('unload 後', () => {
    it('ログの書き戻しが disposed を検知したら、frontmatter へ進まず中断する', async () => {
      const t = setup(logOf('| 2026-08-17 10:00 | 2026-08-17 11:30 | 5 | [[Alpha]] |  |'));
      t.taskNotes.add(ALPHA);
      t.dispose();

      await expect(t.recalculation.recalculateAll({ rewriteLog: true })).rejects.toBeInstanceOf(
        PluginDisposedError,
      );

      expect(t.logStore.writes).toEqual([]);
      expect(t.taskNotes.mutations).toEqual([]);
    });

    it('ノートを更新する前に disposed を検知したら、失敗として数えず中断する', async () => {
      const t = setup(logOf(ALPHA_MORNING));
      t.taskNotes.add(ALPHA);
      t.dispose();

      await expect(t.recalculation.recalculateAll()).rejects.toBeInstanceOf(PluginDisposedError);

      expect(t.taskNotes.mutations).toEqual([]);
    });
  });
});

describe('Recalculation.recalculateFromWatcher', () => {
  const always = (): boolean => true;

  it('自分の書き込みと同じ内容なら再計算しない', async () => {
    const own = normalizeLog(logOf(ALPHA_MORNING));
    const t = setup(own);
    t.taskNotes.add(ALPHA);
    await t.logStore.writeContent(noteRefOf(LOG_PATH), own);

    await t.recalculation.recalculateFromWatcher(always);

    expect(t.taskNotes.mutations).toEqual([]);
    expect(t.refreshedEntries).toEqual([]);
  });

  it('自己書き込みの目印は1回で使い切り、同じ内容でも次の監視では再計算する', async () => {
    const own = normalizeLog(logOf(ALPHA_MORNING));
    const t = setup(own);
    t.taskNotes.add(ALPHA);
    await t.logStore.writeContent(noteRefOf(LOG_PATH), own);

    await t.recalculation.recalculateFromWatcher(always);
    await t.recalculation.recalculateFromWatcher(always);

    expect(t.taskNotes.mutations).toEqual([ALPHA]);
  });

  it('自分の書き込みのあとに内容が変わっていれば再計算する', async () => {
    const t = setup(logOf(ALPHA_MORNING));
    t.taskNotes.add(ALPHA);
    await t.logStore.writeContent(noteRefOf(LOG_PATH), normalizeLog(logOf(ALPHA_MORNING)));
    t.logStore.editExternally(logOf(ALPHA_MORNING, BETA_SESSION));
    t.taskNotes.add(BETA);

    await t.recalculation.recalculateFromWatcher(always);

    expect(t.taskNotes.frontmatterOf(ALPHA)).toMatchObject({ actual_workload: 1.5 });
    expect(t.taskNotes.frontmatterOf(BETA)).toMatchObject({ actual_workload: 0.75 });
  });

  it('手修正したログは正規形へ書き戻し、その書き込み自体は次の監視で再計算しない', async () => {
    const t = setup(logOf('| 2026-08-17 10:00 | 2026-08-17 11:30 | 5 | [[Alpha]] |  |'));
    t.taskNotes.add(ALPHA);

    await t.recalculation.recalculateFromWatcher(always);
    expect(t.logStore.writes).toEqual([logOf(ALPHA_MORNING)]);
    expect(t.taskNotes.mutations).toEqual([ALPHA]);

    await t.recalculation.recalculateFromWatcher(always);
    expect(t.logStore.writes).toHaveLength(1);
    expect(t.taskNotes.mutations).toEqual([ALPHA]);
  });

  it('開始前に世代が古くなっていれば、何もしない', async () => {
    const t = setup(logOf(ALPHA_MORNING));
    t.taskNotes.add(ALPHA);

    await t.recalculation.recalculateFromWatcher(() => false);

    expect(t.taskNotes.mutations).toEqual([]);
    expect(t.refreshedEntries).toEqual([]);
  });

  it('ログの読み込み中に世代が古くなったら、書き戻しも再計算もしない', async () => {
    const t = setup(logOf('| 2026-08-17 10:00 | 2026-08-17 11:30 | 5 | [[Alpha]] |  |'));
    t.taskNotes.add(ALPHA);
    let checks = 0;

    await t.recalculation.recalculateFromWatcher(() => {
      checks += 1;
      return checks < 2;
    });

    expect(checks).toBe(2);
    expect(t.logStore.writes).toEqual([]);
    expect(t.taskNotes.mutations).toEqual([]);
  });
});

describe('Recalculation.sortLogDescending', () => {
  it('エントリ行を開始時刻の降順に並べ替えて書き込み、全ノートを再計算する', async () => {
    const t = setup(logOf(BETA_SESSION, ALPHA_MORNING, ALPHA_AFTERNOON));
    t.taskNotes.add(ALPHA);
    t.taskNotes.add(BETA);

    await t.recalculation.sortLogDescending();

    expect(t.logStore.writes).toEqual([logOf(ALPHA_AFTERNOON, ALPHA_MORNING, BETA_SESSION)]);
    expect(t.taskNotes.frontmatterOf(ALPHA)).toMatchObject({ actual_workload: 2 });
    expect(t.taskNotes.frontmatterOf(BETA)).toMatchObject({ actual_workload: 0.75 });
    expect(t.notifier.messages).toEqual(['3行を新しい順に並べ替えました']);
    expect(t.historyResets()).toBe(1);
  });

  it('書き込んだ内容は自己書き込みとして扱われ、続く監視では再計算しない', async () => {
    const t = setup(logOf(BETA_SESSION, ALPHA_MORNING));
    t.taskNotes.add(ALPHA);
    t.taskNotes.add(BETA);
    await t.recalculation.sortLogDescending();
    const mutationsAfterSort = t.taskNotes.mutations.length;

    await t.recalculation.recalculateFromWatcher(() => true);

    expect(t.taskNotes.mutations).toHaveLength(mutationsAfterSort);
  });

  it('並べ替え後の内容が現在のファイルと同じなら、書き込まず通知だけ出す', async () => {
    const t = setup(logOf(ALPHA_MORNING, BETA_SESSION));
    t.taskNotes.add(ALPHA);

    await t.recalculation.sortLogDescending();

    expect(t.logStore.writes).toEqual([]);
    expect(t.taskNotes.mutations).toEqual([]);
    expect(t.notifier.messages).toEqual(['すでに新しい順です']);
    expect(t.historyResets()).toBe(0);
  });

  it('エントリ行が1件も無いファイルは並べ替えない', async () => {
    const t = setup('ログではないノートの本文\n');

    await t.recalculation.sortLogDescending();

    expect(t.logStore.writes).toEqual([]);
    expect(t.notifier.messages).toEqual(['並べ替える行がありません']);
    expect(t.historyResets()).toBe(0);
  });

  it('再計算で問題があれば、並べ替え完了の通知へ件数を付記する', async () => {
    const t = setup(logOf(GHOST_SESSION, ALPHA_MORNING));
    t.taskNotes.add(ALPHA);

    await t.recalculation.sortLogDescending();

    expect(t.notifier.messages).toEqual(['2行を新しい順に並べ替えました、未解決リンク 1件']);
  });
});

describe('未終了行の重複の通知', () => {
  it('再計算したログに未終了行が複数あれば通知する', async () => {
    const t = setup(logOf(BETA_OPEN, ALPHA_OPEN));
    t.taskNotes.add(ALPHA);
    t.taskNotes.add(BETA);

    await t.recalculation.recalculateAll();

    expect(t.notifier.messages).toEqual([MULTIPLE_OPEN_WARNING]);
  });

  it('未終了行が1件以下なら通知しない', async () => {
    const t = setup(logOf(ALPHA_OPEN, BETA_SESSION));
    t.taskNotes.add(ALPHA);
    t.taskNotes.add(BETA);

    await t.recalculation.recalculateAll();

    expect(t.notifier.messages).toEqual([]);
  });

  it('呼び出し元が渡したエントリでも、2件以上の未終了行があれば通知する', () => {
    const t = setup(logOf());
    const open = (noteLink: string): TimeLogEntry => ({
      start: '2026-08-18 09:00',
      end: null,
      minutes: null,
      noteLink,
      autoSwitched: false,
    });

    t.recalculation.warnIfMultipleOpenEntries([open('Alpha')]);
    expect(t.notifier.messages).toEqual([]);

    t.recalculation.warnIfMultipleOpenEntries([open('Alpha'), open('Beta')]);
    expect(t.notifier.messages).toEqual([MULTIPLE_OPEN_WARNING]);
  });
});
