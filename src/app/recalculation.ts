import { aggregateNotesByResolver, dailyMinutesOf } from '../core/aggregate';
import { applyReconcile, isReconcileNoop } from '../core/frontmatter';
import {
  countOpenEntries,
  entriesOf,
  hasEntryRow,
  logRewriteFor,
  LogRow,
  serializeLogRows,
  sortEntriesDescending,
  TimeLogEntry,
} from '../core/log';
import { RecalculateSummary, recalculateSummaryDetail } from '../core/recalculate';
import type { TimeTrackerSettings } from '../core/settings';
import { PluginDisposedError } from './operation-runner';
import type { LogStore, NoteRef, NoteResolverFactory, Notifier, TaskNoteStore } from './ports';

export interface RecalculateOptions {
  /** 読み込み済みのログ。省略するとログファイルを読み直す。 */
  preloaded?: { ref: NoteRef; content: string; rows: LogRow[] };
  /** 完了を Notice で通知する。 */
  notify?: boolean;
  rewriteLog?: boolean;
}

type ActualHoursReconcileResult = 'updated' | 'unchanged' | 'failed';

export interface RecalculationDeps {
  logStore: LogStore;
  taskNotes: TaskNoteStore;
  resolvers: NoteResolverFactory;
  notifier: Notifier;
  getSettings: () => TimeTrackerSettings;
  isDisposed: () => boolean;
  /** 読み込んだログのエントリを、計測中セッションの表示へ反映する。 */
  refreshActiveSession: (entries: TimeLogEntry[]) => void;
  /** ログ全文が変わった後に、操作履歴（undo・redo）を空にする。 */
  resetHistories: () => void;
}

/**
 * ログ（正本）から frontmatter の派生値（累計・日別内訳）を再計算するユースケース。
 * 呼び出し元は OperationRunner の中で呼び、他のログ操作と直列に実行する。
 */
export class Recalculation {
  constructor(private readonly deps: RecalculationDeps) {}

  /** 複数端末からのほぼ同時開始や手修正で未終了行が増えた状態を通知する（spec 2.2）。 */
  warnIfMultipleOpenEntries(entries: TimeLogEntry[]): void {
    if (countOpenEntries(entries) >= 2) {
      this.deps.notifier.notify(
        `⚠️ 未終了のセッションが複数あります。${this.deps.getSettings().logFilePath} を確認してください`,
      );
    }
  }

  /**
   * rewriteLog は、呼び出し元が「現在の設定に確定したログファイル」を扱っている場合だけ true にする
   * （自動再計算・「累計を再計算」コマンド）。設定タブのログファイルパス入力は1文字ごとに
   * refreshFromLogFile → recalculateAll を呼ぶため、確定前の入力途中でも既存ノートを解決してしまう。
   * エントリ行が1件も無いファイルを除外するガード（logRewriteFor）だけでは、たまたま解決先が
   * テーブル行を含む既存ノートだった場合の巻き添え書き換えを防げない。rewriteLog を既定 false にし、
   * 未確定の入力からは呼ばれない経路にだけ明示的に true を渡すことで、この巻き添えを構造的に防ぐ。
   */
  async recalculateAll(options: RecalculateOptions = {}): Promise<RecalculateSummary> {
    const { logStore, taskNotes, resolvers, notifier } = this.deps;
    const { preloaded, notify = false, rewriteLog = false } = options;
    const { ref: logFile, content, rows } = preloaded ?? (await logStore.read());
    // 明細ログが唯一の正本なので、派生値である frontmatter より先にログ本体を正規形へそろえる
    // （手修正で分列だけ古くなっている場合など）。差分が無ければ書き込みは走らない。
    // rows は開始・終了から分をすでに再計算済み（parseEntryCells）のため、書き戻しに失敗しても
    // 以降の集計・frontmatter反映は正しい値のまま続行できる。再計算をノート単位で失敗分離する
    // 方針に合わせ、書き戻し失敗で全体を止めない。
    const rewrite = rewriteLog ? logRewriteFor(content, rows) : null;
    let logRewriteFailed = false;
    if (rewrite !== null) {
      try {
        await logStore.writeContent(logFile, rewrite);
      } catch (error) {
        // 通常の書き戻し失敗は握りつぶして以降のfrontmatter再計算へ進む（上記の方針）。
        // ただし PluginDisposedError はここで吸収せず再throwする。個々のfrontmatter書き込みが
        // 本当に安全かをこの経路ごとに判断するのではなく、「disposed 後はこれ以上vaultへ書き込ま
        // ない」という単純な方針を一貫させ、判断ミスによる事故を避けるため。
        if (error instanceof PluginDisposedError) throw error;
        logRewriteFailed = true;
        console.error('Time tracker: failed to rewrite the log to its normalized form', error);
      }
    }

    const resolver = resolvers.create(logFile);
    const entries = entriesOf(rows);
    const aggregated = aggregateNotesByResolver(
      entries,
      resolver,
      this.deps.getSettings().dailyMinutesEnabled,
    );

    const currentNotePaths = new Set<string>();
    let updatedCount = 0;
    let resetCount = 0;
    let unresolvedCount = 0;
    let failedCount = 0;
    for (const [noteLink, hours] of aggregated.totals) {
      const noteFile = resolver.resolveFile(noteLink);
      if (!noteFile) {
        unresolvedCount += 1;
        continue;
      }
      currentNotePaths.add(noteFile.path);
      const daily = dailyMinutesOf(aggregated, noteLink);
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
      for (const file of taskNotes.listMarkdown()) {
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

    this.deps.refreshActiveSession(entries);

    const summary: RecalculateSummary = {
      updatedCount,
      resetCount,
      unresolvedCount,
      failedCount,
      logRewriteFailed,
    };

    if (notify) {
      notifier.notify(
        `累計を再計算しました（更新 ${updatedCount}件、0へ戻した ${resetCount}件${recalculateSummaryDetail(summary)}）`,
      );
    }

    return summary;
  }

  /**
   * エントリ行を開始時刻の降順へ並べ替える（spec 2.6）。並べ替え自体は集計に影響しない（合計は
   * 順序に依存しない）が、書き込み後は必ず recalculateAll を通す。デバウンス待機中の手修正
   * （例: 別行の終了時刻の書き換え）がこの書き込みの modify イベントに巻き込まれて
   * デバウンスが1本化されると、後続の自動再計算は自己書き込みの目印と内容が一致して
   * 自分の書き込みとみなされスキップされてしまい、その手修正の反映が取りこぼされるため
   * （spec 2.2 の自動再計算とは別に、ここで先取りして反映しておく）。
   * logStore.writeContent を直接使い、未終了行の重複通知を伴う write を経由しないのは、続く
   * recalculateAll が warnIfMultipleOpenEntries と refreshActiveSession を行うため、二重に
   * 呼ばないようにするため（`累計を再計算` コマンド・redo のフォールバック経路と同じ形）。
   * ログ全文が変わり操作前後ログとの照合が成立しなくなるため、操作スタック・Redo履歴は
   * 消去する（このコマンド自体は「直前の操作を取り消す」では戻せない）。
   */
  async sortLogDescending(): Promise<void> {
    const { logStore, notifier } = this.deps;
    const { ref: logFile, content, rows } = await logStore.read();
    // エントリ行が1件も無いファイルは対象外にする。logFilePath の設定ミスでログ以外の
    // ノートを指していた場合に、その中身を表として書き換えてしまう事故を防ぐ（logRewriteFor と同じガード）。
    if (!hasEntryRow(rows)) {
      notifier.notify('並べ替える行がありません');
      return;
    }

    const sorted = sortEntriesDescending(rows);
    const after = serializeLogRows(sorted);
    if (after === content) {
      notifier.notify('すでに新しい順です');
      return;
    }

    await logStore.writeContent(logFile, after);
    const summary = await this.recalculateAll({
      preloaded: { ref: logFile, content: after, rows: sorted },
    });
    this.deps.resetHistories();

    notifier.notify(
      `${entriesOf(sorted).length}行を新しい順に並べ替えました${recalculateSummaryDetail(summary)}`,
    );
  }

  /**
   * ファイル監視からの再計算。`vault.modify` は自分の書き込みでも modify イベントを発火させるため、
   * 素通しにすると全コマンドがフル再計算（全行のパース・リンク解決・ボルト全走査）を1回ずつ余分に招く。
   * 自分が書いた内容そのものならコマンド側で frontmatter を更新済みなので何もしない。
   * 1文字でも違えば再計算するので、手修正や他端末からの同期は取りこぼさない。
   *
   * isCurrent は、この再計算のきっかけとなった modify イベントがまだ有効か（呼び出し元が持つ
   * 設定の世代と一致するか）を返す。デバウンス待機中・キュー待機中に設定（特にログファイルのパス）が
   * 変わると、実行時点のログファイルのパスは元のイベントとは無関係なファイルを指し得るため、
   * logStore.read の前後（await をまたいだ直後）で確認し、無効なら安全側でこの回を中止する。
   */
  async recalculateFromWatcher(isCurrent: () => boolean): Promise<void> {
    if (!isCurrent()) return;
    const { ref, content, rows } = await this.deps.logStore.read();
    if (!isCurrent()) return;
    // 自己書き込みの目印は監視イベント1回ぶんで使い切る（consumeOwnWrite）。残したままにすると、
    // 手修正のあとエディタの取り消しや他端末からの同期で同じ内容へ戻ったときに自分の書き込みと
    // 誤認し、frontmatter が手修正時点の値のまま取り残される。
    if (this.deps.logStore.consumeOwnWrite(ref.path, content)) return;
    await this.recalculateAll({ preloaded: { ref, content, rows }, rewriteLog: true });
  }

  /**
   * 再計算時の actual_workload・daily_minutes 同期。更新判定は metadataCache ではなく
   * 読み出した内容と processFrontMatter のコールバック内のライブの値で行う（判定は
   * core/frontmatter.ts の isReconcileNoop・applyReconcile）。移行直後や他端末からの同期の
   * 反映直後はキャッシュがファイルの内容と一致しないことがあるため、キャッシュを根拠に更新を省略しない。
   * 2プロパティとも変更が無ければ processFrontMatter 自体を呼ばず、変更があれば
   * 1回の processFrontMatter で両方を書く（ノートを2回書かない）。
   */
  private async reconcileActualHours(
    file: NoteRef,
    expectedHours: number | null,
    expectedDaily: string[] | null,
  ): Promise<ActualHoursReconcileResult> {
    const { taskNotes, isDisposed, getSettings } = this.deps;
    // recalculateAll はこの関数をノート単位でループ呼び出しする（vault全体走査を含み得るため
    // 長時間かかることがある）。ループの合間に unload されても次のノートで検知できるよう、
    // 呼び出しのたびに確認する。
    if (isDisposed()) throw new PluginDisposedError();
    try {
      const content = await taskNotes.readContent(file);
      if (isReconcileNoop(content, getSettings(), expectedHours, expectedDaily)) {
        return 'unchanged';
      }

      // vault.read の await をまたいだ後に unload された場合をここで検知する。冒頭のチェック
      // だけでは、read中に disposed になったケースを見逃し、古いインスタンスのまま
      // processFrontMatter が実行されてしまう（VaultLogStore.writeContent の await 後チェックと同じ理由）。
      if (isDisposed()) throw new PluginDisposedError();

      let result: ActualHoursReconcileResult = 'unchanged';
      await taskNotes.mutate(file, (frontmatter) => {
        if (applyReconcile(frontmatter, getSettings(), expectedHours, expectedDaily)) {
          result = 'updated';
        }
      });
      return result;
    } catch (error) {
      // disposed 後は一律で書き込みを止める方針（recalculateAll の rewrite 部分と同じ）
      // に合わせ、PluginDisposedError だけは「失敗」として握りつぶさず再送出する。
      if (error instanceof PluginDisposedError) throw error;
      console.error(`Time tracker: failed to reconcile ${file.path}`, error);
      return 'failed';
    }
  }
}
