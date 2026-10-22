import { TFile, type Vault } from 'obsidian';
import type { NoteRef } from '../app/ports';

export function toNoteRef(file: TFile): NoteRef {
  return { path: file.path, basename: file.basename };
}

/** ref が指すノートを vault から引く。ノートが無ければ例外にする（呼び出し元の操作の失敗として扱う）。 */
export function fileOfRef(vault: Vault, ref: NoteRef): TFile {
  const file = vault.getAbstractFileByPath(ref.path);
  if (!(file instanceof TFile)) {
    throw new Error(`Time tracker: note not found: ${ref.path}`);
  }
  return file;
}
