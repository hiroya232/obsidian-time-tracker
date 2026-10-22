/**
 * app のユースケース（Tracking・History・Recalculation）を、インメモリのポートで組み立てるテスト用の一式。
 * テスト以外から import しない。
 * 時刻は setNow・advance で固定・進行させ、計測中セッションの表示への通知は refreshedEntries に記録する。
 */
import { aggregateNotesByResolver, dailyMinutesOf, hoursOf } from '../../core/aggregate';
import { parseDateTime } from '../../core/duration';
import { entriesOf, parseLogRows, type TimeLogEntry } from '../../core/log';
import { DEFAULT_SETTINGS, type TimeTrackerSettings } from '../../core/settings';
import { History } from '../history';
import { Recalculation } from '../recalculation';
import { Tracking } from '../tracking';
import {
  InMemoryLogStore,
  InMemoryNoteResolverFactory,
  InMemoryTaskNoteStore,
  noteRefOf,
  RecordingNotifier,
  type WriteJournal,
} from './in-memory-ports';

export const LOG_PATH = 'time-log.md';

export interface HarnessOptions {
  /** vault に置くノート（path → frontmatter）。 */
  notes?: Record<string, Record<string, unknown>>;
  settings?: Partial<TimeTrackerSettings>;
}

export function createHarness(log: string, options: HarnessOptions = {}) {
  const journal: WriteJournal = [];
  let disposed = false;
  let nowMs = new Date(2026, 7, 18, 12, 0).getTime();
  const settings: TimeTrackerSettings = { ...DEFAULT_SETTINGS, ...options.settings };
  const logStore = new InMemoryLogStore(LOG_PATH, log, { isDisposed: () => disposed, journal });
  const taskNotes = new InMemoryTaskNoteStore({ journal, logStore });
  for (const [path, frontmatter] of Object.entries(options.notes ?? {})) {
    taskNotes.add(path, frontmatter);
  }
  const resolvers = new InMemoryNoteResolverFactory(taskNotes);
  const notifier = new RecordingNotifier();
  const refreshedEntries: TimeLogEntry[][] = [];
  const refreshActiveSession = (entries: TimeLogEntry[]): void => {
    refreshedEntries.push(entries);
  };
  const now = (): Date => new Date(nowMs);
  const recalculation = new Recalculation({
    logStore,
    taskNotes,
    resolvers,
    notifier,
    getSettings: () => settings,
    isDisposed: () => disposed,
    refreshActiveSession,
    resetHistories: () => history.reset(),
  });
  const history: History = new History({
    logStore,
    taskNotes,
    resolvers,
    notifier,
    recalculation,
    getSettings: () => settings,
    refreshActiveSession,
    now,
  });
  const tracking = new Tracking({
    logStore,
    taskNotes,
    resolvers,
    notifier,
    recalculation,
    history,
    getSettings: () => settings,
    now,
    onEntriesChanged: refreshActiveSession,
  });
  return {
    tracking,
    history,
    recalculation,
    logStore,
    taskNotes,
    resolvers,
    notifier,
    journal,
    refreshedEntries,
    settings,
    /** 現在時刻を `YYYY-MM-DD HH:mm`（ローカル時刻）へ固定する。 */
    setNow: (dateTime: string) => {
      nowMs = parseDateTime(dateTime).getTime();
    },
    advance: (ms: number) => {
      nowMs += ms;
    },
    dispose: () => {
      disposed = true;
    },
    /** ログ（正本）の現在の内容から導いた、path のノートの累計と日別内訳。 */
    derivedValuesFromLog: (path: string) => {
      const resolver = resolvers.create(noteRefOf(LOG_PATH));
      const aggregated = aggregateNotesByResolver(
        entriesOf(parseLogRows(logStore.currentContent())),
        resolver,
        true,
      );
      const noteKey = resolver.canonicalLinkForFile(noteRefOf(path));
      return {
        actualHours: hoursOf(aggregated, noteKey),
        dailyMinutes: dailyMinutesOf(aggregated, noteKey),
      };
    },
  };
}

export type Harness = ReturnType<typeof createHarness>;
