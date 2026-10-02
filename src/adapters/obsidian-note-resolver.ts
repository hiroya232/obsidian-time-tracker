import { MetadataCache, TFile, Vault } from 'obsidian';
import type { NoteRef, NoteResolverFactory } from '../app/ports';
import { createLinkResolver, createVaultFileFallback, LinkResolver } from '../core/link-resolver';
import { fileOfRef, toNoteRef } from './note-ref';

interface ObsidianNoteResolverDeps {
  vault: Vault;
  metadataCache: MetadataCache;
}

export class ObsidianNoteResolverFactory implements NoteResolverFactory {
  constructor(private readonly deps: ObsidianNoteResolverDeps) {}

  /**
   * ログ内のリンク表記を解決する。同じノートへのリンクが何十行も並ぶため、メモ化しないと
   * 行数ぶんの問い合わせが metadataCache へ飛ぶ。リネーム・移動で結果が変わるので、
   * 使い回さずコマンド1回ごとに作り直す。
   */
  create(logRef: NoteRef): LinkResolver<NoteRef> {
    const { vault, metadataCache } = this.deps;
    const fallbackResolve = createVaultFileFallback(
      vault.getMarkdownFiles().map(toNoteRef),
      logRef.path,
    );
    return createLinkResolver<NoteRef>({
      resolve: (link) => {
        const dest = metadataCache.getFirstLinkpathDest(link, logRef.path);
        return dest instanceof TFile ? toNoteRef(dest) : fallbackResolve(link);
      },
      // 同名ノートが複数フォルダに存在する場合はフルパスへ自動的にフォールバックする（Obsidian標準の解決規則）。
      linktext: (ref) => metadataCache.fileToLinktext(fileOfRef(vault, ref), logRef.path, true),
    });
  }
}
