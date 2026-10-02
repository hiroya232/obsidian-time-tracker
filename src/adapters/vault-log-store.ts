import { TFile, Vault } from 'obsidian';
import { PluginDisposedError } from '../app/operation-runner';
import type { LogStore, NoteRef } from '../app/ports';
import {
  NormalizedLog,
  parseLogRows,
  serializeLogRows,
  serializeTimeLog,
  LogRow,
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
   * パスも一緒に持つのは、ログファイルのパス設定を変更した直後に、変更前のパス宛ての書き込みが
   * 遅れて完了した場合に備えるため。パスが違えば、内容がたまたま一致していても自分の書き込みとは
   * 見なさない（設定変更後の別ファイルへの書き込みが、この目印を巻き添えで汚染しないようにする）。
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
   * disposed を確認するのは、enqueue() の実行時ガード（呼び出し開始時点）を通過した後に
   * unload された場合でも、read() 等の await をまたいだ末に古いインスタンスがログを
   * 書き込んでしまわないようにするため。ここで戻り値だけを変えて静かに戻ると、ログは
   * 書かれないのに直後の frontmatter 更新（task_status・start_date 等、再計算では
   * 復元されない値を含む）だけが実行され、ログと矛盾した状態が残ってしまう。例外を投げて
   * 呼び出し元の操作全体を中断させることで、書き込みは「両方する」か「両方しない」かの
   * どちらかに保つ。
   */
  async writeContent(ref: NoteRef, content: NormalizedLog): Promise<void> {
    if (this.deps.isDisposed()) throw new PluginDisposedError();
    const file = fileOfRef(this.deps.vault, ref);
    await this.deps.vault.modify(file, content);
    // vault.modify の await 中に unload されると、ここに戻ってきた時点で古いインスタンスの
    // ままになっている。目印を更新して正常終了すると、呼び出し元はそのまま
    // 続く frontmatter 更新（processFrontMatter）へ進んでしまうため、ここでも再確認する。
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
