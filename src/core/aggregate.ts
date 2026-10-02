import { TimeLogEntry } from './log';
import { minutesToQuarterHours } from './duration';
import type { LinkResolver } from './link-resolver';

/**
 * ノート単位の累計（時間・0.25刻み）。未終了行は集計に含めない。
 * `canonicalLink` を渡すと、同一ノートへの異なるリンク表記を1件にまとめて集計する
 * （エントリ配列を作り直さずに済ませるため、正規化は集計時に行う）。
 */
export function aggregateByNote(
  entries: TimeLogEntry[],
  canonicalLink: (noteLink: string) => string = (noteLink) => noteLink,
): Map<string, number> {
  const totalMinutes = new Map<string, number>();
  for (const entry of entries) {
    if (entry.end === null || entry.minutes === null) continue;
    const noteLink = canonicalLink(entry.noteLink);
    totalMinutes.set(noteLink, (totalMinutes.get(noteLink) ?? 0) + entry.minutes);
  }

  const totalHours = new Map<string, number>();
  for (const [noteLink, minutes] of totalMinutes) {
    totalHours.set(noteLink, minutesToQuarterHours(minutes));
  }
  return totalHours;
}

/**
 * ノート×日付単位の累計（分・整数）。未終了行は集計に含めない。
 * 日をまたぐセッションは開始日（`entry.start` の日付部分）に全量を計上する（分割しない）。
 * 各ノートの値は `"YYYY-MM-DD <分>"` 形式の文字列配列で、日付の降順（新しい順）に並べる。
 * `YYYY-MM-DD` は辞書順ソートが日付順と一致するため、Date を経由せず文字列のまま扱う。
 */
export function aggregateByNoteAndDate(
  entries: TimeLogEntry[],
  canonicalLink: (noteLink: string) => string = (noteLink) => noteLink,
): Map<string, string[]> {
  const minutesByNoteAndDate = new Map<string, Map<string, number>>();
  for (const entry of entries) {
    if (entry.end === null || entry.minutes === null) continue;
    const noteLink = canonicalLink(entry.noteLink);
    const date = entry.start.slice(0, 10);
    const byDate = minutesByNoteAndDate.get(noteLink) ?? new Map<string, number>();
    byDate.set(date, (byDate.get(date) ?? 0) + entry.minutes);
    minutesByNoteAndDate.set(noteLink, byDate);
  }

  const result = new Map<string, string[]>();
  for (const [noteLink, byDate] of minutesByNoteAndDate) {
    const dates = [...byDate.keys()].sort().reverse();
    result.set(
      noteLink,
      dates.map((date) => `${date} ${byDate.get(date)}`),
    );
  }
  return result;
}

/** ノート別の累計（時間）と、ノート×日付の分内訳。 */
export interface NoteTotals {
  totals: Map<string, number>;
  /** 日別内訳を作らない設定のときは null。 */
  dailyTotals: Map<string, string[]> | null;
}

/**
 * `aggregateByNote` と、dailyEnabled のときだけ `aggregateByNoteAndDate` を同じ
 * `canonicalLink` でまとめて集計する。OFFの場合は日別内訳の計算自体を省く。
 */
function aggregateNoteTotals(
  entries: TimeLogEntry[],
  canonicalLink: (noteLink: string) => string,
  dailyEnabled: boolean,
): NoteTotals {
  return {
    totals: aggregateByNote(entries, canonicalLink),
    dailyTotals: dailyEnabled ? aggregateByNoteAndDate(entries, canonicalLink) : null,
  };
}

/**
 * リンクの解決結果（`resolver.canonicalLink`）で表記をそろえて、ノート別の累計と日別内訳を
 * まとめて集計する。同一ノートへの異なるリンク表記（例: `[[Task]]` と `[[Task.md]]`）は
 * 解決先ファイル基準の表記へ統一して合算する。
 */
export function aggregateNotesByResolver(
  entries: TimeLogEntry[],
  resolver: Pick<LinkResolver<unknown>, 'canonicalLink'>,
  dailyEnabled: boolean,
): NoteTotals {
  return aggregateNoteTotals(entries, (noteLink) => resolver.canonicalLink(noteLink), dailyEnabled);
}

/** ログに1件も記録がないノートは null を返す（実績を新規付与しないため 0 と区別する）。 */
export function hoursOf({ totals }: NoteTotals, noteKey: string): number | null {
  return totals.get(noteKey) ?? null;
}

/**
 * ログに1件も記録がないノート、または日別内訳を作らない設定のときは null を返す
 * （daily_minutes を新規付与しないため空配列と区別する）。
 */
export function dailyMinutesOf({ dailyTotals }: NoteTotals, noteKey: string): string[] | null {
  return dailyTotals?.get(noteKey) ?? null;
}
