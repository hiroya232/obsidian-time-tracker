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

  const propertyMatch = new RegExp(`^${escapeRegExp(property)}\\s*:\\s*(.*?)\\s*$`, 'm').exec(
    frontmatterMatch[1],
  );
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

export interface FrontmatterListPropertyValue {
  present: boolean;
  /**
   * ベストエフォートで解釈した要素の配列。プロパティが無い場合や、ブロックシーケンス
   * （`key:` の次行以降に続くインデントされた `- ` 行）として解釈できない形式
   * （スカラー値・フロー形式 `[a, b]`・壊れた行など）は空配列を返す。
   */
  value: string[];
}

function stripQuotes(value: string): string {
  if (value.length < 2) return value;
  const first = value[0];
  const last = value[value.length - 1];
  if ((first === '"' && last === '"') || (first === "'" && last === "'")) {
    return value.slice(1, -1);
  }
  return value;
}

/**
 * frontmatter全体をYAMLとして解釈せず、単純なブロックシーケンス形式のリストプロパティだけを読む。
 * `daily_minutes` の再計算前no-op判定に使い、値が変わらないノートをprocessFrontMatterで
 * 再保存しない。解釈できない形式（手修正で壊れた場合を含む）は「present: true, value: []」を
 * 返し、呼び出し側の更新判定では既存値との不一致（＝上書き）として扱われる。この関数の誤判定は
 * 最悪1回余分に書き込むだけで、実際に書き込む値そのものは常に processFrontMatter 内の
 * ログ由来のデータで決まるため、値を壊すことはない。
 */
export function frontmatterListPropertyValueFor(
  content: string,
  property: string,
): FrontmatterListPropertyValue {
  const frontmatterMatch = content.match(/^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/);
  if (!frontmatterMatch) return { present: false, value: [] };

  const lines = frontmatterMatch[1].split(/\r?\n/);
  const keyRe = new RegExp(`^${escapeRegExp(property)}\\s*:\\s*(.*)$`);

  for (let i = 0; i < lines.length; i++) {
    const keyMatch = keyRe.exec(lines[i]);
    if (!keyMatch) continue;

    const inline = keyMatch[1].replace(/\s+#.*$/, '').trim();
    if (inline === '[]') return { present: true, value: [] };
    if (inline !== '') {
      // スカラー値やフロー形式など、ブロックシーケンス以外の形式は解釈できないものとして扱う。
      return { present: true, value: [] };
    }

    const items: string[] = [];
    for (let j = i + 1; j < lines.length; j++) {
      const itemMatch = /^[ \t]+-\s?(.*)$/.exec(lines[j]);
      if (!itemMatch) break;
      items.push(stripQuotes(itemMatch[1].replace(/\s+#.*$/, '').trim()));
    }
    return { present: true, value: items };
  }
  return { present: false, value: [] };
}

export type DailyMinutesUpdate =
  { action: 'none' } | { action: 'set'; value: string[] } | { action: 'delete' };

function isSameStringList(current: unknown, expected: string[]): boolean {
  if (!Array.isArray(current)) return false;
  if (current.length !== expected.length) return false;
  return current.every((value, index) => value === expected[index]);
}

/**
 * ログから再計算した daily_minutes と frontmatter の値を比較し、書き込むべき更新を返す。
 * actualHoursUpdateFor と同じ契約だが、リスト型には「0」に相当する空の在り方が無いため、
 * ログに記録が無いノートでは値を0（相当）に戻すのではなく、プロパティ自体を削除する
 * （空配列を残さない）。
 *
 * expected が null の場合は、そのノートがログに存在しないことを表す。
 * 既存プロパティだけを削除し、プロパティが無いノートには新規作成しない。
 */
export function dailyMinutesUpdateFor(
  current: unknown,
  expected: string[] | null,
): DailyMinutesUpdate {
  if (expected !== null) {
    return isSameStringList(current, expected)
      ? { action: 'none' }
      : { action: 'set', value: expected };
  }
  return current === undefined ? { action: 'none' } : { action: 'delete' };
}
