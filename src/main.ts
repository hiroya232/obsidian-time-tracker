import { Notice, Plugin, TFile } from 'obsidian';
import {
  closeLastOpenRow,
  closeOpenRowAt,
  countOpenEntries,
  findLastOpenEntryIndex,
  LogRow,
  planStartTracking,
  parseLogRows,
  serializeLogRows,
  serializeTimeLog,
  TimeLogEntry,
  undoLastAction,
} from './log';
import { aggregateByNote } from './aggregate';
import { formatDate, formatDateTime, formatElapsed, parseDateTime } from './duration';
import { DEFAULT_SETTINGS, TimeTrackerSettings, TimeTrackerSettingTab } from './settings';
import { pausedStatusFor, STATUS_COMPLETED, STATUS_IN_PROGRESS } from './status';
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
  TrackedOperationKind,
  UndoFrontmatterSnapshot,
  UndoHistory,
} from './undo';
import { isWithinTargetFolder, normalizeTargetFolder } from './target-folder';

const DEBOUNCE_MS = 4000;

interface ActiveSession {
  start: string;
  noteLink: string;
}

/** processFrontMatter 1回分の、書き換え前後のスナップショット対。 */
interface FrontmatterSnapshotPair {
  before: UndoFrontmatterSnapshot;
  after: UndoFrontmatterSnapshot;
}

export default class TimeTrackerPlugin extends Plugin {
  settings!: TimeTrackerSettings;
  private statusBarItem!: HTMLElement;
  private activeSession: ActiveSession | null = null;
  private hasWarnedOverdue = false;
  private debounceTimeoutId: number | null = null;
  /** start/stop/complete/undo/redo/recalculate はログの読み取り→書き込みを行うため、直列化しないと競合状態で片方の書き込みが失われる。 */
  private queue: Promise<unknown> = Promise.resolve();
  /** 直前の取り消しをやり直す（redo）用の履歴。 */
  private undoHistory: UndoHistory = createUndoHistory();
  /** 開始・停止・完了の各操作を、直前のセッションを取り消す（undo）用にLIFOで積んだスタック。 */
  private operationHistory: OperationHistory = createOperationHistory();

  async onload(): Promise<void> {
    await this.loadSettings();

    this.statusBarItem = this.addStatusBarItem();
    this.statusBarItem.addClass('time-tracker-status-bar-item');
    this.registerDomEvent(this.statusBarItem, 'click', () => {
      void this.enqueue(() => this.stopTracking());
    });

    this.addRibbonIcon('timer', '計測の開始/停止を切り替え', () => {
      // 判定自体をキュー内で行う。キュー外で判定すると連打時に直前の操作の完了を待たずに
      // 両方が activeSession === null を見てしまい、開始が二重に積まれる。
      void this.enqueue(() =>
        this.activeSession ? this.stopTracking() : this.startTrackingActiveFile(),
      );
    });

    this.addCommand({
      id: 'start-tracking',
      name: '計測を開始',
      callback: () => void this.enqueue(() => this.startTrackingActiveFile()),
    });
    this.addCommand({
      id: 'stop-tracking',
      name: '計測を停止',
      callback: () => void this.enqueue(() => this.stopTracking()),
    });
    this.addCommand({
      id: 'complete-task',
      name: 'タスクを完了',
      callback: () => void this.enqueue(() => this.completeTask()),
    });
    this.addCommand({
      id: 'undo-last-session',
      name: '直前のセッションを取り消す',
      callback: () => void this.enqueue(() => this.undoLastSessionCommand()),
    });
    this.addCommand({
      id: 'redo-last-undo',
      name: '直前の取り消しをやり直す',
      callback: () => void this.enqueue(() => this.redoLastUndoCommand()),
    });
    this.addCommand({
      id: 'recalculate-totals',
      name: '累計を再計算',
      callback: () => void this.enqueue(() => this.recalculateAll()),
    });

    this.addSettingTab(new TimeTrackerSettingTab(this.app, this));

    this.registerEvent(
      this.app.vault.on('modify', (file) => {
        if (file.path === this.settings.logFilePath) {
          this.scheduleDebouncedRecalc();
        }
      }),
    );

    this.registerInterval(window.setInterval(() => this.tick(), 1000));

    const { rows } = await this.readLog();
    this.refreshActiveSession(this.entriesOf(rows));
  }

  onunload(): void {
    if (this.debounceTimeoutId !== null) {
      window.clearTimeout(this.debounceTimeoutId);
      this.debounceTimeoutId = null;
    }
    this.undoHistory = createUndoHistory();
    this.operationHistory = createOperationHistory();
  }

  private async loadSettings(): Promise<void> {
    const loaded = (await this.loadData()) as Partial<TimeTrackerSettings> | null;
    this.settings = Object.assign({}, DEFAULT_SETTINGS, loaded);
  }

  async saveSettings(): Promise<void> {
    await this.saveData(this.settings);
  }

  /** 設定タブでログファイルのパスを変更した直後に、新しいログの内容へ累計と計測状態を追随させる。 */
  async refreshFromLogFile(): Promise<void> {
    await this.enqueue(() => this.recalculateAll());
  }

  invalidateUndoSnapshot(): void {
    this.undoHistory = createUndoHistory();
    this.operationHistory = createOperationHistory();
  }

  private enqueue<T>(operation: () => Promise<T>): Promise<T> {
    const result = this.queue.then(operation, operation);
    this.queue = result.then(
      () => undefined,
      () => undefined,
    );
    return result;
  }

  // --- ログの読み書き ---

  private async getLogFile(): Promise<TFile> {
    const path = this.settings.logFilePath;
    const existing = this.app.vault.getAbstractFileByPath(path);
    if (existing instanceof TFile) return existing;
    return this.app.vault.create(path, serializeTimeLog([]));
  }

  private async readLog(): Promise<{ file: TFile; rows: LogRow[] }> {
    const file = await this.getLogFile();
    const content = await this.app.vault.read(file);
    return { file, rows: parseLogRows(content) };
  }

  private async writeLog(file: TFile, rows: LogRow[]): Promise<void> {
    await this.app.vault.modify(file, serializeLogRows(rows));
  }

  private entriesOf(rows: LogRow[]): TimeLogEntry[] {
    return rows.flatMap((row) => (row.type === 'entry' ? [row.entry] : []));
  }

  private resolveNoteFile(noteLink: string, logFile: TFile): TFile | null {
    const dest = this.app.metadataCache.getFirstLinkpathDest(noteLink, logFile.path);
    return dest instanceof TFile ? dest : null;
  }

  /** 同名ノートが複数フォルダに存在する場合はフルパスへ自動的にフォールバックする（Obsidian標準の解決規則）。 */
  private noteLinkFor(file: TFile, sourcePath: string): string {
    return this.app.metadataCache.fileToLinktext(file, sourcePath, true);
  }

  private isSameNoteAs(entry: TimeLogEntry, file: TFile, logFile: TFile): boolean {
    const resolved = this.resolveNoteFile(entry.noteLink, logFile);
    if (resolved !== null) return resolved.path === file.path;
    return entry.noteLink === this.noteLinkFor(file, logFile.path);
  }

  /** 同一ノートへの異なるリンク表記（例: `[[Task]]` と `[[Task.md]]`）を解決先ファイル基準の表記へ統一する。解決できないリンクはそのまま扱う。 */
  private canonicalizeEntries(entries: TimeLogEntry[], logFile: TFile): TimeLogEntry[] {
    return entries.map((entry) => {
      const file = this.resolveNoteFile(entry.noteLink, logFile);
      return file ? { ...entry, noteLink: this.noteLinkFor(file, logFile.path) } : entry;
    });
  }

  private hoursForFile(file: TFile, entries: TimeLogEntry[], logFile: TFile): number {
    return this.lookupHoursForFile(file, entries, logFile) ?? 0;
  }

  /** ログに1件も記録がないノートは null を返す（実績を新規付与しないため 0 と区別する）。 */
  private lookupHoursForFile(file: TFile, entries: TimeLogEntry[], logFile: TFile): number | null {
    const totals = aggregateByNote(this.canonicalizeEntries(entries, logFile));
    return totals.get(this.noteLinkFor(file, logFile.path)) ?? null;
  }

  /** 指定ノートに対応する未終了行がまだ残っているかを調べる。多重開始などの異常系で他の未終了行が残っている間は、そのノートを依然計測中とみなし保留にしない判定に使う。 */
  private hasOpenEntryForFile(entries: TimeLogEntry[], file: TFile, logFile: TFile): boolean {
    return entries.some(
      (entry) =>
        entry.end === null && this.resolveNoteFile(entry.noteLink, logFile)?.path === file.path,
    );
  }

  private snapshotFrontmatter(
    notePath: string,
    frontmatter: Record<string, unknown>,
  ): UndoFrontmatterSnapshot {
    return {
      notePath,
      status: frontmatter[this.settings.statusProperty],
      startDate: frontmatter[this.settings.startDateProperty],
      completeDate: frontmatter[this.settings.completeDateProperty],
      actualHours: frontmatter[this.settings.actualHoursProperty],
    };
  }

  /** frontmatter を書き換え、書き換え前後のスナップショットを返す（取り消し・やり直し用）。 */
  private async applyFrontmatterUpdates(
    file: TFile,
    updates: Record<string, unknown>,
    removeKeys: string[] = [],
  ): Promise<FrontmatterSnapshotPair> {
    let before!: UndoFrontmatterSnapshot;
    let after!: UndoFrontmatterSnapshot;
    await this.app.fileManager.processFrontMatter(file, (frontmatter: Record<string, unknown>) => {
      before = this.snapshotFrontmatter(file.path, frontmatter);
      for (const [key, value] of Object.entries(updates)) {
        // ステータスプロパティがリスト型（配列）の場合、文字列定数を書く箇所でも要素数1の配列という形を保つ。
        // undo/redoの復元のように既にスナップショットの形（配列を含む）で渡された値はそのまま書く。
        if (
          key === this.settings.statusProperty &&
          Array.isArray(frontmatter[key]) &&
          typeof value === typeof ''
        ) {
          frontmatter[key] = [value];
        } else {
          frontmatter[key] = value;
        }
      }
      for (const key of removeKeys) {
        delete frontmatter[key];
      }
      after = this.snapshotFrontmatter(file.path, frontmatter);
    });
    return { before, after };
  }

  /**
   * 停止したノートの frontmatter を更新する。実績は常に、ステータスは着手中だったときだけ保留にする。
   * ステータスの判定は processFrontMatter のコールバック内で行う。metadataCache は書き込み直後の
   * 反映に遅延があり、直前の開始・完了操作の値を読み落として誤判定する可能性があるため。
   */
  private async applyStopFrontmatterUpdates(
    file: TFile,
    hours: number,
  ): Promise<FrontmatterSnapshotPair> {
    let before!: UndoFrontmatterSnapshot;
    let after!: UndoFrontmatterSnapshot;
    await this.app.fileManager.processFrontMatter(file, (frontmatter: Record<string, unknown>) => {
      before = this.snapshotFrontmatter(file.path, frontmatter);
      frontmatter[this.settings.actualHoursProperty] = hours;
      const currentStatus = frontmatter[this.settings.statusProperty];
      const paused = pausedStatusFor(currentStatus);
      if (paused !== null) {
        // ステータスプロパティがリスト型の場合、要素数1の配列という形を保ったまま書き戻す。
        frontmatter[this.settings.statusProperty] = Array.isArray(currentStatus)
          ? [paused]
          : paused;
      }
      after = this.snapshotFrontmatter(file.path, frontmatter);
    });
    return { before, after };
  }

  /**
   * 実績プロパティをログから再計算した値へ同期する。ログに記録が無い場合（null）は、
   * 既存の値を持っていないノートに新規で 0 を生やさない。既に値を持つノートは 0 に巻き戻す。
   */
  private async syncActualHours(
    file: TFile,
    entries: TimeLogEntry[],
    logFile: TFile,
  ): Promise<void> {
    const hours = this.lookupHoursForFile(file, entries, logFile);
    if (hours !== null) {
      await this.applyFrontmatterUpdates(file, { [this.settings.actualHoursProperty]: hours });
      return;
    }
    const hasValue =
      this.app.metadataCache.getFileCache(file)?.frontmatter?.[
        this.settings.actualHoursProperty
      ] !== undefined;
    if (hasValue) {
      await this.applyFrontmatterUpdates(file, { [this.settings.actualHoursProperty]: 0 });
    }
  }

  /** 開始・停止・完了の操作を操作スタックへ積み、redo履歴を無効化する（以降のログ変更と整合しなくなるため）。 */
  private recordTrackedOperation(
    kind: TrackedOperationKind,
    logBefore: string,
    logAfter: string,
    beforeFrontmatters: UndoFrontmatterSnapshot[],
    afterFrontmatters: UndoFrontmatterSnapshot[],
  ): void {
    this.operationHistory = recordOperation(this.operationHistory, {
      kind,
      logBefore,
      logAfter,
      beforeFrontmatters,
      afterFrontmatters,
      recordedAt: Date.now(),
    });
    this.undoHistory = createUndoHistory();
  }

  // --- コマンド: 計測を開始 ---

  private async startTrackingActiveFile(): Promise<void> {
    const file = this.app.workspace.getActiveFile();
    if (!file) {
      new Notice('アクティブなノートがありません');
      return;
    }
    if (file.extension !== 'md') {
      new Notice('Markdownノートでのみ計測できます');
      return;
    }
    const folder = normalizeTargetFolder(this.settings.targetFolder);
    if (!isWithinTargetFolder(file.path, folder)) {
      new Notice(`${folder} 配下のノートでのみ計測を開始できます`);
      return;
    }
    await this.startTracking(file);
  }

  private async startTracking(file: TFile): Promise<void> {
    const { file: logFile, rows } = await this.readLog();
    const now = new Date();
    const start = formatDateTime(now);
    const noteLink = this.noteLinkFor(file, logFile.path);
    const logBefore = serializeLogRows(rows);

    const plan = planStartTracking(rows, start, noteLink, (entry) =>
      this.isSameNoteAs(entry, file, logFile),
    );
    if (plan.kind === 'noop') return;

    const beforeFrontmatters: UndoFrontmatterSnapshot[] = [];
    const afterFrontmatters: UndoFrontmatterSnapshot[] = [];

    if (plan.kind === 'switched') {
      const previousFile = this.resolveNoteFile(plan.previous.noteLink, logFile);
      if (previousFile) {
        const planEntries = this.entriesOf(plan.rows);
        const hours = this.hoursForFile(previousFile, planEntries, logFile);
        const pair = this.hasOpenEntryForFile(planEntries, previousFile, logFile)
          ? await this.applyFrontmatterUpdates(previousFile, {
              [this.settings.actualHoursProperty]: hours,
            })
          : await this.applyStopFrontmatterUpdates(previousFile, hours);
        beforeFrontmatters.push(pair.before);
        afterFrontmatters.push(pair.after);
      }
    }

    await this.writeLog(logFile, plan.rows);

    const hasStartDate = Boolean(
      this.app.metadataCache.getFileCache(file)?.frontmatter?.[this.settings.startDateProperty],
    );
    const updates: Record<string, unknown> = { [this.settings.statusProperty]: STATUS_IN_PROGRESS };
    if (!hasStartDate) {
      updates[this.settings.startDateProperty] = formatDate(now);
    }
    const targetPair = await this.applyFrontmatterUpdates(file, updates, [
      this.settings.completeDateProperty,
    ]);
    beforeFrontmatters.push(targetPair.before);
    afterFrontmatters.push(targetPair.after);

    this.refreshActiveSession(this.entriesOf(plan.rows));
    this.recordTrackedOperation(
      'start',
      logBefore,
      serializeLogRows(plan.rows),
      beforeFrontmatters,
      afterFrontmatters,
    );
  }

  // --- コマンド: 計測を停止 ---

  private async stopTracking(): Promise<void> {
    const { file: logFile, rows } = await this.readLog();
    const entries = this.entriesOf(rows);
    const openIndex = findLastOpenEntryIndex(entries);
    if (openIndex === -1) {
      new Notice('計測中のノートはありません');
      return;
    }
    const target = entries[openIndex];
    const logBefore = serializeLogRows(rows);
    const closedRows = closeLastOpenRow(rows, formatDateTime(new Date()), false);
    await this.writeLog(logFile, closedRows);
    const closedEntries = this.entriesOf(closedRows);

    const beforeFrontmatters: UndoFrontmatterSnapshot[] = [];
    const afterFrontmatters: UndoFrontmatterSnapshot[] = [];
    const noteFile = this.resolveNoteFile(target.noteLink, logFile);
    if (noteFile) {
      const hours = this.hoursForFile(noteFile, closedEntries, logFile);
      // 同一ノートの別の未終了行がまだ残っている場合、そのノートは依然計測中とみなし保留にしない。
      const pair = this.hasOpenEntryForFile(closedEntries, noteFile, logFile)
        ? await this.applyFrontmatterUpdates(noteFile, {
            [this.settings.actualHoursProperty]: hours,
          })
        : await this.applyStopFrontmatterUpdates(noteFile, hours);
      beforeFrontmatters.push(pair.before);
      afterFrontmatters.push(pair.after);
    }
    this.refreshActiveSession(closedEntries);
    this.recordTrackedOperation(
      'stop',
      logBefore,
      serializeLogRows(closedRows),
      beforeFrontmatters,
      afterFrontmatters,
    );
  }

  // --- コマンド: タスクを完了 ---

  /** アクティブノートに対応する未終了行を探す。ログ最下部に限らず、ノート自身の未終了行を対象にする。 */
  private findOpenRowIndexForFile(rows: LogRow[], file: TFile, logFile: TFile): number {
    for (let i = rows.length - 1; i >= 0; i--) {
      const row = rows[i];
      if (row.type !== 'entry' || row.entry.end !== null) continue;
      const openFile = this.resolveNoteFile(row.entry.noteLink, logFile);
      if (openFile !== null && openFile.path === file.path) return i;
    }
    return -1;
  }

  private async completeTask(): Promise<void> {
    const file = this.app.workspace.getActiveFile();
    if (!file) {
      new Notice('アクティブなノートがありません');
      return;
    }
    if (file.extension !== 'md') {
      new Notice('Markdownノートでのみ完了できます');
      return;
    }

    const { file: logFile, rows } = await this.readLog();
    const now = new Date();
    const logBefore = serializeLogRows(rows);

    let workingRows = rows;
    const openRowIndex = this.findOpenRowIndexForFile(rows, file, logFile);
    if (openRowIndex !== -1) {
      workingRows = closeOpenRowAt(workingRows, openRowIndex, formatDateTime(now), false);
      await this.writeLog(logFile, workingRows);
    }
    const workingEntries = this.entriesOf(workingRows);

    const updates: Record<string, unknown> = {
      [this.settings.statusProperty]: STATUS_COMPLETED,
      [this.settings.completeDateProperty]: formatDate(now),
    };
    const hours = this.lookupHoursForFile(file, workingEntries, logFile);
    if (hours !== null) {
      updates[this.settings.actualHoursProperty] = hours;
    }
    const { before, after } = await this.applyFrontmatterUpdates(file, updates);

    this.refreshActiveSession(workingEntries);
    this.recordTrackedOperation(
      'completion',
      logBefore,
      serializeLogRows(workingRows),
      [before],
      [after],
    );
  }

  // --- コマンド: 直前のセッションを取り消す ---

  private undoNoticeFor(operation: TrackedOperation, primaryFile: TFile | null): string {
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

  /** 操作スタックのエントリを1件、frontmatterごと完全に取り消す。 */
  private async undoTrackedOperation(logFile: TFile, operation: TrackedOperation): Promise<void> {
    const restoredRows = parseLogRows(operation.logBefore);
    await this.writeLog(logFile, restoredRows);
    const restoredEntries = this.entriesOf(restoredRows);

    let primaryFile: TFile | null = null;
    for (const snapshot of operation.beforeFrontmatters) {
      const noteFile = this.app.vault.getAbstractFileByPath(snapshot.notePath);
      if (!(noteFile instanceof TFile)) continue;
      primaryFile = noteFile;
      const { updates, removeKeys } = frontmatterUpdatesForSnapshot(snapshot, {
        status: this.settings.statusProperty,
        startDate: this.settings.startDateProperty,
        completeDate: this.settings.completeDateProperty,
      });
      await this.applyFrontmatterUpdates(noteFile, updates, removeKeys);
      await this.syncActualHours(noteFile, restoredEntries, logFile);
    }

    this.undoHistory = recordUndo(
      this.undoHistory,
      operation.logAfter,
      operation.logAfter,
      operation.logBefore,
      operation.afterFrontmatters,
      Date.now(),
      operation,
    );

    this.refreshActiveSession(restoredEntries);
    new Notice(this.undoNoticeFor(operation, primaryFile));
  }

  /**
   * 操作スタックに対応するエントリが無い場合のフォールバック。ログの巻き戻しと実績の再計算のみ行い、
   * status・start_date・completion_date は推測で書き換えない（2.6 既知の制約）。
   */
  private async undoWithoutSnapshot(
    logFile: TFile,
    rows: LogRow[],
    currentLog: string,
  ): Promise<void> {
    const result = undoLastAction(rows);
    if (result.kind === 'none') {
      new Notice('取り消す操作がありません');
      return;
    }
    const logAfter = serializeLogRows(result.rows);
    await this.writeLog(logFile, result.rows);
    const newEntries = this.entriesOf(result.rows);

    const suffix = '（記録が無いため status・start_date・completion_date は変更していません）';
    if (result.kind === 'reopened') {
      const noteFile = this.resolveNoteFile(result.entry.noteLink, logFile);
      if (noteFile) {
        await this.syncActualHours(noteFile, newEntries, logFile);
      }
      new Notice(`「${result.entry.noteLink}」の終了を取り消し、計測を再開しました${suffix}`);
    } else {
      const removedFile = this.resolveNoteFile(result.entry.noteLink, logFile);
      if (removedFile) {
        await this.syncActualHours(removedFile, newEntries, logFile);
      }

      if (result.reopened) {
        const reopenedFile = this.resolveNoteFile(result.reopened.noteLink, logFile);
        if (reopenedFile && reopenedFile.path !== removedFile?.path) {
          await this.syncActualHours(reopenedFile, newEntries, logFile);
        }
      }

      new Notice(`「${result.entry.noteLink}」の開始を取り消しました${suffix}`);
    }
    this.refreshActiveSession(newEntries);

    this.undoHistory = recordUndo(
      this.undoHistory,
      currentLog,
      currentLog,
      logAfter,
      [],
      Date.now(),
    );
  }

  private async undoLastSessionCommand(): Promise<void> {
    const { file: logFile, rows } = await this.readLog();
    const currentLog = serializeLogRows(rows);
    const now = Date.now();

    const opResult = takeOperation(this.operationHistory, currentLog, now);
    this.operationHistory = opResult.history;

    if (opResult.kind === 'ready') {
      await this.undoTrackedOperation(logFile, opResult.operation);
      return;
    }

    await this.undoWithoutSnapshot(logFile, rows, currentLog);
  }

  // --- コマンド: 直前の取り消しをやり直す ---

  private async redoLastUndoCommand(): Promise<void> {
    const now = Date.now();
    const prunedHistory = pruneUndoHistory(this.undoHistory, now);
    this.undoHistory = prunedHistory;
    if (prunedHistory.entries.length === 0) {
      new Notice('やり直せる操作がありません');
      return;
    }

    const abstractFile = this.app.vault.getAbstractFileByPath(this.settings.logFilePath);
    if (!(abstractFile instanceof TFile)) {
      this.undoHistory = createUndoHistory();
      new Notice('ログが変更されているため、やり直せません');
      return;
    }

    const currentLog = await this.app.vault.read(abstractFile);
    const result = takeRedo(prunedHistory, currentLog, now);
    if (result.kind === 'none') {
      this.undoHistory = result.history;
      new Notice('やり直せる操作がありません');
      return;
    }
    if (result.kind === 'mismatch') {
      this.undoHistory = result.history;
      new Notice('ログが変更されているため、やり直せません');
      return;
    }

    await this.app.vault.modify(abstractFile, result.entry.logBefore);
    await this.recalculateAll();

    for (const snapshot of result.entry.frontmatters) {
      const noteFile = this.app.vault.getAbstractFileByPath(snapshot.notePath);
      if (!(noteFile instanceof TFile)) continue;
      const { updates, removeKeys } = frontmatterUpdatesForSnapshot(snapshot, {
        status: this.settings.statusProperty,
        startDate: this.settings.startDateProperty,
        completeDate: this.settings.completeDateProperty,
      });
      await this.applyFrontmatterUpdates(noteFile, updates, removeKeys);
    }

    if (result.entry.operation) {
      // 積み直した操作は「たった今記録された」ものとして扱い、24時間の有効期限を仕切り直す。
      this.operationHistory = recordOperation(this.operationHistory, {
        ...result.entry.operation,
        recordedAt: now,
      });
    }
    this.undoHistory = result.history;
    new Notice('取り消しをやり直しました');
  }

  // --- コマンド: 累計を再計算 ---

  private async recalculateAll(): Promise<void> {
    const { file: logFile, rows } = await this.readLog();
    const entries = this.entriesOf(rows);
    const totals = aggregateByNote(this.canonicalizeEntries(entries, logFile));

    const currentNotePaths = new Set<string>();
    for (const [noteLink, hours] of totals) {
      const noteFile = this.resolveNoteFile(noteLink, logFile);
      if (!noteFile) continue;
      currentNotePaths.add(noteFile.path);
      const current = this.app.metadataCache.getFileCache(noteFile)?.frontmatter?.[
        this.settings.actualHoursProperty
      ] as number | undefined;
      if (current === hours) continue;
      await this.applyFrontmatterUpdates(noteFile, { [this.settings.actualHoursProperty]: hours });
    }

    // ログから行が消えたノート（手修正で削除された等）は 実績 を 0 に巻き戻す。
    // data.json は端末間の同期タイミングが不安定なため（requirements.md 5）、キャッシュに頼らずボルト全体のfrontmatterキャッシュを確認する。
    // この走査は意図的に vault 全体であり targetFolder とは独立（対象フォルダ外に紛れたノートの実績も巻き戻せるようにするため）。
    for (const file of this.app.vault.getMarkdownFiles()) {
      if (currentNotePaths.has(file.path)) continue;
      const current = this.app.metadataCache.getFileCache(file)?.frontmatter?.[
        this.settings.actualHoursProperty
      ] as number | undefined;
      if (current === undefined || current === 0) continue;
      await this.applyFrontmatterUpdates(file, { [this.settings.actualHoursProperty]: 0 });
    }

    if (countOpenEntries(entries) >= 2) {
      new Notice('⚠️ 未終了のセッションが複数あります。time-log.md を確認してください');
    }

    this.refreshActiveSession(entries);
  }

  // --- ログ監視のデバウンス ---

  private scheduleDebouncedRecalc(): void {
    if (this.debounceTimeoutId !== null) {
      window.clearTimeout(this.debounceTimeoutId);
    }
    this.debounceTimeoutId = window.setTimeout(() => {
      this.debounceTimeoutId = null;
      void this.enqueue(() => this.recalculateAll());
    }, DEBOUNCE_MS);
  }

  // --- ステータスバー ---

  private refreshActiveSession(entries: TimeLogEntry[]): void {
    const openIndex = findLastOpenEntryIndex(entries);
    if (openIndex === -1) {
      this.activeSession = null;
    } else {
      const entry = entries[openIndex];
      const isSameSession =
        this.activeSession?.start === entry.start &&
        this.activeSession?.noteLink === entry.noteLink;
      if (!isSameSession) {
        this.hasWarnedOverdue = false;
      }
      this.activeSession = { start: entry.start, noteLink: entry.noteLink };
    }
    this.tick();
  }

  private tick(): void {
    if (!this.statusBarItem) return;
    if (!this.activeSession) {
      this.statusBarItem.setText('');
      this.statusBarItem.removeClass('is-overdue');
      return;
    }

    const elapsedMs = Date.now() - parseDateTime(this.activeSession.start).getTime();
    this.statusBarItem.setText(`⏱ ${this.activeSession.noteLink} ${formatElapsed(elapsedMs)}`);

    const elapsedMinutes = elapsedMs / 60000;
    if (elapsedMinutes > this.settings.maxSessionMinutes) {
      this.statusBarItem.addClass('is-overdue');
      if (!this.hasWarnedOverdue) {
        this.hasWarnedOverdue = true;
        new Notice(
          `⏱ ${this.activeSession.noteLink} の計測が最大セッション長（${this.settings.maxSessionMinutes}分）を超えています`,
        );
      }
    } else {
      this.statusBarItem.removeClass('is-overdue');
    }
  }
}
