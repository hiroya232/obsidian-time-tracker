const pad2 = (n: number): string => String(n).padStart(2, '0');

export function formatDateTime(date: Date): string {
  return `${date.getFullYear()}-${pad2(date.getMonth() + 1)}-${pad2(date.getDate())} ${pad2(date.getHours())}:${pad2(date.getMinutes())}`;
}

export function formatDate(date: Date): string {
  return `${date.getFullYear()}-${pad2(date.getMonth() + 1)}-${pad2(date.getDate())}`;
}

export function parseDateTime(value: string): Date {
  const [datePart, timePart] = value.split(' ');
  const [year, month, day] = datePart.split('-').map(Number);
  const [hour, minute] = timePart.split(':').map(Number);
  return new Date(year, month - 1, day, hour, minute);
}

const DATE_TIME_FORMAT_RE = /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$/;

/**
 * 妥当なら「ローカル日時のエポックミリ秒」、形式不正または実在しない日時なら null を返す。
 * `new Date(...)` はオーバーフローした暦日を自動繰り上げるため、往復比較で実在する日時か検証する。
 * ログのパースは行数に比例して呼ばれるため、検証と値の取得を Date 生成1回でまかなう。
 */
export function parseDateTimeMs(value: string): number | null {
  if (!DATE_TIME_FORMAT_RE.test(value)) return null;
  const year = Number(value.slice(0, 4));
  const month = Number(value.slice(5, 7));
  const day = Number(value.slice(8, 10));
  const hour = Number(value.slice(11, 13));
  const minute = Number(value.slice(14, 16));
  const date = new Date(year, month - 1, day, hour, minute);
  if (
    date.getFullYear() !== year ||
    date.getMonth() !== month - 1 ||
    date.getDate() !== day ||
    date.getHours() !== hour ||
    date.getMinutes() !== minute
  ) {
    return null;
  }
  return date.getTime();
}

export function isValidDateTime(value: string): boolean {
  return parseDateTimeMs(value) !== null;
}

export function diffMinutes(start: string, end: string): number {
  const ms = parseDateTime(end).getTime() - parseDateTime(start).getTime();
  return Math.round(ms / 60000);
}

export function minutesToHours(minutes: number): number {
  return Math.round((minutes / 60) * 100) / 100;
}

export function formatElapsed(ms: number): string {
  const totalSeconds = Math.max(0, Math.floor(ms / 1000));
  const h = Math.floor(totalSeconds / 3600);
  const m = Math.floor((totalSeconds % 3600) / 60);
  const s = totalSeconds % 60;
  return `${pad2(h)}:${pad2(m)}:${pad2(s)}`;
}
