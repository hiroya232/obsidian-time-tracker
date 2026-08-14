export const STATUS_IN_PROGRESS = '着手中';
export const STATUS_PAUSED = '保留';
export const STATUS_COMPLETED = '完了';

/** リスト型プロパティ（要素数1の配列）はスカラーとして扱う。それ以外の配列は非対応として扱う。 */
function unwrapSingleItemList(value: unknown): unknown {
  return Array.isArray(value) && value.length === 1 ? value[0] : value;
}

/** 計測が止まったときの新しいステータス。着手中でなければ上書きしない（null を返す）。 */
export function pausedStatusFor(current: unknown): string | null {
  return unwrapSingleItemList(current) === STATUS_IN_PROGRESS ? STATUS_PAUSED : null;
}
