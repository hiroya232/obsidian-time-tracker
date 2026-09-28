export const STATUS_IN_PROGRESS = '40_Doing';
export const STATUS_PAUSED = '30_Paused';
export const STATUS_COMPLETED = '50_Done';

/** リスト型プロパティ（要素数1の配列）はスカラーとして扱う。それ以外の配列は非対応として扱う。 */
function unwrapSingleItemList(value: unknown): unknown {
  return Array.isArray(value) && value.length === 1 ? value[0] : value;
}

/** リスト型プロパティ（配列）には要素数1の配列という形を保って書き込む。 */
export function wrapLikeCurrent(current: unknown, value: string): unknown {
  return Array.isArray(current) ? [value] : value;
}

/** 計測が止まったときの新しいステータス。着手中でなければ上書きしない（null を返す）。 */
export function pausedStatusFor(
  current: unknown,
  inProgressValue: string,
  pausedValue: string,
): unknown {
  return unwrapSingleItemList(current) === inProgressValue
    ? wrapLikeCurrent(current, pausedValue)
    : null;
}
