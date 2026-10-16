import { aggregateNotesByResolver, NoteTotals } from '../core/aggregate';
import { derivedPropertyChangesFor, needsLiveRead } from '../core/frontmatter';
import type { LinkResolver } from '../core/link-resolver';
import {
  entriesOf,
  LogRow,
  normalizeLog,
  NormalizedLog,
  parseLogRows,
  serializeLogRows,
  TimeLogEntry,
  undoLastAction,
} from '../core/log';
import type { TimeTrackerSettings } from '../core/settings';
import {
  createOperationHistory,
  createUndoHistory,
  frontmatterUpdatesForSnapshot,
  OperationHistory,
  pruneUndoHistory,
  recordOperation,
  recordUndo,
  takeOperation,
  takeRedo,
  TrackedOperation,
  UndoFrontmatterSnapshot,
  UndoHistory,
} from '../core/undo';
import { writeFrontmatterUpdates } from './frontmatter-mutation';
import { writeLogRows } from './log-write';
import type { LogStore, NoteRef, NoteResolverFactory, Notifier, TaskNoteStore } from './ports';
import type { Recalculation } from './recalculation';

export interface HistoryDeps {
  logStore: LogStore;
  taskNotes: TaskNoteStore;
  resolvers: NoteResolverFactory;
  notifier: Notifier;
  /** 全再計算（スナップショットの無い redo）と、未終了行の重複通知だけを使う。 */
  recalculation: Pick<Recalculation, 'recalculateAll' | 'warnIfMultipleOpenEntries'>;
  getSettings: () => TimeTrackerSettings;
  /** 復元したログのエントリを、計測中セッションの表示へ反映する。 */
  refreshActiveSession: (entries: TimeLogEntry[]) => void;
  now: () => Date;
}

function undoNoticeFor(operation: TrackedOperation, primaryFile: NoteRef | null): string {
  const label = primaryFile ? `「${primaryFile.basename}」の` : '';
  switch (operation.kind) {
    case 'start':
      return `${label}開始を取り消しました`;
    case 'stop':
      return `${label}終了を取り消し、計測を再開しました`;
    case 'completion':
      return `${label}完了を取り消しました`;
  }
}

/**
 * 開始・停止・完了の操作履歴（undo 用）と、取り消した操作の履歴（redo 用）を保持し、
 * 直前の操作の取り消しとやり直しを行うユースケース。
 * 呼び出し元は OperationRunner の中で undo・redo・record を呼び、他のログ操作と直列に実行する。
 * 履歴はプラグインのメモリ内だけに持つ（docs/spec.md 2.3）。
 */
export class History {
  /** 取り消した操作をやり直す（redo）用の履歴。 */
  private undoHistory: UndoHistory = createUndoHistory();
  /** 開始・停止・完了の各操作を、直前の操作を取り消す（undo）用にLIFOで積んだスタック。 */
  private operationHistory: OperationHistory = createOperationHistory();

  constructor(private readonly deps: HistoryDeps) {}

  /** 取り消し（undo）の操作スタックとやり直し（redo）の履歴を両方空にする。 */
  reset(): void {
    this.undoHistory = createUndoHistory();
    this.operationHistory = createOperationHistory();
  }

  /** 開始・停止・完了の操作を操作スタックへ積み、redo履歴を無効化する（以降のログ変更と整合しなくなるため）。 */
  record(operation: Omit<TrackedOperation, 'recordedAt'>): void {
    this.operationHistory = recordOperation(this.operationHistory, {
      ...operation,
      recordedAt: this.deps.now().getTime(),
    });
    this.undoHistory = createUndoHistory();
  }

  /** 直前の操作を取り消す。操作スタックに対応する操作があれば frontmatter ごと完全に、無ければログの巻き戻しだけを行う。 */
  async undo(): Promise<void> {
    const { logStore, resolvers } = this.deps;
    const { ref: logFile, rows } = await logStore.read();
    const resolver = resolvers.create(logFile);
    // serializeLogRows の出力はすでに正規形なので、比較のために正規化し直す必要はない。
    const currentLog = serializeLogRows(rows);
    const now = this.deps.now().getTime();

    const opResult = takeOperation(this.operationHistory, currentLog, now);
    this.operationHistory = opResult.history;

    if (opResult.kind === 'ready') {
      await this.undoTrackedOperation(logFile, opResult.operation, resolver);
      return;
    }

    await this.undoWithoutSnapshot(logFile, rows, currentLog, resolver);
  }

  /** 取り消した操作を1段だけやり直す。 */
  async redo(): Promise<void> {
    const { logStore, taskNotes, resolvers, notifier, recalculation, getSettings } = this.deps;
    const now = this.deps.now().getTime();
    const prunedHistory = pruneUndoHistory(this.undoHistory, now);
    this.undoHistory = prunedHistory;
    if (prunedHistory.entries.length === 0) {
      notifier.notify('やり直せる操作がありません');
      return;
    }

    const logRef = taskNotes.get(getSettings().logFilePath);
    if (logRef === null) {
      this.undoHistory = createUndoHistory();
      notifier.notify('ログが変更されているため、やり直せません');
      return;
    }

    // ファイルから読んだ生の内容が、書式のゆらぎを吸収する唯一の入口。ここで1度だけ正規化する。
    const currentLog = normalizeLog(await taskNotes.readContent(logRef));
    const result = takeRedo(prunedHistory, currentLog, now);
    if (result.kind === 'none') {
      this.undoHistory = result.history;
      notifier.notify('やり直せる操作がありません');
      return;
    }
    if (result.kind === 'mismatch') {
      this.undoHistory = result.history;
      notifier.notify('ログが変更されているため、やり直せません');
      return;
    }

    const resolver = resolvers.create(logRef);
    await logStore.writeContent(logRef, result.entry.logBefore);
    // フォールバックUndoには影響ノートのスナップショットが無いため、ここだけvault全体を再計算する。
    // 通常の操作は直後に全影響ノートを復元できるので、不要な全ノート走査を避ける。
    let restored: NoteTotals | null = null;
    if (result.entry.operation === null) {
      // 書き込んだ内容そのものを渡し、ログの読み直しとパースを省く。
      const { logBefore } = result.entry;
      await recalculation.recalculateAll({
        preloaded: { ref: logRef, content: logBefore, rows: parseLogRows(logBefore) },
      });
    } else {
      const restoredEntries = entriesOf(parseLogRows(result.entry.logBefore));
      recalculation.warnIfMultipleOpenEntries(restoredEntries);
      this.deps.refreshActiveSession(restoredEntries);
      restored = this.aggregateNotes(restoredEntries, resolver);
    }

    await this.restoreFrontmatterSnapshots(result.entry.frontmatters, restored, resolver);

    if (result.entry.operation) {
      // 積み直した操作は「たった今記録された」ものとして扱い、24時間の有効期限を仕切り直す。
      this.operationHistory = recordOperation(this.operationHistory, {
        ...result.entry.operation,
        recordedAt: now,
      });
    }
    this.undoHistory = result.history;
    notifier.notify('取り消しをやり直しました');
  }

  /** 操作スタックのエントリを1件、frontmatterごと完全に取り消す。 */
  private async undoTrackedOperation(
    logFile: NoteRef,
    operation: TrackedOperation,
    resolver: LinkResolver<NoteRef>,
  ): Promise<void> {
    const restoredRows = parseLogRows(operation.logBefore);
    await writeLogRows(this.deps, logFile, restoredRows);
    const restoredEntries = entriesOf(restoredRows);
    // 復元後のログに対する集計は、影響ノートが複数あっても1回で足りる。
    const aggregated = this.aggregateNotes(restoredEntries, resolver);

    const primaryFile = await this.restoreFrontmatterSnapshots(
      operation.beforeFrontmatters,
      aggregated,
      resolver,
    );

    this.undoHistory = recordUndo(
      this.undoHistory,
      operation.logAfter,
      operation.logAfter,
      operation.logBefore,
      operation.afterFrontmatters,
      this.deps.now().getTime(),
      operation,
    );

    this.deps.refreshActiveSession(restoredEntries);
    this.deps.notifier.notify(undoNoticeFor(operation, primaryFile));
  }

  /**
   * 操作スタックに対応するエントリが無い場合のフォールバック。ログの巻き戻しと実績の再計算のみ行い、
   * status・start_date・completion_date は推測で書き換えない（2.6 既知の制約）。
   */
  private async undoWithoutSnapshot(
    logFile: NoteRef,
    rows: LogRow[],
    currentLog: NormalizedLog,
    resolver: LinkResolver<NoteRef>,
  ): Promise<void> {
    const { notifier } = this.deps;
    const result = undoLastAction(rows);
    if (result.kind === 'none') {
      notifier.notify('取り消す操作がありません');
      return;
    }
    const logAfter = serializeLogRows(result.rows);
    await writeLogRows(this.deps, logFile, result.rows);
    const newEntries = entriesOf(result.rows);
    const aggregated = this.aggregateNotes(newEntries, resolver);

    const suffix = '（記録が無いため status・start_date・completion_date は変更していません）';
    if (result.kind === 'reopened') {
      const noteFile = resolver.resolveFile(result.entry.noteLink);
      if (noteFile) {
        await this.syncDerivedProperties(noteFile, aggregated, resolver);
      }
      notifier.notify(`「${result.entry.noteLink}」の終了を取り消し、計測を再開しました${suffix}`);
    } else {
      const removedFile = resolver.resolveFile(result.entry.noteLink);
      if (removedFile) {
        await this.syncDerivedProperties(removedFile, aggregated, resolver);
      }

      if (result.reopened) {
        const reopenedFile = resolver.resolveFile(result.reopened.noteLink);
        if (reopenedFile && reopenedFile.path !== removedFile?.path) {
          await this.syncDerivedProperties(reopenedFile, aggregated, resolver);
        }
      }

      notifier.notify(`「${result.entry.noteLink}」の開始を取り消しました${suffix}`);
    }
    this.deps.refreshActiveSession(newEntries);

    this.undoHistory = recordUndo(
      this.undoHistory,
      currentLog,
      currentLog,
      logAfter,
      [],
      this.deps.now().getTime(),
    );
  }

  /**
   * スナップショットの値を各ノートの frontmatter へ書き戻す。書き戻したノートのうち最後のものを返す
   * （取り消し通知の表示名に使う）。frontmatterUpdatesForSnapshot は actual_workload・daily_minutes を
   * 対象外にしているため、restored を渡したときは復元後のログの集計から改めて同期する。
   * フォールバックUndoのやり直しのように全ノートを再計算済みの場合は null を渡して同期を省く。
   */
  private async restoreFrontmatterSnapshots(
    snapshots: UndoFrontmatterSnapshot[],
    restored: NoteTotals | null,
    resolver: LinkResolver<NoteRef>,
  ): Promise<NoteRef | null> {
    const { taskNotes, getSettings } = this.deps;
    let lastRestored: NoteRef | null = null;
    for (const snapshot of snapshots) {
      const noteFile = taskNotes.get(snapshot.notePath);
      if (noteFile === null) continue;
      lastRestored = noteFile;
      const settings = getSettings();
      const { updates, removeKeys } = frontmatterUpdatesForSnapshot(snapshot, {
        status: settings.statusProperty,
        startDate: settings.startDateProperty,
        completeDate: settings.completeDateProperty,
      });
      await writeFrontmatterUpdates(taskNotes, settings, noteFile, updates, removeKeys);
      if (restored !== null) {
        await this.syncDerivedProperties(noteFile, restored, resolver);
      }
    }
    return lastRestored;
  }

  /**
   * 実績プロパティと日別内訳をログから再計算した値へ同期する。
   * 書き込み内容の判定は core/frontmatter.ts の derivedPropertyChangesFor に委ねる。
   * 2プロパティとも1回の processFrontMatter で書く（ノートを2回書かない）。
   *
   * 既存値の有無は metadataCache ではなく読み出した内容で判定する
   * （Recalculation の reconcileActualHours と同じ理由）。どちらも新しい値が確定している場合は読み込みを省く。
   */
  private async syncDerivedProperties(
    file: NoteRef,
    aggregated: NoteTotals,
    resolver: LinkResolver<NoteRef>,
  ): Promise<void> {
    const { taskNotes, getSettings } = this.deps;
    const noteKey = resolver.canonicalLinkForFile(file);
    const content = needsLiveRead(aggregated, noteKey) ? await taskNotes.readContent(file) : null;

    const settings = getSettings();
    const changes = derivedPropertyChangesFor(content, settings, aggregated, noteKey);
    if (changes !== null) {
      await writeFrontmatterUpdates(taskNotes, settings, file, changes.updates, changes.removeKeys);
    }
  }

  private aggregateNotes(entries: TimeLogEntry[], resolver: LinkResolver<NoteRef>): NoteTotals {
    return aggregateNotesByResolver(entries, resolver, this.deps.getSettings().dailyMinutesEnabled);
  }
}
