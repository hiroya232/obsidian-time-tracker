import { entriesOf, type LogRow } from '../core/log';
import type { LogStore, NoteRef } from './ports';
import type { Recalculation } from './recalculation';

/**
 * 計測・取り消しの結果としてログを書き込む。
 * 自分の書き込みでは自動再計算をスキップするため、未終了行の重複検知は書き込み直後にここで行う（spec 2.2）。
 */
export async function writeLogRows(
  deps: {
    logStore: Pick<LogStore, 'write'>;
    recalculation: Pick<Recalculation, 'warnIfMultipleOpenEntries'>;
  },
  ref: NoteRef,
  rows: LogRow[],
): Promise<void> {
  await deps.logStore.write(ref, rows);
  deps.recalculation.warnIfMultipleOpenEntries(entriesOf(rows));
}
