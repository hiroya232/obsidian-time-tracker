import type { LinkResolver } from '../core/link-resolver';
import type { LogRow, NormalizedLog } from '../core/log';

/** ノートを指す値。`TFile` を app へ持ち込まないため、必要な属性だけを持つ。 */
export interface NoteRef {
  path: string;
  basename: string;
}

/**
 * 明細ログの読み書き。直列化はしない（操作単位の直列化は OperationRunner の責務）。
 * 書き込み前に disposed を確認し、unload 後なら PluginDisposedError を投げる。
 */
export interface LogStore {
  /** ログを読む。設定されたパスにログが無ければ空のログを作る。 */
  read(): Promise<{ ref: NoteRef; content: string; rows: LogRow[] }>;
  /**
   * ref が指すログへ書き込む。書き込み先を read で得た ref に固定するのは、操作の途中で
   * ログのパス設定が変わっても、読んだ内容を別のファイルへ書かないため。
   */
  write(ref: NoteRef, rows: LogRow[]): Promise<void>;
  writeContent(ref: NoteRef, content: NormalizedLog): Promise<void>;
  /**
   * ファイル監視で読んだ内容が、自分の直近の書き込みと同じか。目印は1回の判定で使い切る。
   * パスも突き合わせるのは、ログのパス変更と競合して別ファイルの内容と一致した場合に
   * 自分の書き込みと誤認しないため。
   */
  consumeOwnWrite(path: string, content: string): boolean;
  resetOwnWrite(): void;
}

/** タスクノート（およびログを含む vault 内のノート）の読み書き。 */
export interface TaskNoteStore {
  /** path のノートを返す。存在しない、またはノートでなければ null。 */
  get(path: string): NoteRef | null;
  readContent(ref: NoteRef): Promise<string>;
  /** processFrontMatter の薄いラッパ。fn にはライブの frontmatter が渡る。 */
  mutate(ref: NoteRef, fn: (frontmatter: Record<string, unknown>) => void): Promise<void>;
  listMarkdown(): NoteRef[];
}

/** ログ内のリンク表記を解決する LinkResolver を、コマンド1回ごとに作る。 */
export interface NoteResolverFactory {
  create(logRef: NoteRef): LinkResolver<NoteRef>;
}

export interface Notifier {
  notify(message: string): void;
}
