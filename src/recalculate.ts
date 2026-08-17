export interface FrontmatterPropertyValue {
  present: boolean;
  value: unknown;
}

function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

/**
 * frontmatter全体をYAMLとして解釈せず、単純なスカラー形式のプロパティだけを読む。
 * 再計算前のno-op判定に使い、値が変わらないノートをprocessFrontMatterで再保存しない。
 */
export function frontmatterPropertyValueFor(
  content: string,
  property: string,
): FrontmatterPropertyValue {
  const frontmatterMatch = content.match(/^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/);
  if (!frontmatterMatch) return { present: false, value: undefined };

  const propertyMatch = new RegExp(
    `^${escapeRegExp(property)}\\s*:\\s*(.*?)\\s*$`,
    'm',
  ).exec(frontmatterMatch[1]);
  if (!propertyMatch) return { present: false, value: undefined };

  const rawValue = propertyMatch[1].replace(/\s+#.*$/, '').trim();
  if (rawValue === '' || rawValue === 'null' || rawValue === '~') {
    return { present: true, value: null };
  }
  if (/^[+-]?(?:\d+\.?\d*|\.\d+)$/.test(rawValue)) {
    return { present: true, value: Number(rawValue) };
  }
  return { present: true, value: rawValue };
}

/**
 * ログから再計算した actual_workload と frontmatter の値を比較し、
 * 書き込むべき値を返す。変更不要なら null を返す。
 *
 * expected が null の場合は、そのノートがログに存在しないことを表す。
 * 既存プロパティだけを 0 に戻し、プロパティが無いノートには新規作成しない。
 */
export function actualHoursUpdateFor(current: unknown, expected: number | null): number | null {
  if (expected !== null) {
    return current === expected ? null : expected;
  }
  return current === undefined || current === 0 ? null : 0;
}
