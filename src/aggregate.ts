import { TimeLogEntry } from './log';
import { minutesToHours } from './duration';

/**
 * ノート単位の累計（時間・小数2桁）。未終了行は集計に含めない。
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
    totalHours.set(noteLink, minutesToHours(minutes));
  }
  return totalHours;
}
