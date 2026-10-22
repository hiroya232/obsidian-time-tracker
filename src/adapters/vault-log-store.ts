import { TFile, type Vault } from 'obsidian';
import { PluginDisposedError } from '../app/operation-runner';
import type { LogStore, NoteRef } from '../app/ports';
import {
  type NormalizedLog,
  parseLogRows,
  serializeLogRows,
  serializeTimeLog,
  type LogRow,
} from '../core/log';
import { fileOfRef, toNoteRef } from './note-ref';

interface VaultLogStoreDeps {
  vault: Vault;
  getLogFilePath: () => string;
  isDisposed: () => boolean;
}

export class VaultLogStore implements LogStore {
  /**
   * プラグイン自身が最後に書き込んだログのパスと全文。ファイル監視による再計算を省けるかの判定に使う。
   * パスも持つのは、ログファイルのパス設定変更直後に変更前のパス宛ての書き込みが遅れて完了しても、
   * 内容が偶然一致しただけで自分の書き込みと見なさないため。
   */
  private lastWrittenLog: { path: string; content: NormalizedLog } | null = null;

  constructor(private readonly deps: VaultLogStoreDeps) {}

  async read(): Promise<{ ref: NoteRef; content: string; rows: LogRow[] }> {
    const file = await this.getLogFile();
    const content = await this.deps.vault.read(file);
    return { ref: toNoteRef(file), content, rows: parseLogRows(content) };
  }

  async write(ref: NoteRef, rows: LogRow[]): Promise<void> {
    await this.writeContent(ref, serializeLogRows(rows));
  }

  /**
   * ログへの書き込みはすべてここを通す。書いた内容を覚えて、自分の書き込みによる再計算を省く。
   * disposed を確認するのは、enqueue() の実行時ガードを通過した後に unload されても、
   * await をまたいで古いインスタンスがログを書き込まないようにするため。
   * 静かに戻ると、ログは書かれないのに直後の frontmatter 更新（task_status・start_date 等、
   * 再計算では復元されない値を含む）だけが実行され、ログと矛盾する。
   * 例外で操作全体を中断し、ログと frontmatter の書き込みを「両方する」か「両方しない」かに保つ。
   */
  async writeContent(ref: NoteRef, content: NormalizedLog): Promise<void> {
    if (this.deps.isDisposed()) throw new PluginDisposedError();
    const file = fileOfRef(this.deps.vault, ref);
    await this.deps.vault.modify(file, content);
    // vault.modify の await 中の unload を検知する。正常終了すると呼び出し元が frontmatter 更新へ進んでしまう。
    if (this.deps.isDisposed()) throw new PluginDisposedError();
    this.lastWrittenLog = { path: file.path, content };
  }

  consumeOwnWrite(path: string, content: string): boolean {
    const lastWritten = this.lastWrittenLog;
    this.lastWrittenLog = null;
    return lastWritten !== null && lastWritten.path === path && lastWritten.content === content;
  }

  resetOwnWrite(): void {
    this.lastWrittenLog = null;
  }

  private async getLogFile(): Promise<TFile> {
    const path = this.deps.getLogFilePath();
    const existing = this.deps.vault.getAbstractFileByPath(path);
    if (existing instanceof TFile) return existing;
    const content = serializeTimeLog([]);
    const created = await this.deps.vault.create(path, content);
    this.lastWrittenLog = { path: created.path, content };
    return created;
  }
}
