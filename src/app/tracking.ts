import { aggregateNotesByResolver, dailyMinutesOf, hoursOf } from '../core/aggregate';
import { formatDate, formatDateTime } from '../core/duration';
import { applyCloseUpdates, applyStartUpdates, completionUpdatesFor } from '../core/frontmatter';
import { isLinkToFile, LinkResolver, resolvesToFile } from '../core/link-resolver';
import {
  closeNewestOpenRow,
  closeOpenRowAt,
  entriesOf,
  findNewestOpenEntryIndex,
  findOpenRowIndexWhere,
  hasOpenEntryWhere,
  LogRow,
  NormalizedLog,
  planStartTracking,
  serializeLogRows,
  TimeLogEntry,
} from '../core/log';
import type { TimeTrackerSettings } from '../core/settings';
import { isWithinTargetFolder, normalizeTargetFolder } from '../core/target-folder';
import type { TrackedOperationKind } from '../core/undo';
import {
  FrontmatterSnapshotPair,
  mutateFrontmatter,
  writeFrontmatterUpdates,
} from './frontmatter-mutation';
import type { History } from './history';
import { writeLogRows } from './log-write';
import type { LogStore, NoteRef, NoteResolverFactory, Notifier, TaskNoteStore } from './ports';
import type { Recalculation } from './recalculation';

export interface TrackingDeps {
  logStore: LogStore;
  taskNotes: TaskNoteStore;
  resolvers: NoteResolverFactory;
  notifier: Notifier;
  /** 失敗からの復旧の全再計算と、未終了行の重複通知だけを使う。 */
  recalculation: Pick<Recalculation, 'recalculateAll' | 'warnIfMultipleOpenEntries'>;
  history: Pick<History, 'record'>;
  getSettings: () => TimeTrackerSettings;
  now: () => Date;
  /** 書き込んだログのエントリを、計測中セッションの表示へ反映する。 */
  onEntriesChanged: (entries: TimeLogEntry[]) => void;
}

/**
 * 計測の開始・停止・タスクの完了を行うユースケース。
 * 明細ログが唯一の正本なので、frontmatter（派生値）より先にログを確定する。
 * 呼び出し元は OperationRunner の中で呼び、他のログ操作と直列に実行する。
 * 対象ノートの決定（アクティブファイルの取得・Markdown かどうかの確認）は呼び出し元の責務。
 */
export class Tracking {
  constructor(private readonly deps: TrackingDeps) {}

  /** file の計測を開始する。別のノートを計測中なら、その行を自動切替で閉じてから切り替える。 */
  async start(file: NoteRef): Promise<void> {
    const { logStore, taskNotes, resolvers, notifier } = this.deps;
    const folder = normalizeTargetFolder(this.deps.getSettings().targetFolder);
    if (!isWithinTargetFolder(file.path, folder)) {
      notifier.notify(`${folder} 配下のノートでのみ計測を開始できます`);
      return;
    }

    const { ref: logFile, rows } = await logStore.read();
    const resolver = resolvers.create(logFile);
    const now = this.deps.now();
    const start = formatDateTime(now);
    const noteLink = resolver.canonicalLinkForFile(file);
    const logBefore = serializeLogRows(rows);

    const plan = planStartTracking(rows, start, noteLink, (entry) =>
      isLinkToFile(resolver, entry.noteLink, file),
    );
    if (plan.kind === 'noop') return;

    const pairs: FrontmatterSnapshotPair[] = [];
    const planEntries = entriesOf(plan.rows);

    // 明細ログが唯一の正本なので、派生値である frontmatter より先に確定する。
    await writeLogRows(this.deps, logFile, plan.rows);

    try {
      if (plan.kind === 'switched') {
        const previousFile = resolver.resolveFile(plan.previous.noteLink);
        if (previousFile) {
          pairs.push(await this.settleNoteAfterClose(previousFile, planEntries, resolver));
        }
      }

      // metadataCache に頼らず、書き換え対象そのものを見て初回の着手日を設定する。
      const settings = this.deps.getSettings();
      pairs.push(
        await mutateFrontmatter(taskNotes, settings, file, (frontmatter) =>
          applyStartUpdates(frontmatter, settings, formatDate(now)),
        ),
      );
    } catch (error) {
      await this.recoverFromFrontmatterFailure(error, planEntries);
    }

    this.deps.onEntriesChanged(planEntries);
    this.recordOperation('start', logBefore, plan.rows, pairs);
  }

  /** 計測中のノート（未終了行のうち開始時刻が最も新しいもの）を停止する。 */
  async stop(): Promise<void> {
    const { logStore, resolvers, notifier } = this.deps;
    const { ref: logFile, rows } = await logStore.read();
    const resolver = resolvers.create(logFile);
    const entries = entriesOf(rows);
    const openIndex = findNewestOpenEntryIndex(entries);
    if (openIndex === -1) {
      notifier.notify('計測中のノートはありません');
      return;
    }
    const target = entries[openIndex];
    const logBefore = serializeLogRows(rows);
    const closedRows = closeNewestOpenRow(rows, formatDateTime(this.deps.now()), false);
    await writeLogRows(this.deps, logFile, closedRows);
    const closedEntries = entriesOf(closedRows);

    const pairs: FrontmatterSnapshotPair[] = [];
    const noteFile = resolver.resolveFile(target.noteLink);
    try {
      if (noteFile) {
        pairs.push(await this.settleNoteAfterClose(noteFile, closedEntries, resolver));
      }
    } catch (error) {
      await this.recoverFromFrontmatterFailure(error, closedEntries);
    }
    this.deps.onEntriesChanged(closedEntries);
    this.recordOperation('stop', logBefore, closedRows, pairs);
  }

  /**
   * file を完了にする。file 自身の未終了行があれば先に閉じる。
   * 他のノートの未終了行には触れず、ログ最上部の行とは限らない。
   */
  async complete(file: NoteRef): Promise<void> {
    const { logStore, taskNotes, resolvers } = this.deps;
    const { ref: logFile, rows } = await logStore.read();
    const resolver = resolvers.create(logFile);
    const now = this.deps.now();
    const logBefore = serializeLogRows(rows);

    let workingRows = rows;
    const openRowIndex = findOpenRowIndexWhere(rows, (entry) =>
      resolvesToFile(resolver, entry.noteLink, file),
    );
    if (openRowIndex !== -1) {
      workingRows = closeOpenRowAt(workingRows, openRowIndex, formatDateTime(now), false);
      await writeLogRows(this.deps, logFile, workingRows);
    }
    const workingEntries = entriesOf(workingRows);

    const settings = this.deps.getSettings();
    const aggregated = aggregateNotesByResolver(
      workingEntries,
      resolver,
      settings.dailyMinutesEnabled,
    );
    const noteKey = resolver.canonicalLinkForFile(file);
    const updates = completionUpdatesFor(
      settings,
      formatDate(now),
      hoursOf(aggregated, noteKey),
      dailyMinutesOf(aggregated, noteKey),
    );

    const pairs: FrontmatterSnapshotPair[] = [];
    try {
      pairs.push(await writeFrontmatterUpdates(taskNotes, settings, file, updates));
    } catch (error) {
      await this.recoverFromFrontmatterFailure(error, workingEntries);
    }

    this.deps.onEntriesChanged(workingEntries);
    this.recordOperation('completion', logBefore, workingRows, pairs);
  }

  /** 終了後も同じノートの未終了行が残る異常系では着手中の値を保ち、そうでなければ保留の値へ移す。 */
  private settleNoteAfterClose(
    file: NoteRef,
    entries: TimeLogEntry[],
    resolver: LinkResolver<NoteRef>,
  ): Promise<FrontmatterSnapshotPair> {
    const settings = this.deps.getSettings();
    const aggregated = aggregateNotesByResolver(entries, resolver, settings.dailyMinutesEnabled);
    const noteKey = resolver.canonicalLinkForFile(file);
    const hours = hoursOf(aggregated, noteKey) ?? 0;
    const daily = dailyMinutesOf(aggregated, noteKey);
    const stillOpen = hasOpenEntryWhere(entries, (entry) =>
      resolvesToFile(resolver, entry.noteLink, file),
    );
    return mutateFrontmatter(this.deps.taskNotes, settings, file, (frontmatter) =>
      applyCloseUpdates(frontmatter, settings, hours, daily, stillOpen),
    );
  }

  /**
   * ログ確定後の frontmatter 更新（settleNoteAfterClose 等）が失敗した場合の復旧。
   * ログ（正本）は既に書き込み済みで自分の書き込みとして記録済みのため、監視側の自己修復は働かない。
   * 計測中セッションの表示をログに合わせて更新し、実績を再計算してから元の例外を再送出して
   * 呼び出し元の失敗通知へ委ねる。status・start_date・completion_date は
   * recalculateAll の対象外のままで、これは既存のフォールバックUndo経路と同じ既知の制約。
   *
   * recalculateAll はファイルを再読み込みして呼ぶ（preloaded を渡さない）。呼び出し元によっては
   * 直前に writeLogRows を呼んでいない場合があり（例: complete が未終了行を持たないとき）、
   * その場合に渡せる rows はファイルの実際の内容と一致しないため。エラー復旧経路なので
   * 再読み込み1回のコストは許容する。
   */
  private async recoverFromFrontmatterFailure(
    error: unknown,
    entries: TimeLogEntry[],
  ): Promise<never> {
    console.error('Time tracker: frontmatter update failed after the log was committed', error);
    this.deps.onEntriesChanged(entries);
    try {
      await this.deps.recalculation.recalculateAll();
    } catch (recalcError) {
      console.error(
        'Time tracker: recalculation after frontmatter failure also failed',
        recalcError,
      );
    }
    throw error;
  }

  /** 操作を履歴へ記録する。pairs は影響を受けたノートの書き換え前後のスナップショット。 */
  private recordOperation(
    kind: TrackedOperationKind,
    logBefore: NormalizedLog,
    rowsAfter: LogRow[],
    pairs: FrontmatterSnapshotPair[],
  ): void {
    this.deps.history.record({
      kind,
      logBefore,
      logAfter: serializeLogRows(rowsAfter),
      beforeFrontmatters: pairs.map((pair) => pair.before),
      afterFrontmatters: pairs.map((pair) => pair.after),
    });
  }
}
