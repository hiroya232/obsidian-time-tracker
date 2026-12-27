import fs from 'node:fs';
import path from 'node:path';
import { isDeepStrictEqual } from 'node:util';
import { parseDocument } from 'yaml';
import type { LogStore, NoteRef, NoteResolverFactory, Notifier, TaskNoteStore } from '../app/ports';
import {
  createLinkResolver,
  createVaultFileFallback,
  type LinkResolver,
} from '../core/link-resolver';
import { type LogRow, type NormalizedLog, parseLogRows, serializeLogRows } from '../core/log';

const FRONTMATTER_PATTERN = /^---\r?\n(?:([\s\S]*?)\r?\n)?---(?:\r?\n|$)/;

export function noteRefOf(vaultPath: string): NoteRef {
  return { path: vaultPath, basename: path.posix.basename(vaultPath).replace(/\.md$/i, '') };
}

/** vault 内の Markdown ノートを列挙する。Obsidian と同じく、`.` で始まるフォルダは vault に含めない。 */
function listMarkdownPaths(root: string, dir = ''): string[] {
  const paths: string[] = [];
  for (const entry of fs.readdirSync(path.join(root, dir), { withFileTypes: true })) {
    if (entry.name.startsWith('.')) continue;
    const child = dir === '' ? entry.name : `${dir}/${entry.name}`;
    if (entry.isDirectory()) paths.push(...listMarkdownPaths(root, child));
    else if (entry.isFile() && /\.md$/i.test(entry.name)) paths.push(child);
  }
  return paths;
}

export class NodeLogStore implements LogStore {
  constructor(
    private readonly vaultRoot: string,
    private readonly logFilePath: string,
  ) {}

  async read(): Promise<{ ref: NoteRef; content: string; rows: LogRow[] }> {
    const absolute = path.join(this.vaultRoot, this.logFilePath);
    if (!fs.existsSync(absolute)) {
      throw new Error(
        `ログが見つかりません: ${this.logFilePath}（vault を同期中なら完了を待って再実行してください。初めて使う場合は、Obsidian でプラグインを有効にするとログが作られます）`,
      );
    }
    const content = fs.readFileSync(absolute, 'utf8');
    return { ref: noteRefOf(this.logFilePath), content, rows: parseLogRows(content) };
  }

  async write(ref: NoteRef, rows: LogRow[]): Promise<void> {
    await this.writeContent(ref, serializeLogRows(rows));
  }

  async writeContent(ref: NoteRef, content: NormalizedLog): Promise<void> {
    fs.writeFileSync(path.join(this.vaultRoot, ref.path), content);
  }

  // CLI はファイル監視を持たないため、自分の書き込みを見分ける必要がない。
  consumeOwnWrite(): boolean {
    return false;
  }

  resetOwnWrite(): void {}
}

export class NodeTaskNoteStore implements TaskNoteStore {
  /** CLI は1操作で終わり、その間にノートは増減しないため、vault の走査は1回で済ませる。 */
  private markdown: NoteRef[] | null = null;

  constructor(private readonly vaultRoot: string) {}

  get(vaultPath: string): NoteRef | null {
    const stat = fs.statSync(path.join(this.vaultRoot, vaultPath), { throwIfNoEntry: false });
    return /\.md$/i.test(vaultPath) && stat?.isFile() ? noteRefOf(vaultPath) : null;
  }

  async readContent(ref: NoteRef): Promise<string> {
    return fs.readFileSync(path.join(this.vaultRoot, ref.path), 'utf8');
  }

  /**
   * processFrontMatter と同じく、fn にライブの frontmatter を渡して書き戻す。
   * 変わったキーだけを YAML の文書へ反映し、他の行の書式とコメントを保つ。
   */
  async mutate(ref: NoteRef, fn: (frontmatter: Record<string, unknown>) => void): Promise<void> {
    const absolute = path.join(this.vaultRoot, ref.path);
    const content = fs.readFileSync(absolute, 'utf8');
    const match = FRONTMATTER_PATTERN.exec(content);
    const document = parseDocument(match?.[1] ?? '');
    const before = (document.toJS() ?? {}) as Record<string, unknown>;
    const after = structuredClone(before);
    fn(after);

    let changed = false;
    for (const key of Object.keys(before)) {
      if (key in after) continue;
      document.delete(key);
      changed = true;
    }
    for (const [key, value] of Object.entries(after)) {
      if (isDeepStrictEqual(before[key], value)) continue;
      document.set(key, value);
      changed = true;
    }
    if (!changed) return;

    // Obsidian の書式に合わせ、空の値は `key:` と書き、長い値を折り返さない。
    const yaml = document.toString({ nullStr: '', lineWidth: 0 });
    const body = match ? content.slice(match[0].length) : content;
    fs.writeFileSync(absolute, `---\n${yaml}---\n${body}`);
  }

  listMarkdown(): NoteRef[] {
    this.markdown ??= listMarkdownPaths(this.vaultRoot).map(noteRefOf);
    return this.markdown;
  }
}

export class NodeNoteResolverFactory implements NoteResolverFactory {
  constructor(private readonly taskNotes: TaskNoteStore) {}

  create(logRef: NoteRef): LinkResolver<NoteRef> {
    const files = this.taskNotes.listMarkdown();
    const basenameCounts = new Map<string, number>();
    for (const file of files) {
      basenameCounts.set(file.basename, (basenameCounts.get(file.basename) ?? 0) + 1);
    }
    return createLinkResolver<NoteRef>({
      resolve: createVaultFileFallback(files, logRef.path),
      // Obsidian の fileToLinktext と同じく、basename が vault 内で一意ならそれを、重複すればフルパスを使う。
      linktext: (file) =>
        basenameCounts.get(file.basename) === 1 ? file.basename : file.path.replace(/\.md$/i, ''),
    });
  }
}

export class ConsoleNotifier implements Notifier {
  notify(message: string): void {
    console.log(message);
  }
}
