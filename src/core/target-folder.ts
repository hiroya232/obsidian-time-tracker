/** 表記ゆれ（前後の空白、先頭・末尾のスラッシュ）を吸収する。空文字は「制限しない」を意味する。 */
export function normalizeTargetFolder(folder: string): string {
  const trimmed = folder.trim().replace(/^\/+/, '').replace(/\/+$/, '');
  return trimmed === '' ? '' : `${trimmed}/`;
}

/** 対象フォルダが空なら全ノートを許可する。 */
export function isWithinTargetFolder(notePath: string, targetFolder: string): boolean {
  const normalized = normalizeTargetFolder(targetFolder);
  return normalized === '' ? true : notePath.startsWith(normalized);
}
