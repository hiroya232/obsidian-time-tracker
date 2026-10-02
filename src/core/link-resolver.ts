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

function normalizeLookupValue(value: string): string {
  return value.normalize('NFC').replace(/\u00a0/g, ' ');
}

function resolveRelativeVaultPath(link: string, sourcePath: string): string {
  const segments = sourcePath.split('/');
  segments.pop();
  for (const segment of link.split('/')) {
    if (segment === '' || segment === '.') continue;
    if (segment === '..') {
      segments.pop();
      continue;
    }
    segments.push(segment);
  }
  return segments.join('/');
}

/**
 * metadataCache でまだ索引化されていないノートも解決できるようにするフォールバック。
 * パスが一意に一致する場合、または basename が vault 内で一意の場合だけ解決する。
 * 同名ノートが複数ある場合は Obsidian の文脈依存解決を壊さないため null を返す。
 */
export function createVaultFileFallback<F extends { path: string }>(
  files: F[],
  sourcePath = '',
): (link: string) => F | null {
  const byRawPath = new Map<string, F>();
  const byNormalizedPath = new Map<string, F[]>();
  const byRawBasename = new Map<string, F[]>();
  const byNormalizedBasename = new Map<string, F[]>();
  const addCandidate = (map: Map<string, F[]>, key: string, file: F): void => {
    const candidates = map.get(key) ?? [];
    candidates.push(file);
    map.set(key, candidates);
  };
  for (const file of files) {
    const rawPath = file.path.replace(/\.md$/i, '');
    const normalizedPath = normalizeLookupValue(rawPath);
    const rawBasename = rawPath.slice(rawPath.lastIndexOf('/') + 1);
    const normalizedBasename = normalizedPath.slice(normalizedPath.lastIndexOf('/') + 1);
    byRawPath.set(rawPath, file);
    addCandidate(byNormalizedPath, normalizedPath, file);
    addCandidate(byRawBasename, rawBasename, file);
    addCandidate(byNormalizedBasename, normalizedBasename, file);
  }

  return (link: string): F | null => {
    const raw = link.replace(/^\/+/, '').replace(/\.md$/i, '');
    const normalized = normalizeLookupValue(raw);
    const pathCandidates = [raw];
    if (sourcePath && (raw.startsWith('./') || raw.startsWith('../'))) {
      pathCandidates.unshift(resolveRelativeVaultPath(raw, sourcePath));
    }
    for (const pathCandidate of pathCandidates) {
      const exactPathMatch = byRawPath.get(pathCandidate);
      if (exactPathMatch) return exactPathMatch;
      const normalizedPathMatches = byNormalizedPath.get(normalizeLookupValue(pathCandidate)) ?? [];
      if (normalizedPathMatches.length === 1) return normalizedPathMatches[0];
    }
    const exactBasenameMatches = byRawBasename.get(raw) ?? [];
    if (exactBasenameMatches.length === 1) return exactBasenameMatches[0];
    if (exactBasenameMatches.length > 1) return null;
    const normalizedBasenameMatches = byNormalizedBasename.get(normalized) ?? [];
    return normalizedBasenameMatches.length === 1 ? normalizedBasenameMatches[0] : null;
  };
}

/**
 * link が file へ解決されるか。解決できないリンクは false を返す（isLinkToFile と違い、
 * 原文の一致にはフォールバックしない）。
 */
export function resolvesToFile<F extends { path: string }>(
  resolver: LinkResolver<F>,
  link: string,
  file: F,
): boolean {
  return resolver.resolveFile(link)?.path === file.path;
}

/**
 * link が file を指すか。解決できたリンクは解決先の一致で、解決できないリンク
 * （手修正で壊れた行など）は原文が file の正規のリンク表記と一致するかで判定する。
 */
export function isLinkToFile<F extends { path: string }>(
  resolver: LinkResolver<F>,
  link: string,
  file: F,
): boolean {
  const resolved = resolver.resolveFile(link);
  if (resolved !== null) return resolved.path === file.path;
  return link === resolver.canonicalLinkForFile(file);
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
