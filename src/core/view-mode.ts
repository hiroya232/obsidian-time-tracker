/**
 * ログを開いた瞬間にソースモードへ強制切替し、ログから離れたら元の表示モードへ戻す処理（2.5）の
 * 判定ロジック。Obsidian API に依存しない部分だけをここへ切り出し、`src/ui/view-mode-controller.ts`
 * 側は状態の読み書きとタイマー配線に専念する。
 *
 * `file-open` は Obsidian 自身がそのタブの表示モードを確定させる処理（setState/loadFile）より
 * 早く発火する。そのため file-open のハンドラ内で一度だけ状態を書いても、直後に Obsidian が
 * 記憶していた表示モード（Live Preview 等）を再適用して上書きしてしまう。この上書きを検知して
 * 取り返すために、状態が安定するまで短い間隔で確認し直す設計にしている。「目標状態へ寄せて安定を
 * 確認する」というこのループの形は、ログをソースモードへ寄せる場合（強制）にも、ログから離れた
 * タブを元のモードへ戻す場合（復元）にも同じなので、目標状態をパラメータ化している。
 */

/** ソースモード（Live Preview ではない生のソース）を表す表示状態。 */
export const SOURCE_MODE = { mode: 'source', source: true } as const;

/**
 * Live Preview を表す表示状態。ログから離れる際、控えておいた元の表示モード自体がソース
 * モードだった場合（ログを開いたまま Obsidian を再起動した等）のフォールバック先として使う。
 */
export const LIVE_PREVIEW_MODE = { mode: 'source', source: false } as const;

/** 表示モードを表す最小の形。leaf の state から控える・比較する対象はこの2キーだけ。 */
export interface ViewMode {
  readonly mode: unknown;
  readonly source: unknown;
}

/** state から表示モードにあたる部分（mode/source）だけを抜き出す。ログを開く前の値を控える用。 */
export function viewModeOf(state: Record<string, unknown> | null | undefined): ViewMode {
  return { mode: state?.mode, source: state?.source };
}

/**
 * 控えておいた表示モードがソースモードかどうかを判定する。ログを開いたまま離脱前の値を控えた
 * 場合、その値自体がソースモードだと復元してもソースモードに戻ってしまうため、その場合は
 * 呼び出し側で Live Preview へフォールバックする。
 */
export function isSourceMode(mode: ViewMode): boolean {
  return mode.mode === SOURCE_MODE.mode && mode.source === SOURCE_MODE.source;
}

/**
 * state が target の表示モードと一致するかを判定する。Live Preview は `mode:'source'` かつ
 * `source:false`、読み取りビューは `mode:'preview'` なので、2つの値を両方見ないと区別できない。
 */
export function matchesViewMode(
  state: Record<string, unknown> | null | undefined,
  target: ViewMode,
): boolean {
  return state?.mode === target.mode && state?.source === target.source;
}

/** `file` など既存のキーを保ったまま、target の表示モードへ寄せた状態を作る。引数は変更しない。 */
export function viewModeStateFor(
  state: Record<string, unknown> | null | undefined,
  target: ViewMode,
): Record<string, unknown> {
  return { ...(state ?? {}), ...target };
}

/** 1回の file-open に対する再確認の進み具合。 */
export interface SourceModeProgress {
  /** 状態を確認した回数。 */
  readonly attempts: number;
  /** 目標状態を連続で観測できた回数。 */
  readonly stable: number;
}

export interface SourceModeLimits {
  /** 諦めるまでの確認回数。無限ループ防止の上限。 */
  readonly maxAttempts: number;
  /** 確定とみなすまでに必要な、目標状態の連続一致回数。 */
  readonly stableTicks: number;
}

export interface SourceModeStep {
  /** 今回、状態を適用し直すか。 */
  readonly apply: boolean;
  /** 次回の確認を予約するか。false なら打ち切り。 */
  readonly again: boolean;
  /** 次回へ引き継ぐ進み具合。 */
  readonly next: SourceModeProgress;
}

export const INITIAL_VIEW_MODE_PROGRESS: SourceModeProgress = { attempts: 0, stable: 0 };

/**
 * 1回ぶんの観測結果から次の動作を決める。
 *
 * - 初回（`progress.attempts === 0`）は観測結果を信用せず必ず適用する。file-open の時点では
 *   Obsidian側が表示モードをまだ確定させておらず、「すでに目標状態だから何もしない」という
 *   読みが当てにならないため（この読みを信じて早期returnすると、強制すべきモードが適用されないまま終わる）
 * - 目標状態でなければ適用し直す（Obsidian自身の上書きを取り返す）
 * - 目標状態を stableTicks 回連続で観測できたら確定として打ち切る。それ以降は押し戻さない
 *   （「開いた瞬間の1回だけ・非遡及」という既存の設計意図を守るため）
 * - maxAttempts に達したら諦める（無限ループ防止）
 */
export function nextViewModeStep(
  progress: SourceModeProgress,
  matched: boolean,
  limits: SourceModeLimits,
): SourceModeStep {
  const settled = matched && progress.attempts > 0;
  const stable = settled ? progress.stable + 1 : 0;
  const attempts = progress.attempts + 1;
  const done = stable >= limits.stableTicks || attempts >= limits.maxAttempts;
  return { apply: !settled, again: !done, next: { attempts, stable } };
}
