import { TimeLogEntry } from './log';
import { minutesToHours } from './duration';

/** ノート単位の累計（時間・小数2桁）。未終了行は集計に含めない。 */
export function aggregateByNote(entries: TimeLogEntry[]): Map<string, number> {
  const totalMinutes = new Map<string, number>();
  for (const entry of entries) {
    if (entry.end === null || entry.minutes === null) continue;
    totalMinutes.set(entry.noteLink, (totalMinutes.get(entry.noteLink) ?? 0) + entry.minutes);
  }

  const totalHours = new Map<string, number>();
  for (const [noteLink, minutes] of totalMinutes) {
    totalHours.set(noteLink, minutesToHours(minutes));
  }
  return totalHours;
}
