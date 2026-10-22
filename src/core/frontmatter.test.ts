import { describe, expect, it } from 'vitest';
import type { NoteTotals } from './aggregate';
import {
  applyCloseUpdates,
  applyFrontmatterUpdates,
  applyReconcile,
  applyStartUpdates,
  applyStopUpdates,
  completionUpdatesFor,
  derivedPropertyChangesFor,
  type Frontmatter,
  isReconcileNoop,
  needsLiveRead,
  snapshotFrontmatter,
} from './frontmatter';
import { DEFAULT_SETTINGS } from './settings';
import { STATUS_COMPLETED, STATUS_IN_PROGRESS, STATUS_PAUSED } from './status';

const settings = DEFAULT_SETTINGS;
const NOTE = '[[Task]]';

function totals(hours: number | null, daily: string[] | null, dailyEnabled = true): NoteTotals {
  const dailyTotals = new Map<string, string[]>();
  if (daily !== null) dailyTotals.set(NOTE, daily);
  const hourTotals = new Map<string, number>();
  if (hours !== null) hourTotals.set(NOTE, hours);
  return { totals: hourTotals, dailyTotals: dailyEnabled ? dailyTotals : null };
}

function noteContent(properties: string[]): string {
  return ['---', ...properties, '---', '本文', ''].join('\n');
}

describe('snapshotFrontmatter', () => {
  it('ステータス・着手日・完了日・実績を設定のプロパティ名で取り出す', () => {
    const frontmatter: Frontmatter = {
      task_status: STATUS_IN_PROGRESS,
      start_date: '2026-01-01',
      completion_date: '2026-01-02',
      actual_workload: 1.5,
      other: 'x',
    };
    expect(snapshotFrontmatter('_Tasks/Task.md', frontmatter, settings)).toEqual({
      notePath: '_Tasks/Task.md',
      status: STATUS_IN_PROGRESS,
      startDate: '2026-01-01',
      completeDate: '2026-01-02',
      actualHours: 1.5,
    });
  });

  it('存在しないプロパティは undefined にする', () => {
    const snapshot = snapshotFrontmatter('_Tasks/Task.md', {}, settings);
    expect(snapshot.status).toBeUndefined();
    expect(snapshot.startDate).toBeUndefined();
    expect(snapshot.completeDate).toBeUndefined();
    expect(snapshot.actualHours).toBeUndefined();
  });

  it('設定でプロパティ名を変えるとそのキーを読む', () => {
    const custom = { ...settings, statusProperty: 'state' };
    expect(snapshotFrontmatter('a.md', { state: 'X', task_status: 'Y' }, custom).status).toBe('X');
  });
});

describe('applyFrontmatterUpdates', () => {
  it('値を書き込み、removeKeys のキーを削除する', () => {
    const frontmatter: Frontmatter = { start_date: '2026-01-01', completion_date: '2026-01-02' };
    applyFrontmatterUpdates(frontmatter, settings, { actual_workload: 2 }, ['completion_date']);
    expect(frontmatter).toEqual({ start_date: '2026-01-01', actual_workload: 2 });
  });

  it('現在のステータスが配列なら、文字列定数も要素数1の配列で書く', () => {
    const frontmatter: Frontmatter = { task_status: [STATUS_IN_PROGRESS] };
    applyFrontmatterUpdates(frontmatter, settings, { task_status: STATUS_COMPLETED });
    expect(frontmatter.task_status).toEqual([STATUS_COMPLETED]);
  });

  it('現在のステータスがスカラーならスカラーのまま書く', () => {
    const frontmatter: Frontmatter = { task_status: STATUS_IN_PROGRESS };
    applyFrontmatterUpdates(frontmatter, settings, { task_status: STATUS_COMPLETED });
    expect(frontmatter.task_status).toBe(STATUS_COMPLETED);
  });

  it('ステータスが未設定なら文字列定数をスカラーで書く', () => {
    const frontmatter: Frontmatter = {};
    applyFrontmatterUpdates(frontmatter, settings, { task_status: STATUS_COMPLETED });
    expect(frontmatter.task_status).toBe(STATUS_COMPLETED);
  });

  it('スナップショットの形（配列）で渡された値はそのまま書く', () => {
    const frontmatter: Frontmatter = { task_status: STATUS_IN_PROGRESS };
    applyFrontmatterUpdates(frontmatter, settings, { task_status: [STATUS_PAUSED] });
    expect(frontmatter.task_status).toEqual([STATUS_PAUSED]);
  });

  it('ステータス以外の文字列は、現在値が配列でも形を保たず書く', () => {
    const frontmatter: Frontmatter = { start_date: ['2026-01-01'] };
    applyFrontmatterUpdates(frontmatter, settings, { start_date: '2026-02-01' });
    expect(frontmatter.start_date).toBe('2026-02-01');
  });
});

describe('applyStopUpdates', () => {
  it('着手中のノートは保留へ移し、実績と日別内訳を書く', () => {
    const frontmatter: Frontmatter = { task_status: STATUS_IN_PROGRESS };
    applyStopUpdates(frontmatter, settings, 1.5, ['2026-01-01 90']);
    expect(frontmatter).toEqual({
      task_status: STATUS_PAUSED,
      actual_workload: 1.5,
      daily_minutes: ['2026-01-01 90'],
    });
  });

  it('ステータスが配列なら、保留も要素数1の配列で書く', () => {
    const frontmatter: Frontmatter = { task_status: [STATUS_IN_PROGRESS] };
    applyStopUpdates(frontmatter, settings, 1, null);
    expect(frontmatter.task_status).toEqual([STATUS_PAUSED]);
  });

  it('着手中でないステータスは上書きしない', () => {
    for (const status of [STATUS_COMPLETED, STATUS_PAUSED, '10_Backlog']) {
      const frontmatter: Frontmatter = { task_status: status };
      applyStopUpdates(frontmatter, settings, 1, null);
      expect(frontmatter.task_status).toBe(status);
    }
  });

  it('ステータスが無いノートにステータスを新規で生やさない', () => {
    const frontmatter: Frontmatter = {};
    applyStopUpdates(frontmatter, settings, 1, null);
    expect(frontmatter).toEqual({ actual_workload: 1 });
  });

  it('日別内訳が null のときは daily_minutes に触らない', () => {
    const frontmatter: Frontmatter = { daily_minutes: ['2026-01-01 30'] };
    applyStopUpdates(frontmatter, settings, 1, null);
    expect(frontmatter.daily_minutes).toEqual(['2026-01-01 30']);
  });

  it('設定された着手中・保留のステータス値に追従する', () => {
    const custom = { ...settings, statusInProgress: 'Doing', statusPaused: 'OnHold' };
    const frontmatter: Frontmatter = { task_status: 'Doing' };
    applyStopUpdates(frontmatter, custom, 1, null);
    expect(frontmatter.task_status).toBe('OnHold');
  });
});

describe('applyCloseUpdates', () => {
  it('同じノートの未終了行が残っていなければ、停止として着手中を保留へ移す', () => {
    const frontmatter: Frontmatter = { task_status: STATUS_IN_PROGRESS };
    applyCloseUpdates(frontmatter, settings, 1.5, ['2026-01-01 90'], false);
    expect(frontmatter).toEqual({
      task_status: STATUS_PAUSED,
      actual_workload: 1.5,
      daily_minutes: ['2026-01-01 90'],
    });
  });

  it('同じノートの未終了行が残っていれば、ステータスを変えず実績と日別内訳だけを書く', () => {
    const frontmatter: Frontmatter = { task_status: STATUS_IN_PROGRESS };
    applyCloseUpdates(frontmatter, settings, 1.5, ['2026-01-01 90'], true);
    expect(frontmatter).toEqual({
      task_status: STATUS_IN_PROGRESS,
      actual_workload: 1.5,
      daily_minutes: ['2026-01-01 90'],
    });
  });

  it('未終了行が残っていて日別内訳が null のときは、daily_minutes に触らない', () => {
    const frontmatter: Frontmatter = { daily_minutes: ['2026-01-01 30'] };
    applyCloseUpdates(frontmatter, settings, 1, null, true);
    expect(frontmatter).toEqual({ actual_workload: 1, daily_minutes: ['2026-01-01 30'] });
  });
});

describe('completionUpdatesFor', () => {
  it('ステータスを完了にし、完了日と、ログにある累計・日別内訳を書く指示を返す', () => {
    expect(completionUpdatesFor(settings, '2026-02-01', 2.5, ['2026-01-31 150'])).toStrictEqual({
      task_status: STATUS_COMPLETED,
      completion_date: '2026-02-01',
      actual_workload: 2.5,
      daily_minutes: ['2026-01-31 150'],
    });
  });

  it('ログに記録が無い（null）ときは、累計も日別内訳も指示に含めない', () => {
    expect(completionUpdatesFor(settings, '2026-02-01', null, null)).toStrictEqual({
      task_status: STATUS_COMPLETED,
      completion_date: '2026-02-01',
    });
  });

  it('設定されたプロパティ名と完了のステータス値に追従する', () => {
    const custom = {
      ...settings,
      statusProperty: 'state',
      statusCompleted: 'Done',
      completeDateProperty: 'done_on',
    };
    expect(completionUpdatesFor(custom, '2026-02-01', null, null)).toStrictEqual({
      state: 'Done',
      done_on: '2026-02-01',
    });
  });
});

describe('applyStartUpdates', () => {
  it('ステータスを着手中にし、着手日が無ければ書く', () => {
    const frontmatter: Frontmatter = { task_status: '20_Todo' };
    applyStartUpdates(frontmatter, settings, '2026-02-01');
    expect(frontmatter).toEqual({ task_status: STATUS_IN_PROGRESS, start_date: '2026-02-01' });
  });

  it('着手日は初回のみ設定し、既にあれば上書きしない', () => {
    const frontmatter: Frontmatter = { task_status: STATUS_PAUSED, start_date: '2026-01-01' };
    applyStartUpdates(frontmatter, settings, '2026-02-01');
    expect(frontmatter.start_date).toBe('2026-01-01');
    expect(frontmatter.task_status).toBe(STATUS_IN_PROGRESS);
  });

  it('着手日が空値なら未設定として書く', () => {
    const frontmatter: Frontmatter = { start_date: null };
    applyStartUpdates(frontmatter, settings, '2026-02-01');
    expect(frontmatter.start_date).toBe('2026-02-01');
  });

  it('完了日を削除する', () => {
    const frontmatter: Frontmatter = {
      task_status: STATUS_COMPLETED,
      start_date: '2026-01-01',
      completion_date: '2026-01-05',
    };
    applyStartUpdates(frontmatter, settings, '2026-02-01');
    expect(frontmatter).not.toHaveProperty('completion_date');
  });

  it('ステータスが配列なら、着手中も要素数1の配列で書く', () => {
    const frontmatter: Frontmatter = { task_status: [STATUS_PAUSED] };
    applyStartUpdates(frontmatter, settings, '2026-02-01');
    expect(frontmatter.task_status).toEqual([STATUS_IN_PROGRESS]);
  });
});

describe('needsLiveRead', () => {
  it('累計と日別内訳の両方が確定していれば読まない', () => {
    expect(needsLiveRead(totals(1, ['2026-01-01 60']), NOTE)).toBe(false);
  });

  it('日別内訳を作らない設定なら、累計が確定していれば読まない', () => {
    expect(needsLiveRead(totals(1, null, false), NOTE)).toBe(false);
  });

  it('記録の無いノートは既存値を確認するため読む', () => {
    expect(needsLiveRead(totals(null, null), NOTE)).toBe(true);
  });
});

describe('derivedPropertyChangesFor', () => {
  it('記録があるノートは、読み込み無しで実績と日別内訳を書き込み指示にする', () => {
    expect(derivedPropertyChangesFor(null, settings, totals(2, ['2026-01-01 120']), NOTE)).toEqual({
      updates: { actual_workload: 2, daily_minutes: ['2026-01-01 120'] },
      removeKeys: [],
    });
  });

  it('日別内訳を作らない設定では daily_minutes に触らない', () => {
    expect(derivedPropertyChangesFor(null, settings, totals(2, null, false), NOTE)).toEqual({
      updates: { actual_workload: 2 },
      removeKeys: [],
    });
  });

  it('記録の無いノートは、実績を持っていれば 0 に戻し、日別内訳は削除する', () => {
    const content = noteContent(['actual_workload: 3', 'daily_minutes:', '  - 2026-01-01 180']);
    expect(derivedPropertyChangesFor(content, settings, totals(null, null), NOTE)).toEqual({
      updates: { actual_workload: 0 },
      removeKeys: ['daily_minutes'],
    });
  });

  it('記録の無いノートで、プロパティを持っていなければ新規に生やさない（変更なし）', () => {
    const content = noteContent(['task_status: 30_Paused']);
    expect(derivedPropertyChangesFor(content, settings, totals(null, null), NOTE)).toBeNull();
  });

  it('記録の無いノートで、日別内訳だけを持っていれば日別内訳だけ削除する', () => {
    const content = noteContent(['daily_minutes:', '  - 2026-01-01 60']);
    expect(derivedPropertyChangesFor(content, settings, totals(null, null), NOTE)).toEqual({
      updates: {},
      removeKeys: ['daily_minutes'],
    });
  });

  it('日別内訳を作らない設定では、記録の無いノートの daily_minutes を削除しない', () => {
    const content = noteContent(['daily_minutes:', '  - 2026-01-01 60']);
    expect(
      derivedPropertyChangesFor(content, settings, totals(null, null, false), NOTE),
    ).toBeNull();
  });

  it('累計はあるが日別内訳が無いノートは、既存の daily_minutes を削除する', () => {
    const content = noteContent(['daily_minutes:', '  - 2026-01-01 60']);
    expect(derivedPropertyChangesFor(content, settings, totals(1, null), NOTE)).toEqual({
      updates: { actual_workload: 1 },
      removeKeys: ['daily_minutes'],
    });
  });

  it('既存値の確認が必要なのに内容が渡されなければ例外にする', () => {
    expect(() => derivedPropertyChangesFor(null, settings, totals(null, null), NOTE)).toThrow();
  });
});

describe('isReconcileNoop', () => {
  it('実績と日別内訳が期待値と同じなら変更なし', () => {
    const content = noteContent(['actual_workload: 1.5', 'daily_minutes:', '  - 2026-01-01 90']);
    expect(isReconcileNoop(content, settings, 1.5, ['2026-01-01 90'])).toBe(true);
  });

  it('実績が違えば変更あり', () => {
    const content = noteContent(['actual_workload: 1', 'daily_minutes:', '  - 2026-01-01 90']);
    expect(isReconcileNoop(content, settings, 1.5, ['2026-01-01 90'])).toBe(false);
  });

  it('日別内訳が違えば変更あり', () => {
    const content = noteContent(['actual_workload: 1.5', 'daily_minutes:', '  - 2026-01-01 60']);
    expect(isReconcileNoop(content, settings, 1.5, ['2026-01-01 90'])).toBe(false);
  });

  it('記録の無いノートで実績が既に 0 かつ日別内訳が無ければ変更なし', () => {
    const content = noteContent(['actual_workload: 0']);
    expect(isReconcileNoop(content, settings, null, null)).toBe(true);
  });

  it('記録の無いノートで、プロパティが何も無ければ変更なし', () => {
    expect(isReconcileNoop(noteContent(['task_status: 30_Paused']), settings, null, null)).toBe(
      true,
    );
  });

  it('記録の無いノートで、実績が 0 以外なら変更あり', () => {
    expect(isReconcileNoop(noteContent(['actual_workload: 2']), settings, null, null)).toBe(false);
  });

  it('記録の無いノートで、日別内訳が残っていれば変更あり', () => {
    const content = noteContent(['actual_workload: 0', 'daily_minutes:', '  - 2026-01-01 60']);
    expect(isReconcileNoop(content, settings, null, null)).toBe(false);
  });

  it('日別内訳を作らない設定では、日別内訳の差を見ない', () => {
    const custom = { ...settings, dailyMinutesEnabled: false };
    const content = noteContent(['actual_workload: 1.5', 'daily_minutes:', '  - 2026-01-01 60']);
    expect(isReconcileNoop(content, custom, 1.5, ['2026-01-01 90'])).toBe(true);
  });
});

describe('applyReconcile', () => {
  it('実績と日別内訳を期待値へそろえ、書き換えたら true を返す', () => {
    const frontmatter: Frontmatter = { actual_workload: 1, daily_minutes: ['2026-01-01 60'] };
    expect(applyReconcile(frontmatter, settings, 2, ['2026-01-01 120'])).toBe(true);
    expect(frontmatter).toEqual({ actual_workload: 2, daily_minutes: ['2026-01-01 120'] });
  });

  it('既に期待値どおりなら何も書かず false を返す', () => {
    const frontmatter: Frontmatter = { actual_workload: 2, daily_minutes: ['2026-01-01 120'] };
    expect(applyReconcile(frontmatter, settings, 2, ['2026-01-01 120'])).toBe(false);
  });

  it('記録の無いノートは、実績を 0 に戻し、日別内訳を削除する', () => {
    const frontmatter: Frontmatter = { actual_workload: 2, daily_minutes: ['2026-01-01 120'] };
    expect(applyReconcile(frontmatter, settings, null, null)).toBe(true);
    expect(frontmatter).toEqual({ actual_workload: 0 });
  });

  it('記録の無いノートで、実績が既に 0 なら変更なし', () => {
    const frontmatter: Frontmatter = { actual_workload: 0 };
    expect(applyReconcile(frontmatter, settings, null, null)).toBe(false);
    expect(frontmatter).toEqual({ actual_workload: 0 });
  });

  it('記録の無いノートで、プロパティが無ければ新規に生やさない', () => {
    const frontmatter: Frontmatter = { task_status: STATUS_PAUSED };
    expect(applyReconcile(frontmatter, settings, null, null)).toBe(false);
    expect(frontmatter).toEqual({ task_status: STATUS_PAUSED });
  });

  it('日別内訳を作らない設定では、daily_minutes を読まず書かず削除もしない', () => {
    const custom = { ...settings, dailyMinutesEnabled: false };
    const frontmatter: Frontmatter = { actual_workload: 1, daily_minutes: ['2026-01-01 60'] };
    expect(applyReconcile(frontmatter, custom, 2, ['2026-01-01 120'])).toBe(true);
    expect(frontmatter).toEqual({ actual_workload: 2, daily_minutes: ['2026-01-01 60'] });
  });
});
