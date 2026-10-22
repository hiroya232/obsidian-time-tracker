import { type FileManager, TFile, type Vault } from 'obsidian';
import type { NoteRef, TaskNoteStore } from '../app/ports';
import { fileOfRef, toNoteRef } from './note-ref';

interface VaultTaskNoteStoreDeps {
  vault: Vault;
  fileManager: FileManager;
}

export class VaultTaskNoteStore implements TaskNoteStore {
  constructor(private readonly deps: VaultTaskNoteStoreDeps) {}

  get(path: string): NoteRef | null {
    const file = this.deps.vault.getAbstractFileByPath(path);
    return file instanceof TFile ? toNoteRef(file) : null;
  }

  async readContent(ref: NoteRef): Promise<string> {
    return await this.deps.vault.read(fileOfRef(this.deps.vault, ref));
  }

  async mutate(ref: NoteRef, fn: (frontmatter: Record<string, unknown>) => void): Promise<void> {
    await this.deps.fileManager.processFrontMatter(
      fileOfRef(this.deps.vault, ref),
      (frontmatter: Record<string, unknown>) => fn(frontmatter),
    );
  }

  listMarkdown(): NoteRef[] {
    return this.deps.vault.getMarkdownFiles().map(toNoteRef);
  }
}
