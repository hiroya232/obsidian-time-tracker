/**
 * app のユースケースのテストが共有するログ行・ノートの固定値と検証ヘルパー。
 * テスト以外から import しない。
 */
import { expect } from 'vitest';
import type { Frontmatter } from '../../core/frontmatter';
import { STATUS_IN_PROGRESS } from '../../core/status';
import type { Harness } from './harness';

export const HEADER = '| 開始 | 終了 | 分 | 対象ノート | 終了理由 |';
export const SEPARATOR = '| --- | --- | --- | --- | --- |';
export const MULTIPLE_OPEN_WARNING =
  '⚠️ 未終了のセッションが複数あります。time-log.md を確認してください';
export const NO_SNAPSHOT_SUFFIX =
  '（記録が無いため status・start_date・completion_date は変更していません）';

// ログ本体の正規形（シリアライザの出力と同じ書式）。
export const ALPHA_0817 = '| 2026-08-17 09:00 | 2026-08-17 10:00 | 60 | [[Alpha]] |  |';
export const ALPHA_OPEN = '| 2026-08-18 09:00 |  |  | [[Alpha]] |  |';
/** ALPHA_OPEN を 2026-08-18 10:00 に自動切替で閉じた行。 */
export const ALPHA_SWITCHED = '| 2026-08-18 09:00 | 2026-08-18 10:00 | 60 | [[Alpha]] | 自動切替 |';
export const BETA_OPEN = '| 2026-08-18 10:00 |  |  | [[Beta]] |  |';
export const BETA_OPEN_EARLY = '| 2026-08-18 08:00 |  |  | [[Beta]] |  |';

export function logOf(...lines: string[]): string {
  return `${[HEADER, SEPARATOR, ...lines].join('\n')}\n`;
}

/** 計測中のノート（累計 1 時間、日別内訳あり）。 */
export const ALPHA_WORKING: Frontmatter = {
  task_status: STATUS_IN_PROGRESS,
  start_date: '2026-08-17',
  actual_workload: 1,
  daily_minutes: ['2026-08-17 60'],
};

/** ログ（正本）から導いた累計と日別内訳が、ノートの frontmatter と一致することを確かめる。 */
export function expectDerivedValuesMatchLog(t: Harness, path: string): void {
  const derived = t.derivedValuesFromLog(path);
  const frontmatter = t.taskNotes.frontmatterOf(path);
  expect(frontmatter.actual_workload).toBe(derived.actualHours);
  expect(frontmatter.daily_minutes).toEqual(derived.dailyMinutes);
}
