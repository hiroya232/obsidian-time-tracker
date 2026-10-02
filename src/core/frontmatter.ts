import { dailyMinutesOf, hoursOf, NoteTotals } from './aggregate';
import {
  actualHoursUpdateFor,
  dailyMinutesUpdateFor,
  frontmatterListPropertyValueFor,
  frontmatterPropertyValueFor,
} from './recalculate';
import type { TimeTrackerSettings } from './settings';
import { pausedStatusFor, wrapLikeCurrent } from './status';
import type { UndoFrontmatterSnapshot } from './undo';

/** processFrontMatter のコールバックが受け取る、ライブの frontmatter オブジェクト。 */
export type Frontmatter = Record<string, unknown>;

/** frontmatter の判定が参照する設定（プロパティ名とステータス値）。 */
export type FrontmatterSettings = Pick<
  TimeTrackerSettings,
  | 'statusProperty'
  | 'statusInProgress'
  | 'statusPaused'
  | 'statusCompleted'
  | 'startDateProperty'
  | 'completeDateProperty'
  | 'actualHoursProperty'
  | 'dailyMinutesProperty'
  | 'dailyMinutesEnabled'
>;

/** frontmatter への書き込み指示。値が確定した更新と、削除するキー。 */
export interface FrontmatterChanges {
  updates: Record<string, unknown>;
  removeKeys: string[];
}

/** 取り消し・やり直し用に、frontmatter の現在値をスナップショットとして取り出す。 */
export function snapshotFrontmatter(
  notePath: string,
  frontmatter: Frontmatter,
  settings: FrontmatterSettings,
): UndoFrontmatterSnapshot {
  return {
    notePath,
    status: frontmatter[settings.statusProperty],
    startDate: frontmatter[settings.startDateProperty],
    completeDate: frontmatter[settings.completeDateProperty],
    actualHours: frontmatter[settings.actualHoursProperty],
  };
}

/**
 * updates を書き込み、removeKeys を削除する。
 * ステータスプロパティがリスト型（配列）の場合、文字列定数を書く箇所でも要素数1の配列という形を保つ。
 * undo/redoの復元のように既にスナップショットの形（配列を含む）で渡された値はそのまま書く。
 */
export function applyFrontmatterUpdates(
  frontmatter: Frontmatter,
  settings: FrontmatterSettings,
  updates: Record<string, unknown>,
  removeKeys: string[] = [],
): void {
  for (const [key, value] of Object.entries(updates)) {
    if (key === settings.statusProperty && typeof value === 'string') {
      frontmatter[key] = wrapLikeCurrent(frontmatter[key], value);
    } else {
      frontmatter[key] = value;
    }
  }
  for (const key of removeKeys) {
    delete frontmatter[key];
  }
}

/** 累計と日別内訳を書く。日別内訳は null（記録が無い・日別内訳を作らない設定）なら触らない。 */
function applyTotals(
  frontmatter: Frontmatter,
  settings: FrontmatterSettings,
  hours: number,
  daily: string[] | null,
): void {
  frontmatter[settings.actualHoursProperty] = hours;
  if (daily !== null) {
    frontmatter[settings.dailyMinutesProperty] = daily;
  }
}

/**
 * 停止したノートの frontmatter を更新する。実績は常に、ステータスは着手中だったときだけ保留にする。
 * ステータスの判定は processFrontMatter のコールバック内（ライブの値）で行う。metadataCache は
 * 書き込み直後の反映に遅延があり、直前の開始・完了操作の値を読み落として誤判定する可能性があるため。
 */
export function applyStopUpdates(
  frontmatter: Frontmatter,
  settings: FrontmatterSettings,
  hours: number,
  daily: string[] | null,
): void {
  applyTotals(frontmatter, settings, hours, daily);
  const paused = pausedStatusFor(
    frontmatter[settings.statusProperty],
    settings.statusInProgress,
    settings.statusPaused,
  );
  if (paused !== null) {
    frontmatter[settings.statusProperty] = paused;
  }
}

/**
 * 計測の終了後にノートの frontmatter を更新する。終了後も同じノートの未終了行が残る異常系
 * （docs/spec.md 2.6）では計測中とみなし、ステータスを変えず累計と日別内訳だけを書く。
 * 残っていなければ停止として扱う（applyStopUpdates）。
 */
export function applyCloseUpdates(
  frontmatter: Frontmatter,
  settings: FrontmatterSettings,
  hours: number,
  daily: string[] | null,
  stillOpen: boolean,
): void {
  if (stillOpen) {
    applyTotals(frontmatter, settings, hours, daily);
  } else {
    applyStopUpdates(frontmatter, settings, hours, daily);
  }
}

/**
 * タスク完了時の書き込み指示。ステータスと完了日に加え、ログに記録があるノートだけ累計・日別内訳を書く
 * （記録が無いノートへ actual_workload: 0 を新規に生やさない。docs/spec.md 2.6）。
 */
export function completionUpdatesFor(
  settings: FrontmatterSettings,
  completionDate: string,
  hours: number | null,
  daily: string[] | null,
): Record<string, unknown> {
  const updates: Record<string, unknown> = {
    [settings.statusProperty]: settings.statusCompleted,
    [settings.completeDateProperty]: completionDate,
  };
  if (hours !== null) {
    updates[settings.actualHoursProperty] = hours;
  }
  if (daily !== null) {
    updates[settings.dailyMinutesProperty] = daily;
  }
  return updates;
}

/** ステータスを着手中にし、着手日は未設定のときだけ書き、完了日は削除する。 */
export function applyStartUpdates(
  frontmatter: Frontmatter,
  settings: FrontmatterSettings,
  startDate: string,
): void {
  const currentStatus = frontmatter[settings.statusProperty];
  frontmatter[settings.statusProperty] = wrapLikeCurrent(currentStatus, settings.statusInProgress);
  if (!frontmatter[settings.startDateProperty]) {
    frontmatter[settings.startDateProperty] = startDate;
  }
  delete frontmatter[settings.completeDateProperty];
}

/**
 * 派生値の同期で、ノートの現在の内容（既存プロパティの有無）を読む必要があるか。
 * 累計と日別内訳の両方が確定している場合は、既存値の有無を確認する必要が無い。
 */
export function needsLiveRead(aggregated: NoteTotals, noteKey: string): boolean {
  const hours = hoursOf(aggregated, noteKey);
  const daily = dailyMinutesOf(aggregated, noteKey);
  return hours === null || (aggregated.dailyTotals !== null && daily === null);
}

/**
 * 実績プロパティと日別内訳をログの集計値へ同期するための書き込み指示を返す（undo/redo経路用）。
 * ログに記録が無い場合（null）は、既存の値を持っていないノートに新規で生やさない。
 * 既に値を持つノートは、実績は 0 に巻き戻し、日別内訳はプロパティごと削除する
 * （空配列を残さない。daily_minutes に「0」に相当する空き値が無いため）。
 * 変更が無ければ null を返す。
 *
 * content は needsLiveRead が true のときだけ必要なノートの現在の内容。
 * 既存値の有無は metadataCache ではなく読み出した内容で判定する（直前の書き込み直後は
 * metadataCache の反映が追いついていない可能性があるため）。
 */
export function derivedPropertyChangesFor(
  content: string | null,
  settings: FrontmatterSettings,
  aggregated: NoteTotals,
  noteKey: string,
): FrontmatterChanges | null {
  const updates: Record<string, unknown> = {};
  const removeKeys: string[] = [];

  const hours = hoursOf(aggregated, noteKey);
  const daily = dailyMinutesOf(aggregated, noteKey);
  const liveContent = (): string => {
    if (content === null) {
      throw new Error('Time tracker: note content is required to read existing properties');
    }
    return content;
  };

  if (hours !== null) {
    updates[settings.actualHoursProperty] = hours;
  } else if (frontmatterPropertyValueFor(liveContent(), settings.actualHoursProperty).present) {
    updates[settings.actualHoursProperty] = 0;
  }

  if (aggregated.dailyTotals) {
    if (daily !== null) {
      updates[settings.dailyMinutesProperty] = daily;
    } else if (
      frontmatterListPropertyValueFor(liveContent(), settings.dailyMinutesProperty).present
    ) {
      removeKeys.push(settings.dailyMinutesProperty);
    }
  }

  if (Object.keys(updates).length === 0 && removeKeys.length === 0) return null;
  return { updates, removeKeys };
}

/**
 * 再計算時、ノートの内容から見て actual_workload・daily_minutes がすでに期待値どおりか。
 * 両方とも変更が無ければ true を返し、呼び出し側は processFrontMatter 自体を省く。
 * daily_minutes は設定でOFFの場合、判定の対象にしない。
 */
export function isReconcileNoop(
  content: string,
  settings: FrontmatterSettings,
  expectedHours: number | null,
  expectedDaily: string[] | null,
): boolean {
  const currentHours = frontmatterPropertyValueFor(content, settings.actualHoursProperty);
  const hoursNoop =
    actualHoursUpdateFor(currentHours.present ? currentHours.value : undefined, expectedHours) ===
    null;

  let dailyNoop = true;
  if (settings.dailyMinutesEnabled) {
    const currentDaily = frontmatterListPropertyValueFor(content, settings.dailyMinutesProperty);
    dailyNoop =
      dailyMinutesUpdateFor(currentDaily.present ? currentDaily.value : undefined, expectedDaily)
        .action === 'none';
  }
  return hoursNoop && dailyNoop;
}

/**
 * 再計算で、ライブの frontmatter を期待値へそろえる。何か書き換えたら true を返す。
 * 更新判定は metadataCache ではなくライブの値で行う（移行直後や他端末からの同期の反映直後は
 * キャッシュがファイルの内容と一致しないことがあるため）。
 * daily_minutes は設定でOFFの場合、読み取り・書き込みとも一切行わない。
 */
export function applyReconcile(
  frontmatter: Frontmatter,
  settings: FrontmatterSettings,
  expectedHours: number | null,
  expectedDaily: string[] | null,
): boolean {
  let updated = false;

  const nextHours = actualHoursUpdateFor(frontmatter[settings.actualHoursProperty], expectedHours);
  if (nextHours !== null) {
    frontmatter[settings.actualHoursProperty] = nextHours;
    updated = true;
  }

  if (settings.dailyMinutesEnabled) {
    const dailyUpdate = dailyMinutesUpdateFor(
      frontmatter[settings.dailyMinutesProperty],
      expectedDaily,
    );
    if (dailyUpdate.action === 'set') {
      frontmatter[settings.dailyMinutesProperty] = dailyUpdate.value;
      updated = true;
    } else if (dailyUpdate.action === 'delete') {
      delete frontmatter[settings.dailyMinutesProperty];
      updated = true;
    }
  }
  return updated;
}
