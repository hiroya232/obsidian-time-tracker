/**
 * app のテスト用に、ポート（ports.ts）をメモリ上で実装したもの。テスト以外から import しない
 * （本番のバンドルは main.ts から辿れるファイルだけを含むため、ここは入らない）。
 *
 * 業務判定は持たない。ログの解釈・書式は core の関数をそのまま使い、ここで持つのは I/O の
 * 振る舞い（保存、書き込みの記録、自己書き込みの目印、disposed 後の書き込み拒否）だけ。
 */
import {
  createLinkResolver,
  createVaultFileFallback,
  LinkResolver,
} from '../../core/link-resolver';
import { LogRow, NormalizedLog, parseLogRows, serializeLogRows } from '../../core/log';
import { PluginDisposedError } from '../operation-runner';
import type { LogStore, NoteRef, NoteResolverFactory, Notifier, TaskNoteStore } from '../ports';

/** 書き込みの発生順を、複数のフェイクをまたいで確認するための記録。 */
export type WriteJournal = string[];

export function noteRefOf(path: string): NoteRef {
  const fileName = path.slice(path.lastIndexOf('/') + 1);
  return { path, basename: fileName.replace(/\.md$/, '') };
}

export class InMemoryLogStore implements LogStore {
  /** writeContent で書き込まれた内容（書き込み順）。 */
  readonly writes: string[] = [];
  private lastWritten: { path: string; content: string } | null = null;

  constructor(
    readonly path: string,
    private content: string,
    private readonly options: { isDisposed?: () => boolean; journal?: WriteJournal } = {},
  ) {}

  /** プラグイン以外（手修正・他端末の同期）によるログの変更。自己書き込みの目印は残る。 */
  editExternally(content: string): void {
    this.content = content;
  }

  currentContent(): string {
    return this.content;
  }

  read(): Promise<{ ref: NoteRef; content: string; rows: LogRow[] }> {
    return Promise.resolve({
      ref: noteRefOf(this.path),
      content: this.content,
      rows: parseLogRows(this.content),
    });
  }

  write(ref: NoteRef, rows: LogRow[]): Promise<void> {
    return this.writeContent(ref, serializeLogRows(rows));
  }

  writeContent(ref: NoteRef, content: NormalizedLog): Promise<void> {
    if (this.options.isDisposed?.()) return Promise.reject(new PluginDisposedError());
    this.content = content;
    this.writes.push(content);
    this.options.journal?.push('log');
    this.lastWritten = { path: ref.path, content };
    return Promise.resolve();
  }

  consumeOwnWrite(path: string, content: string): boolean {
    const lastWritten = this.lastWritten;
    this.lastWritten = null;
    return lastWritten !== null && lastWritten.path === path && lastWritten.content === content;
  }

  resetOwnWrite(): void {
    this.lastWritten = null;
  }
}

interface InMemoryNote {
  frontmatter: Record<string, unknown>;
  body: string;
}

function yamlScalar(value: unknown): string {
  return typeof value === 'string' ? value : JSON.stringify(value);
}

/** frontmatter を、Obsidian が書き出すのと同じ形（スカラー、ブロックシーケンス）の YAML にする。 */
function renderNote({ frontmatter, body }: InMemoryNote): string {
  const lines = Object.entries(frontmatter).flatMap(([key, value]) => {
    if (!Array.isArray(value)) return [`${key}: ${yamlScalar(value)}`];
    if (value.length === 0) return [`${key}: []`];
    return [`${key}:`, ...value.map((item) => `  - ${yamlScalar(item)}`)];
  });
  return lines.length === 0 ? body : ['---', ...lines, '---', body].join('\n');
}

export class InMemoryTaskNoteStore implements TaskNoteStore {
  /** mutate が呼ばれたノートの path（呼び出し順）。 */
  readonly mutations: string[] = [];
  /** mutate を失敗させるノートの path（frontmatter の解析・書き込みの失敗を再現する）。 */
  readonly failingPaths = new Set<string>();
  /** 次の mutate を1回だけ失敗させるノートの path（一時的な書き込み失敗を再現する）。失敗したら取り除く。 */
  readonly failingOncePaths = new Set<string>();
  private readonly notes = new Map<string, InMemoryNote>();

  /**
   * logStore を渡すと、そのログファイルを vault 内のノートとして扱う（get・readContent・listMarkdown に現れ、
   * 内容は logStore の現在の内容と常に一致する）。省略した場合、ログファイルは vault に存在しない。
   */
  constructor(
    private readonly options: { journal?: WriteJournal; logStore?: InMemoryLogStore } = {},
  ) {}

  add(path: string, frontmatter: Record<string, unknown> = {}, body = '本文\n'): NoteRef {
    this.notes.set(path, { frontmatter: structuredClone(frontmatter), body });
    return noteRefOf(path);
  }

  /** ノートの現在の frontmatter（コピー）。 */
  frontmatterOf(path: string): Record<string, unknown> {
    return structuredClone(this.requireNote(path).frontmatter);
  }

  get(path: string): NoteRef | null {
    return this.notes.has(path) || this.isLog(path) ? noteRefOf(path) : null;
  }

  readContent(ref: NoteRef): Promise<string> {
    const { logStore } = this.options;
    if (logStore && logStore.path === ref.path) return Promise.resolve(logStore.currentContent());
    return Promise.resolve(renderNote(this.requireNote(ref.path)));
  }

  /** processFrontMatter と同じく、コールバックが正常終了したときだけ変更を確定する。 */
  mutate(ref: NoteRef, fn: (frontmatter: Record<string, unknown>) => void): Promise<void> {
    if (this.failingPaths.has(ref.path) || this.failingOncePaths.delete(ref.path)) {
      return Promise.reject(new Error(`mutate failed: ${ref.path}`));
    }
    const note = this.requireNote(ref.path);
    const draft = structuredClone(note.frontmatter);
    fn(draft);
    note.frontmatter = draft;
    this.mutations.push(ref.path);
    this.options.journal?.push(`note:${ref.path}`);
    return Promise.resolve();
  }

  listMarkdown(): NoteRef[] {
    const paths = [...this.notes.keys()];
    if (this.options.logStore) paths.push(this.options.logStore.path);
    return paths.map(noteRefOf);
  }

  private isLog(path: string): boolean {
    return this.options.logStore?.path === path;
  }

  private requireNote(path: string): InMemoryNote {
    const note = this.notes.get(path);
    if (note === undefined) throw new Error(`note not found: ${path}`);
    return note;
  }
}

/** ログ内のリンクを、ノートの basename または path で一意に解決する（core の vault フォールバックそのまま）。 */
export class InMemoryNoteResolverFactory implements NoteResolverFactory {
  constructor(private readonly taskNotes: TaskNoteStore) {}

  create(logRef: NoteRef): LinkResolver<NoteRef> {
    return createLinkResolver<NoteRef>({
      resolve: createVaultFileFallback(this.taskNotes.listMarkdown(), logRef.path),
      linktext: (ref) => ref.basename,
    });
  }
}

export class RecordingNotifier implements Notifier {
  readonly messages: string[] = [];

  notify(message: string): void {
    this.messages.push(message);
  }
}
