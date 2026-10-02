import type { MarkdownView, WorkspaceLeaf } from 'obsidian';
import type { TimeTrackerSettings } from '../core/settings';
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
} from '../core/view-mode';

/**
 * 目標の表示モード（ログをソースモードへ寄せる強制、またはログから離れたタブを元へ戻す復元）が
 * 保たれているかを確認し直す間隔。Obsidian自身が leaf の表示モードを確定させる処理は非同期で、
 * 巨大なログの描画中はメインスレッドが詰まって実時間より遅れて進むため、固定の待ち時間ではなく
 * 「メインスレッドが空いた回数」として扱う（src/core/view-mode.ts 冒頭コメント）。
 */
const SOURCE_MODE_RETRY_INTERVAL_MS = 100;

/**
 * maxAttempts は諦めるまでの上限（約2.5秒ぶん）で、通常はここまで使わない。
 * stableTicks は確定とみなす連続一致回数（約0.5秒）。人が手動でモードを切り替えるより
 * 十分短いため、確定後に利用者が別のモードへ切り替えても押し戻さない（docs/spec.md 2.5）。
 * 実機で足りないと分かった場合はこの2値だけを見直せばよい。強制・復元の両方で共用する。
 */
const SOURCE_MODE_LIMITS: SourceModeLimits = { maxAttempts: 25, stableTicks: 5 };

export interface ViewModeControllerDeps {
  /** アクティブなビューが MarkdownView ならそれを返す。そうでなければ null。 */
  getActiveMarkdownView: () => MarkdownView | null;
  /** プラグインが unload 済みか。 */
  isDisposed: () => boolean;
  getSettings: () => Pick<TimeTrackerSettings, 'logFilePath' | 'openLogInSourceMode'>;
}

/** 目標の表示モードを保つための再確認1回ぶん（強制または復元）。 */
interface ActiveEnforcement {
  /** 再確認中の対象パス。file-open の多重発火での二重起動を防ぐ。 */
  path: string;
  /** 再確認の目的。ログをソースモードへ寄せる(force)か、ログから離れたタブを元へ戻す(restore)か。 */
  intent: 'force' | 'restore';
  /** 次回の再確認の予約。確認を実行している間など、予約が無いときは null。 */
  timeoutId: number | null;
}

/**
 * ログを開いたときのソースモード強制と、ログから離れたタブの表示モード復元（docs/spec.md 2.5）。
 * 判定ロジックは src/core/view-mode.ts に置き、ここは状態の読み書きとタイマー配線を担う。
 */
export class ViewModeController {
  /** 再確認が走っていなければ null。unload時と、対象から外れた時点で破棄する。 */
  private active: ActiveEnforcement | null = null;
  /**
   * ログを開く直前、そのタブが表示していた表示モード。ログから離れた最初の1回だけ元へ戻す
   * ために持つ。leaf は「どのタブから離れたか」の照合に使う（別タブへ移った場合は復元しない）。
   */
  private beforeLog: { leaf: WorkspaceLeaf; mode: ViewMode } | null = null;
  /**
   * 直前にアクティブだったファイルのパス。file-open のたびに更新し、同じパスへの「開く」
   * イベントは開き直しとして扱わない（docs/spec.md 2.5「確定後の非遡及」）。表示モードの手動
   * 切替が Obsidian 内部の file-open を再発火させても、対象ファイルが変わっていなければ確認
   * ウィンドウを開始しないことで、確定後に押し戻す事故を防ぐ（Obsidian 側の再発火の有無に
   * 実装を依存させないため）。
   */
  private lastActiveFilePath: string | null = null;

  constructor(private readonly deps: ViewModeControllerDeps) {}

  /**
   * layout ready 後に、その時点のアクティブファイルを確認する。有効化・再読み込み時点で対象
   * ログが既にアクティブタブの場合、以後 file-open が発火しないため（docs/spec.md 基準53）。
   * lastActiveFilePath もここで確定させる。onFileOpen を経由しないこの経路の後に同じファイルへの
   * file-open が発火しても、開き直しとして誤って再度強制されないようにするため。
   */
  initialize(activePath: string | null): void {
    this.lastActiveFilePath = activePath;
    this.maybeStartForcingSourceMode(activePath);
  }

  /**
   * file-open のたびに、ログを開いた場合は強制、ログ以外を開いた場合は直前に控えた表示
   * モードへの復元を試みる（docs/spec.md 2.5、基準56）。
   *
   * ログを開いたタブでそのまま別ノートへ移動すると、Obsidian は表示モードをタブ（leaf）単位で
   * 保持しているため、強制したソースモードがそのまま引き継がれてしまう。プラグインが別ファイルへ
   * 書き込んでいるわけではなく、Obsidian 自身の標準挙動（実機の workspace.json で確認済み）。
   */
  onFileOpen(path: string | null | undefined): void {
    const normalizedPath = path ?? null;
    // 直前と同じファイルへの「開く」は開き直しとして扱わない（lastActiveFilePath のコメント参照）。
    // setState や手動でのビューモード切替が file-open を再発火させても、ここで打ち切ることで
    // 確認ウィンドウ確定後の押し戻しを防ぐ。
    const isReopen = normalizedPath === this.lastActiveFilePath;
    this.lastActiveFilePath = normalizedPath;
    if (isReopen) return;

    if (normalizedPath === this.deps.getSettings().logFilePath) {
      this.maybeStartForcingSourceMode(normalizedPath);
      return;
    }
    this.maybeRestoreViewModeAfterLog(normalizedPath);
  }

  /** 再確認を止め、控えた表示モードも捨てる。プラグインの unload 時に呼ぶ。 */
  dispose(): void {
    this.cancelRetry();
    this.beforeLog = null;
  }

  /**
   * 対象パスがログファイルと一致する場合だけ startForcingSourceMode を呼ぶ。onFileOpen
   * と、プラグイン初期化時（layout ready 後）の両方から使う共通の判定ロジック（後者は、
   * 有効化・再読み込み時点で対象ログが既にアクティブタブの場合、以後 file-open が発火しない
   * ため。docs/spec.md 基準53）。
   */
  private maybeStartForcingSourceMode(path: string | null): void {
    const settings = this.deps.getSettings();
    if (!settings.openLogInSourceMode) return;
    if (path !== settings.logFilePath) return;
    // 同じファイルの再確認がすでに走っているなら任せる。setState が file-open を
    // 再発火させても、ここで打ち切ることで再確認が無限に仕切り直されない。
    if (this.active?.path === path && this.active.intent === 'force') return;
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
   * 保たれているかを短い間隔で確認し直し、ずれていれば適用し直す（src/core/view-mode.ts）。
   */
  private startForcingSourceMode(targetPath: string): void {
    this.cancelRetry();
    this.active = { path: targetPath, intent: 'force', timeoutId: null };
    // 新しくログを開くたびに、そのときの元のモードを控え直す（前回の復元が完了しないうちに
    // 再度ログを開いた場合、古い控えのまま復元してしまうのを防ぐ）。
    this.beforeLog = null;
    // 初回はハンドラから同期的に実行する。ここで先に適用しておくことで、
    // 通常時は Live Preview が一瞬も描画されない（受け入れ基準49の体感待ち時間）。
    this.enforceAttempt(INITIAL_VIEW_MODE_PROGRESS);
  }

  /**
   * ログから離れた（ログ以外のファイルが開かれた）ときに、控えておいた表示モードへ戻す。
   * beforeLog が無ければ（まだログを一度も開いていない、既に復元済み、または一度も
   * ソースモードへ切り替わらなかった）何もしない。
   */
  private maybeRestoreViewModeAfterLog(path: string | null): void {
    if (this.beforeLog === null) return;
    if (path === null) return;
    // 同じファイルの再確認がすでに走っているなら任せる（onFileOpen の多重発火対策）。
    if (this.active?.path === path && this.active.intent === 'restore') return;
    this.cancelRetry();
    this.active = { path, intent: 'restore', timeoutId: null };
    this.enforceAttempt(INITIAL_VIEW_MODE_PROGRESS);
  }

  /** 予約中の再確認を破棄する。dispose と、対象から外れたときに呼ぶ。beforeLog はここではクリアしない（別タブへ切り替えて戻ってきたときも復元できるようにするため）。 */
  private cancelRetry(): void {
    if (this.active !== null && this.active.timeoutId !== null) {
      window.clearTimeout(this.active.timeoutId);
    }
    this.active = null;
  }

  /**
   * ログを開いた直後にソースモードへ寄せる（force）、またはログから離れたタブを元の表示
   * モードへ戻す（restore）。どちらも「目標状態が保たれているか短い間隔で確認し直し、ずれて
   * いれば適用し直す」という同じループで実現する（src/core/view-mode.ts）。
   */
  private enforceAttempt(progress: SourceModeProgress): void {
    const active = this.active;
    if (active !== null) active.timeoutId = null;
    // unload 済み、または対象が定まっていなければ、再確認を止めて表示モードに触れない（unload 後に Obsidian へ書き込まないため）。
    if (this.deps.isDisposed() || active === null) {
      this.cancelRetry();
      return;
    }
    const { path: targetPath, intent } = active;

    let target: ViewMode;
    let matchesTarget: (view: MarkdownView) => boolean;
    if (intent === 'force') {
      // 待機中に設定が変わったら中止する。ログファイルのパスが変わっていれば
      // targetPath はもうログではない。
      const settings = this.deps.getSettings();
      if (!settings.openLogInSourceMode || settings.logFilePath !== targetPath) {
        this.cancelRetry();
        return;
      }
      target = SOURCE_MODE;
      matchesTarget = (view) => view.file?.path === targetPath;
    } else {
      const beforeLog = this.beforeLog;
      // 復元先の控えが既に無い（前回の再確認で打ち切り済み、またはログを開き直された）。
      if (beforeLog === null) {
        this.cancelRetry();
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
        view.leaf === beforeLog.leaf && view.file?.path !== this.deps.getSettings().logFilePath;
    }

    const view = this.deps.getActiveMarkdownView();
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
    if (intent === 'force' && step.apply && this.beforeLog === null && readyView !== null) {
      this.beforeLog = { leaf: readyView.leaf, mode: viewModeOf(state) };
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
        // （docs/spec.md 2.5「以後そのタブでの表示モード変更には介入しない」、基準62）。
        this.beforeLog = null;
      }
      this.cancelRetry();
      return;
    }

    active.timeoutId = window.setTimeout(
      () => this.enforceAttempt(step.next),
      SOURCE_MODE_RETRY_INTERVAL_MS,
    );
  }
}
