/** Obsidian のリンク解決API（metadataCache）を差し替え可能にするための入り口。 */
export interface LinkResolverDeps<F> {
  /** リンク表記から対象ファイルを解決する。解決できなければ null。 */
  resolve: (link: string) => F | null;
  /** ファイルに対応する正規のリンク表記を返す。 */
  linktext: (file: F) => string;
}

export interface LinkResolver<F> {
  resolveFile(link: string): F | null;
  /** 同一ノートへの異なるリンク表記を、解決先ファイル基準の表記へそろえる。 */
  canonicalLink(link: string): string;
  canonicalLinkForFile(file: F): string;
}

/**
 * リンク解決の結果をメモ化する。明細ログには同じノートへのリンクが何十行も並ぶため、
 * 素直に解決すると行数ぶんの問い合わせが Obsidian 側へ飛ぶ（3000行なら6000回）。
 *
 * ノートのリネーム・移動・削除で解決結果は変わるため、寿命は1コマンドの実行中に限る。
 * プラグイン全体で持ち回すと、古い解決結果のまま frontmatter を書きかねない。
 */
export function createLinkResolver<F extends { path: string }>(
  deps: LinkResolverDeps<F>,
): LinkResolver<F> {
  // 解決できなかったリンクも null として覚え、問い合わせを繰り返さない。
  const fileByLink = new Map<string, F | null>();
  const linktextByPath = new Map<string, string>();

  const resolveFile = (link: string): F | null => {
    const cached = fileByLink.get(link);
    if (cached !== undefined) return cached;
    const file = deps.resolve(link);
    fileByLink.set(link, file);
    return file;
  };

  const canonicalLinkForFile = (file: F): string => {
    const cached = linktextByPath.get(file.path);
    if (cached !== undefined) return cached;
    const linktext = deps.linktext(file);
    linktextByPath.set(file.path, linktext);
    return linktext;
  };

  return {
    resolveFile,
    canonicalLinkForFile,
    canonicalLink: (link: string): string => {
      // 解決できないリンク（手修正で壊れた行など）は原文のまま扱い、集計上も別ノートとして残す。
      const file = resolveFile(link);
      return file === null ? link : canonicalLinkForFile(file);
    },
  };
}
