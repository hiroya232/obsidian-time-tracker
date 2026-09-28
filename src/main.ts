import { MarkdownView, Notice, Plugin, TFile, WorkspaceLeaf } from 'obsidian';
import {
  closeNewestOpenRow,
  closeOpenRowAt,
  countOpenEntries,
  findNewestOpenEntryIndex,
  LogRow,
  logRewriteFor,
  NormalizedLog,
  normalizeLog,
  planStartTracking,
  parseLogRows,
  serializeLogRows,
  serializeTimeLog,
  sortEntriesDescending,
  TimeLogEntry,
  undoLastAction,
} from './log';
import { aggregateByNote, aggregateByNoteAndDate } from './aggregate';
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
import { createLinkResolver, createVaultFileFallback, LinkResolver } from './link-resolver';
import {
  actualHoursUpdateFor,
  dailyMinutesUpdateFor,
  frontmatterListPropertyValueFor,
  frontmatterPropertyValueFor,
  RecalculateSummary,
  recalculateSummaryDetail,
} from './recalculate';
import {
  INITIAL_VIEW_MODE_PROGRESS,
  isSourceMode,
  LIVE_PREVIEW_MODE,
  matchesViewMode,
  nextViewModeStep,
  SOURCE_MODE,
  SourceModeLimits,
  SourceModeProgress,
  ViewMode,
  viewModeOf,
  viewModeStateFor,
} from './view-mode';

const DEBOUNCE_MS = 4000;

/**
 * 目標の表示モード（ログをソースモードへ寄せる強制、またはログから離れたタブを元へ戻す復元）が
 * 保たれているかを確認し直す間隔。Obsidian自身が leaf の表示モードを確定させる処理は非同期で、
 * 巨大なログの描画中はメインスレッドが詰まって実時間より遅れて進むため、固定の待ち時間ではなく
 * 「メインスレッドが空いた回数」として扱う（src/view-mode.ts 冒頭コメント）。
 */
const SOURCE_MODE_RETRY_INTERVAL_MS = 100;

/**
 * maxAttempts は諦めるまでの上限（約2.5秒ぶん）で、通常はここまで使わない。
 * stableTicks は確定とみなす連続一致回数（約0.5秒）。人が手動でモードを切り替えるより
 * 十分短いため、確定後に利用者が別のモードへ切り替えても押し戻さない（docs/spec.md 2.5）。
 * 実機で足りないと分かった場合はこの2値だけを見直せばよい。強制・復元の両方で共用する。
 */
const SOURCE_MODE_LIMITS: SourceModeLimits = { maxAttempts: 25, stableTicks: 5 };

interface ActiveSession {
  start: string;
  noteLink: string;
}

/** processFrontMatter 1回分の、書き換え前後のスナップショット対。 */
interface FrontmatterSnapshotPair {
  before: UndoFrontmatterSnapshot;
  after: UndoFrontmatterSnapshot;
}

type ActualHoursReconcileResult = 'updated' | 'unchanged' | 'failed';

/**
 * unload後、キュー内の処理が古いインスタンスのままvaultへ書き込むのを防ぐための目印。
 * ログ書き込み（writeLogContent）が disposed を検知した時点で投げ、async/await の通常の
 * 例外伝播に任せて呼び出し元の操作全体（続く frontmatter 更新を含む）を中断させる。
 * silent に戻り値だけ変えると、ログは書かれず frontmatter だけ書かれるといった不整合が
 * 残ってしまう（ログが唯一の正本、という AGENTS.md の方針に反する）。
 */
class PluginDisposedError extends Error {}

export default class TimeTrackerPlugin extends Plugin {
  settings!: TimeTrackerSettings;
  private statusBarItem!: HTMLElement;
  private activeSession: ActiveSession | null = null;
  private debounceTimeoutId: number | null = null;
  /** ログの表示モード強制・復元の再確認タイマー。unload時と、対象から外れた時点で破棄する。 */
  private viewModeTimeoutId: number | null = null;
  /** 再確認中の対象パス。null なら再確認は走っていない。file-open の多重発火での二重起動を防ぐ。 */
  private viewModeTargetPath: string | null = null;
  /** 再確認の目的。ログをソースモードへ寄せる(force)か、ログから離れたタブを元へ戻す(restore)か。 */
  private viewModeIntent: 'force' | 'restore' | null = null;
  /**
   * ログを開く直前、そのタブが表示していた表示モード。ログから離れた最初の1回だけ元へ戻す
   * ために持つ。leaf は「どのタブから離れたか」の照合に使う（別タブへ移った場合は復元しない）。
   */
  private viewModeBeforeLog: { leaf: WorkspaceLeaf; mode: ViewMode } | null = null;
  /**
   * 直前にアクティブだったファイルのパス。file-open のたびに更新し、同じパスへの「開く」
   * イベントは開き直しとして扱わない（docs/spec.md 2.5「確定後の非遡及」）。表示モードの手動
   * 切替が Obsidian 内部の file-open を再発火させても、対象ファイルが変わっていなければ確認
   * ウィンドウを開始しないことで、確定後に押し戻す事故を防ぐ（Obsidian 側の再発火の有無に
   * 実装を依存させないため）。
   */
  private lastActiveFilePath: string | null = null;
  /** start/stop/complete/undo/redo/recalculate はログの読み取り→書き込みを行うため、直列化しないと競合状態で片方の書き込みが失われる。 */
  private queue: Promise<unknown> = Promise.resolve();
  /** onunload() 後に、layout ready を待っていた初期化やキュー中の処理が古いインスタンスのまま走らないようにする目印。 */
  private disposed = false;
  /** 取り消した操作をやり直す（redo）用の履歴。 */
  private undoHistory: UndoHistory = createUndoHistory();
  /** 開始・停止・完了の各操作を、直前の操作を取り消す（undo）用にLIFOで積んだスタック。 */
  private operationHistory: OperationHistory = createOperationHistory();
  /**
   * プラグイン自身が最後に書き込んだログのパスと全文。ファイル監視による再計算を省けるかの判定に使う。
   * パスも一緒に持つのは、ログファイルのパス設定を変更した直後に、変更前のパス宛ての書き込みが
   * 遅れて完了した場合に備えるため。パスが違えば、内容がたまたま一致していても自分の書き込みとは
   * 見なさない（設定変更後の別ファイルへの書き込みが、この目印を巻き添えで汚染しないようにする）。
   */
  private lastWrittenLog: { path: string; content: NormalizedLog } | null = null;
  /**
   * invalidateLogFileWatch() で1つ進める世代カウンタ。ファイル監視の再計算は
   * デバウンス待機中・キュー待機中もこの世代を持ち回り、実行直前に現在の世代と一致するか確認する。
   * 一致しなければ、待機中にログファイルのパスが変わり、発火時点の this.settings.logFilePath が
   * もう元の modify イベントとは無関係なファイルを指し得る状態なので、その回の再計算
   * （ログ本体の書き戻しを含む）を中止する。
   */
  private settingsGeneration = 0;

  async onload(): Promise<void> {
    await this.loadSettings();

    this.statusBarItem = this.addStatusBarItem();
    this.statusBarItem.addClass('time-tracker-status-bar-item');
    this.registerDomEvent(this.statusBarItem, 'click', () => {
      this.runUserOperation(() => this.stopTracking());
    });

    this.addRibbonIcon('timer', '計測の開始/停止を切り替え', () => {
      // 判定自体をキュー内で行う。キュー外で判定すると連打時に直前の操作の完了を待たずに
      // 両方が activeSession === null を見てしまい、開始が二重に積まれる。
      this.runUserOperation(() =>
        this.activeSession ? this.stopTracking() : this.startTrackingActiveFile(),
      );
    });

    this.addCommand({
      id: 'start-tracking',
      name: '計測を開始',
      callback: () => this.runUserOperation(() => this.startTrackingActiveFile()),
    });
    this.addCommand({
      id: 'stop-tracking',
      name: '計測を停止',
      callback: () => this.runUserOperation(() => this.stopTracking()),
    });
    this.addCommand({
      id: 'complete-task',
      name: 'タスクを完了',
      callback: () => this.runUserOperation(() => this.completeTask()),
    });
    this.addCommand({
      id: 'undo-last-operation',
      name: 'Undo - 直前の操作を取り消す',
      callback: () => this.runUserOperation(() => this.undoLastOperationCommand()),
    });
    this.addCommand({
      id: 'redo-last-undo',
      name: 'Redo - 取り消した操作をやり直す',
      callback: () => this.runUserOperation(() => this.redoLastUndoCommand()),
    });
    this.addCommand({
      id: 'recalculate-totals',
      name: '累計を再計算',
      callback: () => this.runUserOperation(() => this.recalculateAll(undefined, true, true)),
    });
    this.addCommand({
      id: 'sort-log-descending',
      name: 'ログを新しい順に並べ替える',
      callback: () => this.runUserOperation(() => this.sortLogDescending()),
    });

    this.addSettingTab(new TimeTrackerSettingTab(this.app, this));

    this.registerEvent(
      this.app.vault.on('modify', (file) => {
        if (file.path === this.settings.logFilePath) {
          this.scheduleDebouncedRecalc(this.settingsGeneration);
        }
      }),
    );

    this.registerEvent(
      this.app.workspace.on('file-open', (file) => {
        this.handleFileOpen(file?.path);
      }),
    );

    this.registerInterval(window.setInterval(() => this.tick(), 1000));

    // vault起動直後はファイルインデックスが未確定で、getAbstractFileByPath が実在する
    // ログファイルを見つけられず vault.create が「File already exists」で失敗すること
    // がある（レース）。初期読み込みを直列化キュー（this.queue）の起点に据えることで、
    // layout ready 前に発火したコマンドもこれの完了を待ってから走るようにする
    // （enqueue() は常に this.queue の続きとして積まれるため）。
    // layout ready を待つ間、または読み込みの await 中に unload された場合は、
    // disposed フラグを見て以降の処理（状態更新・vault書き込み）を中止する。
    this.queue = new Promise<void>((resolve) => {
      this.app.workspace.onLayoutReady(() => resolve());
    })
      .then(async () => {
        if (this.disposed) return;
        const { rows } = await this.readLog();
        if (this.disposed) return;
        this.refreshActiveSession(this.entriesOf(rows));
        // プラグインの有効化・再読み込み時点で対象ログが既にアクティブタブとして開かれている
        // 場合、そのタブへの file-open は（アクティブなファイルが変わっていないため）以後
        // 発火しない。layout ready 後に現在のアクティブファイルを直接確認することで、
        // 開き直すまで記憶済みの Live Preview のままになる抜け穴を塞ぐ（docs/spec.md 基準53）。
        // lastActiveFilePath もここで確定させておく。handleFileOpen を経由しないこの経路の後に
        // 同じファイルへの file-open が発火しても、開き直しとして誤って再度強制されないように
        // するため。
        const initialActivePath = this.app.workspace.getActiveFile()?.path ?? null;
        this.lastActiveFilePath = initialActivePath;
        this.maybeStartForcingSourceMode(initialActivePath);
      })
      .catch((error: unknown) => {
        console.error('Time tracker: failed to read the initial log state', error);
      });
  }

  onunload(): void {
    this.disposed = true;
    if (this.debounceTimeoutId !== null) {
      window.clearTimeout(this.debounceTimeoutId);
      this.debounceTimeoutId = null;
    }
    this.cancelViewModeRetry();
    this.viewModeBeforeLog = null;
    this.undoHistory = createUndoHistory();
    this.operationHistory = createOperationHistory();
    this.lastWrittenLog = null;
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
    // ログファイルのパスが変わると、覚えている書き込み内容は別ファイルのものになる。
    // 取りこぼしを避けるため、設定変更時はスキップ判定の材料も捨てる。
    this.lastWrittenLog = null;
  }

  /**
   * ログファイルのパス設定が変わったときだけ呼ぶ。保留中の自動再計算タイマー・すでにキュー投入済みの
   * ファイル監視タスクは、変更前のパス（modify イベント発生時点のファイル）を前提にしている。
   * 発火・実行時点の this.settings.logFilePath は変更後の（無関係な）ファイルを指し得るため、
   * 世代を進めてそれらを中止させ、タイマーも破棄する（settingsGeneration・recalculateFromWatcher 参照）。
   * ログファイルのパス以外の設定変更では呼ばない。呼ぶと、変更と無関係なログ編集の
   * 保留中の自動再計算まで巻き添えで失われてしまう。
   */
  invalidateLogFileWatch(): void {
    this.settingsGeneration += 1;
    if (this.debounceTimeoutId !== null) {
      window.clearTimeout(this.debounceTimeoutId);
      this.debounceTimeoutId = null;
    }
  }

  private enqueue<T>(operation: () => Promise<T>): Promise<T> {
    // 実行の順番が回ってきた時点で disposed を確認する（enqueue() 呼び出し時点ではなく）。
    // unload前にキューへ積まれた操作でも、実際に走る頃には plugin が unload されている
    // ことがあり、古いインスタンスからのログ・frontmatter書き込みを防ぐ。
    const guarded = (): Promise<T> =>
      this.disposed ? Promise.resolve(undefined as unknown as T) : operation();
    const result = this.queue.then(guarded, guarded);
    this.queue = result.then(
      () => undefined,
      () => undefined,
    );
    return result;
  }

  /** UIから実行した操作の失敗を握りつぶさず、利用者がログやノートの状態を確認できるよう通知する。 */
  private runUserOperation(operation: () => Promise<unknown>): void {
    void this.enqueue(operation).catch((error: unknown) => {
      // unload に伴う意図的な中断（PluginDisposedError）は利用者への失敗通知の対象ではない。
      if (error instanceof PluginDisposedError) return;
      console.error('Time Tracker command failed', error);
      new Notice('Time tracker: 操作に失敗しました。開発者コンソールを確認してください');
    });
  }

  // --- ログの読み書き ---

  private async getLogFile(): Promise<TFile> {
    const path = this.settings.logFilePath;
    const existing = this.app.vault.getAbstractFileByPath(path);
    if (existing instanceof TFile) return existing;
    const content = serializeTimeLog([]);
    const created = await this.app.vault.create(path, content);
    this.lastWrittenLog = { path: created.path, content };
    return created;
  }

  private async readLog(): Promise<{ file: TFile; content: string; rows: LogRow[] }> {
    const file = await this.getLogFile();
    const content = await this.app.vault.read(file);
    return { file, content, rows: parseLogRows(content) };
  }

  private async writeLog(file: TFile, rows: LogRow[]): Promise<void> {
    await this.writeLogContent(file, serializeLogRows(rows));
    // 自分の書き込みでは自動再計算をスキップするため、未終了行の重複検知はここで行う（spec 2.2）。
    this.warnIfMultipleOpenEntries(this.entriesOf(rows));
  }

  /**
   * ログへの書き込みはすべてここを通す。書いた内容を覚えて、自分の書き込みによる再計算を省く。
   * disposed を確認するのは、enqueue() の実行時ガード（呼び出し開始時点）を通過した後に
   * unload された場合でも、readLog() 等の await をまたいだ末に古いインスタンスがログを
   * 書き込んでしまわないようにするため。ここで戻り値だけを変えて静かに戻ると、ログは
   * 書かれないのに直後の frontmatter 更新（task_status・start_date 等、再計算では
   * 復元されない値を含む）だけが実行され、ログと矛盾した状態が残ってしまう。例外を投げて
   * 呼び出し元の操作全体を中断させることで、書き込みは「両方する」か「両方しない」かの
   * どちらかに保つ。
   */
  private async writeLogContent(file: TFile, content: NormalizedLog): Promise<void> {
    if (this.disposed) throw new PluginDisposedError();
    await this.app.vault.modify(file, content);
    // vault.modify の await 中に unload されると、ここに戻ってきた時点で古いインスタンスの
    // ままになっている。lastWrittenLog を更新して正常終了すると、呼び出し元はそのまま
    // 続く frontmatter 更新（processFrontMatter）へ進んでしまうため、ここでも再確認する。
    if (this.disposed) throw new PluginDisposedError();
    this.lastWrittenLog = { path: file.path, content };
  }

  /** 複数端末からのほぼ同時開始や手修正で未終了行が増えた状態を通知する（spec 2.2）。 */
  private warnIfMultipleOpenEntries(entries: TimeLogEntry[]): void {
    if (countOpenEntries(entries) >= 2) {
      new Notice('⚠️ 未終了のセッションが複数あります。time-log.md を確認してください');
    }
  }

  private entriesOf(rows: LogRow[]): TimeLogEntry[] {
    const entries: TimeLogEntry[] = [];
    for (const row of rows) {
      if (row.type === 'entry') entries.push(row.entry);
    }
    return entries;
  }

  /**
   * ログ内のリンク表記を解決する。同じノートへのリンクが何十行も並ぶため、メモ化しないと
   * 行数ぶんの問い合わせが metadataCache へ飛ぶ。リネーム・移動で結果が変わるので、
   * 使い回さずコマンド1回ごとに作り直す。
   */
  private createResolver(logFile: TFile): LinkResolver<TFile> {
    const fallbackResolve = createVaultFileFallback(
      this.app.vault.getMarkdownFiles(),
      logFile.path,
    );
    return createLinkResolver({
      resolve: (link) => {
        const dest = this.app.metadataCache.getFirstLinkpathDest(link, logFile.path);
        return dest instanceof TFile ? dest : fallbackResolve(link);
      },
      // 同名ノートが複数フォルダに存在する場合はフルパスへ自動的にフォールバックする（Obsidian標準の解決規則）。
      linktext: (file) => this.app.metadataCache.fileToLinktext(file, logFile.path, true),
    });
  }

  private isSameNoteAs(entry: TimeLogEntry, file: TFile, resolver: LinkResolver<TFile>): boolean {
    const resolved = resolver.resolveFile(entry.noteLink);
    if (resolved !== null) return resolved.path === file.path;
    return entry.noteLink === resolver.canonicalLinkForFile(file);
  }

  /** ノート別の累計（時間）。同一ノートへの異なるリンク表記（例: `[[Task]]` と `[[Task.md]]`）は解決先ファイル基準の表記へ統一して合算する。 */
  private totalsByNote(
    entries: TimeLogEntry[],
    resolver: LinkResolver<TFile>,
  ): Map<string, number> {
    return aggregateByNote(entries, (noteLink) => resolver.canonicalLink(noteLink));
  }

  /** ログに1件も記録がないノートは null を返す（実績を新規付与しないため 0 と区別する）。 */
  private hoursFromTotals(
    totals: Map<string, number>,
    file: TFile,
    resolver: LinkResolver<TFile>,
  ): number | null {
    return totals.get(resolver.canonicalLinkForFile(file)) ?? null;
  }

  /** ノート×日付の分内訳。設定でOFFの場合は呼び出し側で計算自体を省く。 */
  private totalsByNoteAndDate(
    entries: TimeLogEntry[],
    resolver: LinkResolver<TFile>,
  ): Map<string, string[]> {
    return aggregateByNoteAndDate(entries, (noteLink) => resolver.canonicalLink(noteLink));
  }

  /** ログに1件も記録がないノートは null を返す（daily_minutes を新規付与しないため空配列と区別する）。 */
  private dailyMinutesFor(
    dailyTotals: Map<string, string[]>,
    file: TFile,
    resolver: LinkResolver<TFile>,
  ): string[] | null {
    return dailyTotals.get(resolver.canonicalLinkForFile(file)) ?? null;
  }

  /** 指定ノートに対応する未終了行がまだ残っているかを調べる。多重開始などの異常系で他の未終了行が残っている間は、そのノートを依然計測中とみなし保留にしない判定に使う。 */
  private hasOpenEntryForFile(
    entries: TimeLogEntry[],
    file: TFile,
    resolver: LinkResolver<TFile>,
  ): boolean {
    return entries.some(
      (entry) => entry.end === null && resolver.resolveFile(entry.noteLink)?.path === file.path,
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
    daily: string[] | null,
  ): Promise<FrontmatterSnapshotPair> {
    let before!: UndoFrontmatterSnapshot;
    let after!: UndoFrontmatterSnapshot;
    await this.app.fileManager.processFrontMatter(file, (frontmatter: Record<string, unknown>) => {
      before = this.snapshotFrontmatter(file.path, frontmatter);
      frontmatter[this.settings.actualHoursProperty] = hours;
      if (daily !== null) {
        frontmatter[this.settings.dailyMinutesProperty] = daily;
      }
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

  /** metadataCache に頼らず、書き換え対象そのものを見て初回の着手日を設定する。 */
  private async applyStartFrontmatterUpdates(
    file: TFile,
    startDate: string,
  ): Promise<FrontmatterSnapshotPair> {
    let before!: UndoFrontmatterSnapshot;
    let after!: UndoFrontmatterSnapshot;
    await this.app.fileManager.processFrontMatter(file, (frontmatter: Record<string, unknown>) => {
      before = this.snapshotFrontmatter(file.path, frontmatter);
      const currentStatus = frontmatter[this.settings.statusProperty];
      frontmatter[this.settings.statusProperty] = Array.isArray(currentStatus)
        ? [STATUS_IN_PROGRESS]
        : STATUS_IN_PROGRESS;
      if (!frontmatter[this.settings.startDateProperty]) {
        frontmatter[this.settings.startDateProperty] = startDate;
      }
      delete frontmatter[this.settings.completeDateProperty];
      after = this.snapshotFrontmatter(file.path, frontmatter);
    });
    return { before, after };
  }

  /** 終了後も同じノートの未終了行が残る異常系では STATUS_IN_PROGRESS を保ち、そうでなければ STATUS_PAUSED へ移す。 */
  private async settleNoteAfterClose(
    file: TFile,
    entries: TimeLogEntry[],
    resolver: LinkResolver<TFile>,
  ): Promise<FrontmatterSnapshotPair> {
    const totals = this.totalsByNote(entries, resolver);
    const hours = this.hoursFromTotals(totals, file, resolver) ?? 0;
    const daily = this.settings.dailyMinutesEnabled
      ? this.dailyMinutesFor(this.totalsByNoteAndDate(entries, resolver), file, resolver)
      : null;
    if (this.hasOpenEntryForFile(entries, file, resolver)) {
      const updates: Record<string, unknown> = { [this.settings.actualHoursProperty]: hours };
      if (daily !== null) {
        updates[this.settings.dailyMinutesProperty] = daily;
      }
      return this.applyFrontmatterUpdates(file, updates);
    }
    return this.applyStopFrontmatterUpdates(file, hours, daily);
  }

  /**
   * 実績プロパティと日別内訳をログから再計算した値へ同期する（undo/redo経路用）。
   * ログに記録が無い場合（null）は、既存の値を持っていないノートに新規で生やさない。
   * 既に値を持つノートは、実績は 0 に巻き戻し、日別内訳はプロパティごと削除する
   * （空配列を残さない。daily_minutes に「0」に相当する空き値が無いため）。
   * 2プロパティとも1回の processFrontMatter で書く（ノートを2回書かない）。
   *
   * 既存値の有無は metadataCache ではなくライブの frontmatter で判定する
   * （reconcileActualHours と同じ理由。直前の操作で書き込んだ直後は
   * metadataCache の反映が追いついていない可能性があり、それを根拠にすると
   * 削除すべき値を削除し損ねて古い値が残ってしまう）。
   */
  private async syncDerivedProperties(
    file: TFile,
    totals: Map<string, number>,
    dailyTotals: Map<string, string[]> | null,
    resolver: LinkResolver<TFile>,
  ): Promise<void> {
    const updates: Record<string, unknown> = {};
    const removeKeys: string[] = [];

    const hours = this.hoursFromTotals(totals, file, resolver);
    const daily = dailyTotals ? this.dailyMinutesFor(dailyTotals, file, resolver) : null;

    // どちらも新しい値が確定している（=既存値の有無を確認する必要が無い）場合は読み込みを省く。
    const needsLiveRead = hours === null || (dailyTotals !== null && daily === null);
    const content = needsLiveRead ? await this.app.vault.read(file) : null;

    if (hours !== null) {
      updates[this.settings.actualHoursProperty] = hours;
    } else if (frontmatterPropertyValueFor(content!, this.settings.actualHoursProperty).present) {
      updates[this.settings.actualHoursProperty] = 0;
    }

    if (dailyTotals) {
      if (daily !== null) {
        updates[this.settings.dailyMinutesProperty] = daily;
      } else if (
        frontmatterListPropertyValueFor(content!, this.settings.dailyMinutesProperty).present
      ) {
        removeKeys.push(this.settings.dailyMinutesProperty);
      }
    }

    if (Object.keys(updates).length > 0 || removeKeys.length > 0) {
      await this.applyFrontmatterUpdates(file, updates, removeKeys);
    }
  }

  /**
   * 再計算時の actual_workload・daily_minutes 同期。更新判定は metadataCache ではなく
   * processFrontMatter のコールバック内で行う。移行直後や他端末からの同期の反映直後はキャッシュが
   * ファイルの内容と一致しないことがあるため、キャッシュを根拠に更新を省略しない。
   * 2プロパティとも変更が無ければ processFrontMatter 自体を呼ばず、変更があれば
   * 1回の processFrontMatter で両方を書く（ノートを2回書かない）。
   * daily_minutes は設定でOFFの場合、読み取り・書き込みとも一切行わない
   * （既存の値を勝手に削除しない）。
   */
  private async reconcileActualHours(
    file: TFile,
    expectedHours: number | null,
    expectedDaily: string[] | null,
  ): Promise<ActualHoursReconcileResult> {
    // recalculateAll はこの関数をノート単位でループ呼び出しする（vault全体走査を含み得るため
    // 長時間かかることがある）。ループの合間に unload されても次のノートで検知できるよう、
    // 呼び出しのたびに確認する。
    if (this.disposed) throw new PluginDisposedError();
    try {
      const content = await this.app.vault.read(file);
      const currentHours = frontmatterPropertyValueFor(content, this.settings.actualHoursProperty);
      const hoursNoop =
        actualHoursUpdateFor(
          currentHours.present ? currentHours.value : undefined,
          expectedHours,
        ) === null;

      let dailyNoop = true;
      if (this.settings.dailyMinutesEnabled) {
        const currentDaily = frontmatterListPropertyValueFor(
          content,
          this.settings.dailyMinutesProperty,
        );
        dailyNoop =
          dailyMinutesUpdateFor(
            currentDaily.present ? currentDaily.value : undefined,
            expectedDaily,
          ).action === 'none';
      }

      if (hoursNoop && dailyNoop) {
        return 'unchanged';
      }

      // vault.read の await をまたいだ後に unload された場合をここで検知する。冒頭のチェック
      // だけでは、read中に disposed になったケースを見逃し、古いインスタンスのまま
      // processFrontMatter が実行されてしまう（writeLogContent の await 後チェックと同じ理由）。
      if (this.disposed) throw new PluginDisposedError();

      let result: ActualHoursReconcileResult = 'unchanged';
      await this.app.fileManager.processFrontMatter(
        file,
        (frontmatter: Record<string, unknown>) => {
          const nextHours = actualHoursUpdateFor(
            frontmatter[this.settings.actualHoursProperty],
            expectedHours,
          );
          if (nextHours !== null) {
            frontmatter[this.settings.actualHoursProperty] = nextHours;
            result = 'updated';
          }

          if (this.settings.dailyMinutesEnabled) {
            const dailyUpdate = dailyMinutesUpdateFor(
              frontmatter[this.settings.dailyMinutesProperty],
              expectedDaily,
            );
            if (dailyUpdate.action === 'set') {
              frontmatter[this.settings.dailyMinutesProperty] = dailyUpdate.value;
              result = 'updated';
            } else if (dailyUpdate.action === 'delete') {
              delete frontmatter[this.settings.dailyMinutesProperty];
              result = 'updated';
            }
          }
        },
      );
      return result;
    } catch (error) {
      // disposed 後は一律で書き込みを止める既存方針（recalculateAll の rewrite 部分と同じ）
      // に合わせ、PluginDisposedError だけは「失敗」として握りつぶさず再送出する。
      if (error instanceof PluginDisposedError) throw error;
      console.error(`Time tracker: failed to reconcile ${file.path}`, error);
      return 'failed';
    }
  }

  /**
   * ログ確定後の frontmatter 更新（settleNoteAfterClose 等）が失敗した場合の復旧。
   * ログ（正本）は既に書き込み済みで自分の書き込みとして記録済みのため、監視側の自己修復は働かない。
   * アクティブセッションをログに合わせて更新し、実績を再計算してから元の例外を再送出して
   * runUserOperation の Notice/console.error へ委ねる。status・start_date・completion_date は
   * recalculateAll の対象外のままで、これは既存のフォールバックUndo経路と同じ既知の制約。
   *
   * recalculateAll はファイルを再読み込みして呼ぶ（preloaded を渡さない）。呼び出し元によっては
   * 直前に writeLog を呼んでいない場合があり（例: completeTask が未終了行を持たないとき）、
   * その場合に渡せる rows はファイルの実際の内容と一致しないため。エラー復旧経路なので
   * 再読み込み1回のコストは許容する。
   */
  private async recoverFromFrontmatterFailure(
    error: unknown,
    entries: TimeLogEntry[],
  ): Promise<never> {
    console.error('Time tracker: frontmatter update failed after the log was committed', error);
    this.refreshActiveSession(entries);
    try {
      await this.recalculateAll();
    } catch (recalcError) {
      console.error(
        'Time tracker: recalculation after frontmatter failure also failed',
        recalcError,
      );
    }
    throw error;
  }

  /** 開始・停止・完了の操作を操作スタックへ積み、redo履歴を無効化する（以降のログ変更と整合しなくなるため）。 */
  private recordTrackedOperation(
    kind: TrackedOperationKind,
    logBefore: NormalizedLog,
    logAfter: NormalizedLog,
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
    const resolver = this.createResolver(logFile);
    const now = new Date();
    const start = formatDateTime(now);
    const noteLink = resolver.canonicalLinkForFile(file);
    const logBefore = serializeLogRows(rows);

    const plan = planStartTracking(rows, start, noteLink, (entry) =>
      this.isSameNoteAs(entry, file, resolver),
    );
    if (plan.kind === 'noop') return;

    const beforeFrontmatters: UndoFrontmatterSnapshot[] = [];
    const afterFrontmatters: UndoFrontmatterSnapshot[] = [];
    const planEntries = this.entriesOf(plan.rows);

    // 明細ログが唯一の正本なので、派生値である frontmatter より先に確定する。
    await this.writeLog(logFile, plan.rows);

    try {
      if (plan.kind === 'switched') {
        const previousFile = resolver.resolveFile(plan.previous.noteLink);
        if (previousFile) {
          const pair = await this.settleNoteAfterClose(previousFile, planEntries, resolver);
          beforeFrontmatters.push(pair.before);
          afterFrontmatters.push(pair.after);
        }
      }

      const targetPair = await this.applyStartFrontmatterUpdates(file, formatDate(now));
      beforeFrontmatters.push(targetPair.before);
      afterFrontmatters.push(targetPair.after);
    } catch (error) {
      await this.recoverFromFrontmatterFailure(error, planEntries);
    }

    this.refreshActiveSession(planEntries);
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
    const resolver = this.createResolver(logFile);
    const entries = this.entriesOf(rows);
    const openIndex = findNewestOpenEntryIndex(entries);
    if (openIndex === -1) {
      new Notice('計測中のノートはありません');
      return;
    }
    const target = entries[openIndex];
    const logBefore = serializeLogRows(rows);
    const closedRows = closeNewestOpenRow(rows, formatDateTime(new Date()), false);
    await this.writeLog(logFile, closedRows);
    const closedEntries = this.entriesOf(closedRows);

    const beforeFrontmatters: UndoFrontmatterSnapshot[] = [];
    const afterFrontmatters: UndoFrontmatterSnapshot[] = [];
    const noteFile = resolver.resolveFile(target.noteLink);
    try {
      if (noteFile) {
        const pair = await this.settleNoteAfterClose(noteFile, closedEntries, resolver);
        beforeFrontmatters.push(pair.before);
        afterFrontmatters.push(pair.after);
      }
    } catch (error) {
      await this.recoverFromFrontmatterFailure(error, closedEntries);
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

  /** アクティブノートに対応する未終了行を探す。ログ最上部に限らず、ノート自身の未終了行を対象にする。 */
  private findOpenRowIndexForFile(
    rows: LogRow[],
    file: TFile,
    resolver: LinkResolver<TFile>,
  ): number {
    for (let i = 0; i < rows.length; i++) {
      const row = rows[i];
      if (row.type !== 'entry' || row.entry.end !== null) continue;
      const openFile = resolver.resolveFile(row.entry.noteLink);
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
    const resolver = this.createResolver(logFile);
    const now = new Date();
    const logBefore = serializeLogRows(rows);

    let workingRows = rows;
    const openRowIndex = this.findOpenRowIndexForFile(rows, file, resolver);
    if (openRowIndex !== -1) {
      workingRows = closeOpenRowAt(workingRows, openRowIndex, formatDateTime(now), false);
      await this.writeLog(logFile, workingRows);
    }
    const workingEntries = this.entriesOf(workingRows);

    const updates: Record<string, unknown> = {
      [this.settings.statusProperty]: STATUS_COMPLETED,
      [this.settings.completeDateProperty]: formatDate(now),
    };
    const hours = this.hoursFromTotals(this.totalsByNote(workingEntries, resolver), file, resolver);
    if (hours !== null) {
      updates[this.settings.actualHoursProperty] = hours;
    }
    if (this.settings.dailyMinutesEnabled) {
      const daily = this.dailyMinutesFor(
        this.totalsByNoteAndDate(workingEntries, resolver),
        file,
        resolver,
      );
      if (daily !== null) {
        updates[this.settings.dailyMinutesProperty] = daily;
      }
    }

    const beforeFrontmatters: UndoFrontmatterSnapshot[] = [];
    const afterFrontmatters: UndoFrontmatterSnapshot[] = [];
    try {
      const { before, after } = await this.applyFrontmatterUpdates(file, updates);
      beforeFrontmatters.push(before);
      afterFrontmatters.push(after);
    } catch (error) {
      await this.recoverFromFrontmatterFailure(error, workingEntries);
    }

    this.refreshActiveSession(workingEntries);
    this.recordTrackedOperation(
      'completion',
      logBefore,
      serializeLogRows(workingRows),
      beforeFrontmatters,
      afterFrontmatters,
    );
  }

  // --- コマンド: 直前の操作を取り消す ---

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
  private async undoTrackedOperation(
    logFile: TFile,
    operation: TrackedOperation,
    resolver: LinkResolver<TFile>,
  ): Promise<void> {
    const restoredRows = parseLogRows(operation.logBefore);
    await this.writeLog(logFile, restoredRows);
    const restoredEntries = this.entriesOf(restoredRows);
    // 復元後のログに対する集計は、影響ノートが複数あっても1回で足りる。
    const totals = this.totalsByNote(restoredEntries, resolver);
    const dailyTotals = this.settings.dailyMinutesEnabled
      ? this.totalsByNoteAndDate(restoredEntries, resolver)
      : null;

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
      await this.syncDerivedProperties(noteFile, totals, dailyTotals, resolver);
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
    currentLog: NormalizedLog,
    resolver: LinkResolver<TFile>,
  ): Promise<void> {
    const result = undoLastAction(rows);
    if (result.kind === 'none') {
      new Notice('取り消す操作がありません');
      return;
    }
    const logAfter = serializeLogRows(result.rows);
    await this.writeLog(logFile, result.rows);
    const newEntries = this.entriesOf(result.rows);
    const totals = this.totalsByNote(newEntries, resolver);
    const dailyTotals = this.settings.dailyMinutesEnabled
      ? this.totalsByNoteAndDate(newEntries, resolver)
      : null;

    const suffix = '（記録が無いため status・start_date・completion_date は変更していません）';
    if (result.kind === 'reopened') {
      const noteFile = resolver.resolveFile(result.entry.noteLink);
      if (noteFile) {
        await this.syncDerivedProperties(noteFile, totals, dailyTotals, resolver);
      }
      new Notice(`「${result.entry.noteLink}」の終了を取り消し、計測を再開しました${suffix}`);
    } else {
      const removedFile = resolver.resolveFile(result.entry.noteLink);
      if (removedFile) {
        await this.syncDerivedProperties(removedFile, totals, dailyTotals, resolver);
      }

      if (result.reopened) {
        const reopenedFile = resolver.resolveFile(result.reopened.noteLink);
        if (reopenedFile && reopenedFile.path !== removedFile?.path) {
          await this.syncDerivedProperties(reopenedFile, totals, dailyTotals, resolver);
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

  private async undoLastOperationCommand(): Promise<void> {
    const { file: logFile, rows } = await this.readLog();
    const resolver = this.createResolver(logFile);
    // serializeLogRows の出力はすでに正規形なので、比較のために正規化し直す必要はない。
    const currentLog = serializeLogRows(rows);
    const now = Date.now();

    const opResult = takeOperation(this.operationHistory, currentLog, now);
    this.operationHistory = opResult.history;

    if (opResult.kind === 'ready') {
      await this.undoTrackedOperation(logFile, opResult.operation, resolver);
      return;
    }

    await this.undoWithoutSnapshot(logFile, rows, currentLog, resolver);
  }

  // --- コマンド: 取り消した操作をやり直す ---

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

    // ファイルから読んだ生の内容が、書式のゆらぎを吸収する唯一の入口。ここで1度だけ正規化する。
    const currentLog = normalizeLog(await this.app.vault.read(abstractFile));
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

    const resolver = this.createResolver(abstractFile);
    await this.writeLogContent(abstractFile, result.entry.logBefore);
    // フォールバックUndoには影響ノートのスナップショットが無いため、ここだけvault全体を再計算する。
    // 通常の操作は直後に全影響ノートを復元できるので、不要な全ノート走査を避ける。
    let restoredTotals: Map<string, number> | null = null;
    let restoredDailyTotals: Map<string, string[]> | null = null;
    if (result.entry.operation === null) {
      await this.recalculateAll();
    } else {
      const restoredEntries = this.entriesOf(parseLogRows(result.entry.logBefore));
      this.warnIfMultipleOpenEntries(restoredEntries);
      this.refreshActiveSession(restoredEntries);
      restoredTotals = this.totalsByNote(restoredEntries, resolver);
      restoredDailyTotals = this.settings.dailyMinutesEnabled
        ? this.totalsByNoteAndDate(restoredEntries, resolver)
        : null;
    }

    for (const snapshot of result.entry.frontmatters) {
      const noteFile = this.app.vault.getAbstractFileByPath(snapshot.notePath);
      if (!(noteFile instanceof TFile)) continue;
      const { updates, removeKeys } = frontmatterUpdatesForSnapshot(snapshot, {
        status: this.settings.statusProperty,
        startDate: this.settings.startDateProperty,
        completeDate: this.settings.completeDateProperty,
      });
      await this.applyFrontmatterUpdates(noteFile, updates, removeKeys);
      // frontmatterUpdatesForSnapshot は actual_workload・daily_minutes を対象外にしているため、
      // 復元後のログから改めて同期する（undoTrackedOperation と同じ扱い）。
      if (restoredTotals) {
        await this.syncDerivedProperties(noteFile, restoredTotals, restoredDailyTotals, resolver);
      }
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

  /**
   * rewriteLog は、呼び出し元が「現在の設定に確定したログファイル」を扱っている場合だけ true にする
   * （自動再計算・「累計を再計算」コマンド）。設定タブのログファイルパス入力は1文字ごとに
   * refreshFromLogFile → recalculateAll を呼ぶため、確定前の入力途中でも既存ノートを解決してしまう。
   * エントリ行が1件も無いファイルを除外するガード（logRewriteFor）だけでは、たまたま解決先が
   * テーブル行を含む既存ノートだった場合の巻き添え書き換えを防げない。rewriteLog を既定 false にし、
   * 未確定の入力からは呼ばれない経路にだけ明示的に true を渡すことで、この巻き添えを構造的に防ぐ。
   */
  private async recalculateAll(
    preloaded?: { file: TFile; content: string; rows: LogRow[] },
    notify = false,
    rewriteLog = false,
  ): Promise<RecalculateSummary> {
    const { file: logFile, content, rows } = preloaded ?? (await this.readLog());
    // 明細ログが唯一の正本なので、派生値である frontmatter より先にログ本体を正規形へそろえる
    // （手修正で分列だけ古くなっている場合など）。差分が無ければ書き込みは走らない。
    // rows は開始・終了から分をすでに再計算済み（parseEntryCells）のため、書き戻しに失敗しても
    // 以降の集計・frontmatter反映は正しい値のまま続行できる。再計算をノート単位で失敗分離する
    // 既存方針（AGENTS.md）に合わせ、書き戻し失敗で全体を止めない。
    const rewrite = rewriteLog ? logRewriteFor(content, rows) : null;
    let logRewriteFailed = false;
    if (rewrite !== null) {
      try {
        await this.writeLogContent(logFile, rewrite);
      } catch (error) {
        // 通常の書き戻し失敗は握りつぶして以降のfrontmatter再計算へ進む（既存方針、コメント冒頭）。
        // ただし PluginDisposedError はここで吸収せず再throwする。個々のfrontmatter書き込みが
        // 本当に安全かをこの経路ごとに判断するのではなく、「disposed 後はこれ以上vaultへ書き込ま
        // ない」という単純な方針を一貫させ、判断ミスによる事故を避けるため。
        if (error instanceof PluginDisposedError) throw error;
        logRewriteFailed = true;
        console.error('Time tracker: failed to rewrite the log to its normalized form', error);
      }
    }

    const resolver = this.createResolver(logFile);
    const entries = this.entriesOf(rows);
    const totals = this.totalsByNote(entries, resolver);
    const dailyTotals = this.settings.dailyMinutesEnabled
      ? this.totalsByNoteAndDate(entries, resolver)
      : null;

    const currentNotePaths = new Set<string>();
    let updatedCount = 0;
    let resetCount = 0;
    let unresolvedCount = 0;
    let failedCount = 0;
    for (const [noteLink, hours] of totals) {
      const noteFile = resolver.resolveFile(noteLink);
      if (!noteFile) {
        unresolvedCount += 1;
        continue;
      }
      currentNotePaths.add(noteFile.path);
      const daily = dailyTotals ? (dailyTotals.get(noteLink) ?? null) : null;
      const result = await this.reconcileActualHours(noteFile, hours, daily);
      if (result === 'updated') {
        updatedCount += 1;
      } else if (result === 'failed') {
        failedCount += 1;
      }
    }

    // ログから行が消えたノート（手修正で削除された等）は 実績 を 0 に巻き戻し、日別内訳は削除する。
    // data.json は端末間の同期タイミングが不安定なため（requirements.md 5）、キャッシュに頼らずボルト全体を確認する。
    // この走査は意図的に vault 全体であり targetFolder とは独立（対象フォルダ外に紛れたノートの実績も巻き戻せるようにするため）。
    // 未解決リンクがあると、ログに存在するノートを「ログにない」と誤認する可能性があるため、
    // その回は安全側に倒して全体リセットを行わない。
    if (unresolvedCount === 0) {
      for (const file of this.app.vault.getMarkdownFiles()) {
        if (currentNotePaths.has(file.path)) continue;
        const result = await this.reconcileActualHours(file, null, null);
        if (result === 'updated') {
          resetCount += 1;
        } else if (result === 'failed') {
          failedCount += 1;
        }
      }
    }

    this.warnIfMultipleOpenEntries(entries);

    this.refreshActiveSession(entries);

    const summary: RecalculateSummary = {
      updatedCount,
      resetCount,
      unresolvedCount,
      failedCount,
      logRewriteFailed,
    };

    if (notify) {
      new Notice(
        `累計を再計算しました（更新 ${updatedCount}件、0へ戻した ${resetCount}件${recalculateSummaryDetail(summary)}）`,
      );
    }

    return summary;
  }

  // --- コマンド: ログを新しい順に並べ替える ---

  /**
   * エントリ行を開始時刻の降順へ並べ替える（spec 2.6）。並べ替え自体は集計に影響しない（合計は
   * 順序に依存しない）が、書き込み後は必ず recalculateAll を通す。デバウンス待機中の手修正
   * （例: 別行の終了時刻の書き換え）がこの書き込みの modify イベントに巻き込まれて
   * デバウンスが1本化されると、後続の自動再計算は lastWrittenLog と内容が一致して
   * 自分の書き込みとみなされスキップされてしまい、その手修正の反映が取りこぼされるため
   * （spec 2.2 の自動再計算とは別に、ここで先取りして反映しておく）。
   * writeLogContent を直接使い writeLog を経由しないのは、続く recalculateAll が
   * warnIfMultipleOpenEntries と refreshActiveSession を行うため、二重に呼ばないようにするため
   * （`累計を再計算` コマンド・redo のフォールバック経路と同じ形）。
   * ログ全文が変わり操作前後ログとの照合が成立しなくなるため、操作スタック・Redo履歴は
   * 消去する（このコマンド自体は「直前の操作を取り消す」では戻せない）。
   */
  private async sortLogDescending(): Promise<void> {
    const { file: logFile, content, rows } = await this.readLog();
    // エントリ行が1件も無いファイルは対象外にする。logFilePath の設定ミスでログ以外の
    // ノートを指していた場合に、その中身を表として書き換えてしまう事故を防ぐ（logRewriteFor と同じガード）。
    if (!rows.some((row) => row.type === 'entry')) {
      new Notice('並べ替える行がありません');
      return;
    }

    const sorted = sortEntriesDescending(rows);
    const after = serializeLogRows(sorted);
    if (after === content) {
      new Notice('すでに新しい順です');
      return;
    }

    await this.writeLogContent(logFile, after);
    const summary = await this.recalculateAll(
      { file: logFile, content: after, rows: sorted },
      false,
      false,
    );
    this.operationHistory = createOperationHistory();
    this.undoHistory = createUndoHistory();

    new Notice(
      `${this.entriesOf(sorted).length}行を新しい順に並べ替えました${recalculateSummaryDetail(summary)}`,
    );
  }

  // --- ログ監視のデバウンス ---

  private scheduleDebouncedRecalc(generation: number): void {
    if (this.debounceTimeoutId !== null) {
      window.clearTimeout(this.debounceTimeoutId);
    }
    this.debounceTimeoutId = window.setTimeout(() => {
      this.debounceTimeoutId = null;
      void this.enqueue(() => this.recalculateFromWatcher(generation)).catch((error: unknown) => {
        // unload に伴う意図的な中断（PluginDisposedError）は無視する。runUserOperation と違い
        // ユーザー起点のコマンドではないため、それ以外の失敗も Notice は出さず記録のみ行う。
        if (error instanceof PluginDisposedError) return;
        console.error('Time tracker: failed to recalculate from the log watcher', error);
      });
    }, DEBOUNCE_MS);
  }

  /**
   * ファイル監視からの再計算。`vault.modify` は自分の書き込みでも modify イベントを発火させるため、
   * 素通しにすると全コマンドがフル再計算（全行のパース・リンク解決・ボルト全走査）を1回ずつ余分に招く。
   * 自分が書いた内容そのものならコマンド側で frontmatter を更新済みなので何もしない。
   * 1文字でも違えば従来どおり再計算するので、手修正や他端末からの同期は取りこぼさない。
   *
   * generation は、この再計算のきっかけとなった modify イベント発生時点の settingsGeneration。
   * デバウンス待機中・キュー待機中に設定（特にログファイルのパス）が変わると、実行時点の
   * this.settings.logFilePath は元のイベントとは無関係なファイルを指し得るため、readLog の前後
   * （await をまたいだ直後）で現在の世代と比較し、ずれていれば安全側でこの回を中止する。
   */
  private async recalculateFromWatcher(generation: number): Promise<void> {
    if (generation !== this.settingsGeneration) return;
    const { file, content, rows } = await this.readLog();
    if (generation !== this.settingsGeneration) return;
    // 目印は監視イベント1回ぶんで使い切る。残したままにすると、手修正のあとエディタの取り消しや
    // 他端末からの同期で同じ内容へ戻ったときに自分の書き込みと誤認し、frontmatter が手修正時点の値のまま取り残される。
    // パスも突き合わせるのは、ログファイルのパス変更と競合し、変更前のパス宛ての書き込みが
    // 遅れて目印を立てた場合に、無関係な別ファイルの内容一致で誤判定しないようにするため。
    const lastWritten = this.lastWrittenLog;
    const isOwnWrite =
      lastWritten !== null && lastWritten.path === file.path && lastWritten.content === content;
    this.lastWrittenLog = null;
    if (isOwnWrite) return;
    await this.recalculateAll({ file, content, rows }, false, true);
  }

  // --- ログをソースモードで開く ---

  /**
   * file-open のたびに、ログを開いた場合は強制、ログ以外を開いた場合は直前に控えた表示
   * モードへの復元を試みる（docs/spec.md 2.5、基準56）。
   *
   * ログを開いたタブでそのまま別ノートへ移動すると、Obsidian は表示モードをタブ（leaf）単位で
   * 保持しているため、強制したソースモードがそのまま引き継がれてしまう。プラグインが別ファイルへ
   * 書き込んでいるわけではなく、Obsidian 自身の標準挙動（実機の workspace.json で確認済み）。
   */
  private handleFileOpen(path: string | null | undefined): void {
    const normalizedPath = path ?? null;
    // 直前と同じファイルへの「開く」は開き直しとして扱わない（lastActiveFilePath のコメント参照）。
    // setState や手動でのビューモード切替が file-open を再発火させても、ここで打ち切ることで
    // 確認ウィンドウ確定後の押し戻しを防ぐ。
    const isReopen = normalizedPath === this.lastActiveFilePath;
    this.lastActiveFilePath = normalizedPath;
    if (isReopen) return;

    if (normalizedPath === this.settings.logFilePath) {
      this.maybeStartForcingSourceMode(normalizedPath);
      return;
    }
    this.maybeRestoreViewModeAfterLog(normalizedPath);
  }

  /**
   * 対象パスがログファイルと一致する場合だけ startForcingSourceMode を呼ぶ。handleFileOpen
   * と、プラグイン初期化時（layout ready 後）の両方から使う共通の判定ロジック（後者は、
   * 有効化・再読み込み時点で対象ログが既にアクティブタブの場合、以後 file-open が発火しない
   * ため。docs/spec.md 基準53）。
   */
  private maybeStartForcingSourceMode(path: string | null | undefined): void {
    if (!this.settings.openLogInSourceMode) return;
    if (path !== this.settings.logFilePath) return;
    // 同じファイルの再確認がすでに走っているなら任せる。setState が file-open を
    // 再発火させても、ここで打ち切ることで再確認が無限に仕切り直されない。
    if (this.viewModeTargetPath === path && this.viewModeIntent === 'force') return;
    this.startForcingSourceMode(path);
  }

  /**
   * ログを開いた直後にソースモードへ寄せる（docs/spec.md 2.5）。
   *
   * file-open は Obsidian 自身が leaf の表示モードを確定させる前に発火する
   * （obsidian.d.ts の file-open 説明にタイミングの保証はない）。ハンドラ内で同期的に
   * 設定しても、直後に Obsidian が workspace.json の記憶モード（Live Preview）を
   * 再適用して上書きしてしまう。固定の遅延を1回挟むだけでは、検証vaultの小さいログで
   * 足りた値が本番の数千行ログや iPhone でも足りる保証がない（巨大テーブルの描画中は
   * メインスレッドが止まり、setTimeout が実時間どおりに発火しない）ため、目標状態が
   * 保たれているかを短い間隔で確認し直し、ずれていれば適用し直す（src/view-mode.ts）。
   */
  private startForcingSourceMode(targetPath: string): void {
    this.cancelViewModeRetry();
    this.viewModeTargetPath = targetPath;
    this.viewModeIntent = 'force';
    // 新しくログを開くたびに、そのときの元のモードを控え直す（前回の復元が完了しないうちに
    // 再度ログを開いた場合、古い控えのまま復元してしまうのを防ぐ）。
    this.viewModeBeforeLog = null;
    // 初回はハンドラから同期的に実行する。ここで先に適用しておくことで、
    // 通常時は Live Preview が一瞬も描画されない（受け入れ基準49の体感待ち時間）。
    this.enforceViewModeAttempt(INITIAL_VIEW_MODE_PROGRESS);
  }

  /**
   * ログから離れた（ログ以外のファイルが開かれた）ときに、控えておいた表示モードへ戻す。
   * viewModeBeforeLog が無ければ（まだログを一度も開いていない、既に復元済み、または一度も
   * ソースモードへ切り替わらなかった）何もしない。
   */
  private maybeRestoreViewModeAfterLog(path: string | null | undefined): void {
    if (this.viewModeBeforeLog === null) return;
    if (path === null || path === undefined) return;
    // 同じファイルの再確認がすでに走っているなら任せる（handleFileOpen の多重発火対策）。
    if (this.viewModeTargetPath === path && this.viewModeIntent === 'restore') return;
    this.cancelViewModeRetry();
    this.viewModeTargetPath = path;
    this.viewModeIntent = 'restore';
    this.enforceViewModeAttempt(INITIAL_VIEW_MODE_PROGRESS);
  }

  /** 予約中の再確認を破棄する。onunload と、対象から外れたときに呼ぶ。viewModeBeforeLog はここではクリアしない（別タブへ切り替えて戻ってきたときも復元できるようにするため）。 */
  private cancelViewModeRetry(): void {
    if (this.viewModeTimeoutId !== null) {
      window.clearTimeout(this.viewModeTimeoutId);
      this.viewModeTimeoutId = null;
    }
    this.viewModeTargetPath = null;
    this.viewModeIntent = null;
  }

  /**
   * ログを開いた直後にソースモードへ寄せる（force）、またはログから離れたタブを元の表示
   * モードへ戻す（restore）。どちらも「目標状態が保たれているか短い間隔で確認し直し、ずれて
   * いれば適用し直す」という同じループで実現する（src/view-mode.ts）。
   */
  private enforceViewModeAttempt(progress: SourceModeProgress): void {
    this.viewModeTimeoutId = null;
    const targetPath = this.viewModeTargetPath;
    const intent = this.viewModeIntent;
    // unload 済み、または対象が定まっていなければ以降の処理を行わない（disposed の既存方針）。
    if (this.disposed || targetPath === null || intent === null) {
      this.cancelViewModeRetry();
      return;
    }

    let target: ViewMode;
    let matchesTarget: (view: MarkdownView) => boolean;
    if (intent === 'force') {
      // 待機中に設定が変わったら中止する。ログファイルのパスが変わっていれば
      // targetPath はもうログではない。
      if (!this.settings.openLogInSourceMode || this.settings.logFilePath !== targetPath) {
        this.cancelViewModeRetry();
        return;
      }
      target = SOURCE_MODE;
      matchesTarget = (view) => view.file?.path === targetPath;
    } else {
      const beforeLog = this.viewModeBeforeLog;
      // 復元先の控えが既に無い（前回の再確認で打ち切り済み、またはログを開き直された）。
      if (beforeLog === null) {
        this.cancelViewModeRetry();
        return;
      }
      // 控えた値自体がソースモードだと戻しても戻したことにならないため、その場合だけ
      // Live Preview へフォールバックする（ログを開いたまま Obsidian を再起動した場合等）。
      target = isSourceMode(beforeLog.mode) ? LIVE_PREVIEW_MODE : beforeLog.mode;
      // leaf の一致だけでなく、view.file が実際にログ以外へ切り替わっていることも条件にする。
      // file-open 直後は view.leaf は既に新しいファイルを指す一方、getState() が返す内容
      // （state.file）はまだ元のログのままのことがある（file-open 自体が Obsidian の内部確定
      // より早く発火するのと同種のレース）。これを見逃すと、下の viewModeStateFor が state の
      // file をそのまま引き継ぐため、setState に古いログの file が渡り、切り替え先のタブで
      // ログ自体を再描画させてしまう（本番サイズのログでは体感できる遅延になる）。
      matchesTarget = (view) =>
        view.leaf === beforeLog.leaf && view.file?.path !== this.settings.logFilePath;
    }

    const view = this.app.workspace.getActiveViewOfType(MarkdownView);
    // file-open は埋め込み・ホバーポップオーバー経由でも発火しうる（obsidian.d.ts）。
    // アクティブビューが実際に対象を表示しているときだけ触り、無関係なノートを巻き込まない。
    // 「まだ対象ではない」状態は2通りあり、どちらも打ち切らず次の確認へ回す。
    // ①起動直後の遅延読み込み leaf（isDeferred）では view がまだ MarkdownView でない
    // ②別ファイルへ切り替わった直後は getActiveFile() 等がまだ古い値を返すことがある
    //   （file-open 自体が Obsidian の内部確定より早く発火するのと同種のレース）ため、
    //   ここで即断して打ち切ると、遅延ビューをクリックした直後に誤って諦めてしまう。
    //   対象外へ本当に移った場合も maxAttempts で自然に止まる。
    const readyView = view !== null && matchesTarget(view) ? view : null;
    const state = readyView !== null ? readyView.getState() : null;
    const step = nextViewModeStep(
      progress,
      readyView !== null && matchesViewMode(state, target),
      SOURCE_MODE_LIMITS,
    );

    // force の初回適用時、setState を打つ直前の値を「ログを開く前の表示モード」として控える。
    // file-open 時点の読みを信用しない（経路B対策）のと同じ理由で、実際に適用が必要になった
    // ＝ Obsidian が表示モードを確定させた直後の値が、控える対象として最も信頼できる。
    if (intent === 'force' && step.apply && this.viewModeBeforeLog === null && readyView !== null) {
      this.viewModeBeforeLog = { leaf: readyView.leaf, mode: viewModeOf(state) };
    }

    if (readyView !== null && step.apply) {
      // leaf.setViewState ではなく view.setState を使う。
      // - leaf 経由のナビゲーション（ビュー再生成・file-open の再発火）を通らない
      // - ViewStateResult に history:false を渡せる。leaf.setViewState の第2引数は
      //   eState（カーソル・スクロール）で、ナビゲーション履歴は制御できない
      void readyView
        .setState(viewModeStateFor(state, target), { history: false })
        .catch((error: unknown) => {
          console.error('Time tracker: failed to switch the view mode', error);
        });
    }

    if (!step.again) {
      if (step.next.stable < SOURCE_MODE_LIMITS.stableTicks) {
        // 上限まで試しても保てなかった場合だけ記録を残す（定数見直しの手がかり）。
        console.warn(
          `Time tracker: gave up switching ${targetPath} to the target view mode after ${String(step.next.attempts)} attempts`,
        );
      }
      if (intent === 'restore') {
        // 復元は1回きり。確定・打ち切り後は控えを破棄し、以後この leaf を追い回さない
        // （「開いた瞬間の1回だけ・非遡及」という既存の設計意図と対称にする）。
        this.viewModeBeforeLog = null;
      }
      this.cancelViewModeRetry();
      return;
    }

    this.viewModeTimeoutId = window.setTimeout(
      () => this.enforceViewModeAttempt(step.next),
      SOURCE_MODE_RETRY_INTERVAL_MS,
    );
  }

  // --- ステータスバー ---

  private refreshActiveSession(entries: TimeLogEntry[]): void {
    const openIndex = findNewestOpenEntryIndex(entries);
    if (openIndex === -1) {
      this.activeSession = null;
    } else {
      const entry = entries[openIndex];
      this.activeSession = { start: entry.start, noteLink: entry.noteLink };
    }
    this.tick();
  }

  private tick(): void {
    if (!this.statusBarItem) return;
    if (!this.activeSession) {
      this.statusBarItem.setText('');
      return;
    }

    const elapsedMs = Date.now() - parseDateTime(this.activeSession.start).getTime();
    this.statusBarItem.setText(`⏱ ${this.activeSession.noteLink} ${formatElapsed(elapsedMs)}`);
  }
}
