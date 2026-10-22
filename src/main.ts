import { MarkdownView, Plugin } from 'obsidian';
import { entriesOf, type TimeLogEntry } from './core/log';
import { DEFAULT_SETTINGS, type TimeTrackerSettings } from './core/settings';
import { History } from './app/history';
import { OperationRunner, PluginDisposedError } from './app/operation-runner';
import type { LogStore, NoteRef, Notifier } from './app/ports';
import { Recalculation } from './app/recalculation';
import { Tracking } from './app/tracking';
import { NoticeNotifier } from './adapters/notice-notifier';
import { toNoteRef } from './adapters/note-ref';
import { ObsidianNoteResolverFactory } from './adapters/obsidian-note-resolver';
import { VaultTaskNoteStore } from './adapters/task-note-store';
import { VaultLogStore } from './adapters/vault-log-store';
import { TimeTrackerSettingTab } from './ui/settings-tab';
import { StatusBar } from './ui/status-bar';
import { ViewModeController } from './ui/view-mode-controller';

const DEBOUNCE_MS = 4000;

export default class TimeTrackerPlugin extends Plugin {
  settings!: TimeTrackerSettings;
  private statusBar!: StatusBar;
  private debounceTimeoutId: number | null = null;
  private readonly viewModeController = new ViewModeController({
    getActiveMarkdownView: () => this.app.workspace.getActiveViewOfType(MarkdownView),
    isDisposed: () => this.runner.isDisposed(),
    getSettings: () => this.settings,
  });
  /** start/stop/complete/undo/redo/recalculate はログの読み取り→書き込みを行うため、直列化しないと競合状態で片方の書き込みが失われる。 */
  private readonly runner = new OperationRunner();
  private logStore!: LogStore;
  private notifier!: Notifier;
  private recalculation!: Recalculation;
  private history!: History;
  private tracking!: Tracking;
  /**
   * invalidateLogFileWatch() で1つ進める世代カウンタ。
   * ファイル監視の再計算は待機中もこの世代を持ち回り、Recalculation.recalculateFromWatcher が
   * ログの読み込みの前後で現在の世代との一致を確認する。
   * 一致しなければ、待機中にログファイルのパスが変わり、this.settings.logFilePath が
   * 元の modify イベントとは無関係なファイルを指し得るため、その回の再計算（ログの書き戻しを含む）を中止する。
   */
  private settingsGeneration = 0;

  async onload(): Promise<void> {
    this.notifier = new NoticeNotifier();
    this.logStore = new VaultLogStore({
      vault: this.app.vault,
      getLogFilePath: () => this.settings.logFilePath,
      isDisposed: () => this.runner.isDisposed(),
    });
    const taskNotes = new VaultTaskNoteStore({
      vault: this.app.vault,
      fileManager: this.app.fileManager,
    });
    const resolvers = new ObsidianNoteResolverFactory({
      vault: this.app.vault,
      metadataCache: this.app.metadataCache,
    });
    const refreshActiveSession = (entries: TimeLogEntry[]): void => this.statusBar.refresh(entries);
    this.recalculation = new Recalculation({
      logStore: this.logStore,
      taskNotes,
      resolvers,
      notifier: this.notifier,
      getSettings: () => this.settings,
      isDisposed: () => this.runner.isDisposed(),
      refreshActiveSession,
      resetHistories: () => this.history.reset(),
    });
    this.history = new History({
      logStore: this.logStore,
      taskNotes,
      resolvers,
      notifier: this.notifier,
      recalculation: this.recalculation,
      getSettings: () => this.settings,
      refreshActiveSession,
      now: () => new Date(),
    });
    this.tracking = new Tracking({
      logStore: this.logStore,
      taskNotes,
      resolvers,
      notifier: this.notifier,
      recalculation: this.recalculation,
      history: this.history,
      getSettings: () => this.settings,
      now: () => new Date(),
      onEntriesChanged: refreshActiveSession,
    });

    await this.loadSettings();

    const statusBarItem = this.addStatusBarItem();
    this.statusBar = new StatusBar(statusBarItem, () => new Date());
    this.registerDomEvent(statusBarItem, 'click', () => {
      this.runUserOperation(() => this.tracking.stop());
    });

    this.addRibbonIcon('timer', '計測の開始/停止を切り替え', () => {
      // 判定自体をキュー内で行う。キュー外で判定すると連打時に直前の操作の完了を待たずに
      // 両方が計測中でないと見えてしまい、開始が二重に積まれる。
      this.runUserOperation(() =>
        this.statusBar.isTracking() ? this.tracking.stop() : this.startActiveNote(),
      );
    });

    this.addCommand({
      id: 'start-tracking',
      name: '計測を開始',
      callback: () => this.runUserOperation(() => this.startActiveNote()),
    });
    this.addCommand({
      id: 'stop-tracking',
      name: '計測を停止',
      callback: () => this.runUserOperation(() => this.tracking.stop()),
    });
    this.addCommand({
      id: 'complete-task',
      name: 'タスクを完了',
      callback: () => this.runUserOperation(() => this.completeActiveNote()),
    });
    this.addCommand({
      id: 'undo-last-operation',
      name: 'Undo - 直前の操作を取り消す',
      callback: () => this.runUserOperation(() => this.history.undo()),
    });
    this.addCommand({
      id: 'redo-last-undo',
      name: 'Redo - 取り消した操作をやり直す',
      callback: () => this.runUserOperation(() => this.history.redo()),
    });
    this.addCommand({
      id: 'recalculate-totals',
      name: '累計を再計算',
      callback: () =>
        this.runUserOperation(() =>
          this.recalculation.recalculateAll({ notify: true, rewriteLog: true }),
        ),
    });
    this.addCommand({
      id: 'sort-log-descending',
      name: 'ログを新しい順に並べ替える',
      callback: () => this.runUserOperation(() => this.recalculation.sortLogDescending()),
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
        this.viewModeController.onFileOpen(file?.path);
      }),
    );

    this.registerInterval(window.setInterval(() => this.statusBar.tick(), 1000));

    // vault起動直後はファイルインデックスが未確定で、getAbstractFileByPath が実在する
    // ログファイルを見つけられず vault.create が「File already exists」で失敗することがある。
    // 初期読み込みを直列化キューの先頭で実行し、layout ready 前に発火したコマンドも完了を待たせる。
    // await 中に unload された場合は disposed フラグで以降の処理を中止する。
    const layoutReady = new Promise<void>((resolve) => {
      this.app.workspace.onLayoutReady(() => resolve());
    });
    void this.runner
      .enqueue(async () => {
        await layoutReady;
        if (this.runner.isDisposed()) return;
        const { rows } = await this.logStore.read();
        if (this.runner.isDisposed()) return;
        this.statusBar.refresh(entriesOf(rows));
        // 有効化・再読み込み時点でログが既にアクティブな場合、file-open は発火しないため直接確認する（docs/spec.md 基準53）。
        this.viewModeController.initialize(this.app.workspace.getActiveFile()?.path ?? null);
      })
      .catch((error: unknown) => {
        console.error('Time tracker: failed to read the initial log state', error);
      });
  }

  onunload(): void {
    this.runner.dispose();
    this.clearDebounce();
    this.viewModeController.dispose();
    this.history.reset();
    this.logStore.resetOwnWrite();
  }

  private async loadSettings(): Promise<void> {
    const loaded = (await this.loadData()) as Partial<TimeTrackerSettings> | null;
    this.settings = Object.assign({}, DEFAULT_SETTINGS, loaded);
  }

  async saveSettings(): Promise<void> {
    await this.saveData(this.settings);
  }

  /** 設定タブでログファイルのパスを変更した直後に、新しいログの内容へ累計と計測状態を追随させる。 */
  refreshFromLogFile(): void {
    this.runUserOperation(() => this.recalculation.recalculateAll());
  }

  private clearDebounce(): void {
    if (this.debounceTimeoutId !== null) {
      window.clearTimeout(this.debounceTimeoutId);
      this.debounceTimeoutId = null;
    }
  }

  invalidateUndoSnapshot(): void {
    this.history.reset();
    // ログファイルのパスが変わると、覚えている書き込み内容は別ファイルのものになる。
    // 取りこぼしを避けるため、設定変更時はスキップ判定の材料も捨てる。
    this.logStore.resetOwnWrite();
  }

  /**
   * ログファイルのパス設定が変わったときだけ呼ぶ。
   * 保留中の自動再計算タイマーとキュー投入済みのファイル監視タスクは変更前のパスを前提にしているため、
   * 世代を進めて中止させ、タイマーも破棄する（settingsGeneration 参照）。
   * それ以外の設定変更で呼ぶと、無関係なログ編集の保留中の自動再計算まで失われる。
   */
  private invalidateLogFileWatch(): void {
    this.settingsGeneration += 1;
    this.clearDebounce();
  }

  /** 設定タブでログファイルのパスを変更した直後に呼ぶ。履歴・自己書き込みの目印と、保留中のファイル監視をまとめて無効にする。 */
  onLogFilePathChanged(): void {
    this.invalidateUndoSnapshot();
    this.invalidateLogFileWatch();
  }

  /** UIから実行した操作の失敗を握りつぶさず、利用者がログやノートの状態を確認できるよう通知する。 */
  private runUserOperation(operation: () => Promise<unknown>): void {
    void this.runner.enqueue(operation).catch((error: unknown) => {
      // unload に伴う意図的な中断（PluginDisposedError）は利用者への失敗通知の対象ではない。
      if (error instanceof PluginDisposedError) return;
      console.error('Time Tracker command failed', error);
      this.notifier.notify('Time tracker: 操作に失敗しました。開発者コンソールを確認してください');
    });
  }

  // --- アクティブなノートを対象にする操作 ---

  /** アクティブなファイルを Markdown ノートとして返す。無い・Markdown でないときは通知して null を返す。 */
  private activeNote(notMarkdownMessage: string): NoteRef | null {
    const file = this.app.workspace.getActiveFile();
    if (!file) {
      this.notifier.notify('アクティブなノートがありません');
      return null;
    }
    if (file.extension !== 'md') {
      this.notifier.notify(notMarkdownMessage);
      return null;
    }
    return toNoteRef(file);
  }

  private async startActiveNote(): Promise<void> {
    const note = this.activeNote('Markdownノートでのみ計測できます');
    if (note) await this.tracking.start(note);
  }

  private async completeActiveNote(): Promise<void> {
    const note = this.activeNote('Markdownノートでのみ完了できます');
    if (note) await this.tracking.complete(note);
  }

  // --- ログ監視のデバウンス ---

  private scheduleDebouncedRecalc(generation: number): void {
    this.clearDebounce();
    this.debounceTimeoutId = window.setTimeout(() => {
      this.debounceTimeoutId = null;
      void this.runner
        .enqueue(() =>
          this.recalculation.recalculateFromWatcher(() => generation === this.settingsGeneration),
        )
        .catch((error: unknown) => {
          // unload に伴う意図的な中断（PluginDisposedError）は無視する。runUserOperation と違い
          // ユーザー起点のコマンドではないため、それ以外の失敗も Notice は出さず記録のみ行う。
          if (error instanceof PluginDisposedError) return;
          console.error('Time tracker: failed to recalculate from the log watcher', error);
        });
    }, DEBOUNCE_MS);
  }
}
