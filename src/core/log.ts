import { diffMinutes, parseDateTimeMs } from './duration';

export interface TimeLogEntry {
  start: string;
  end: string | null;
  minutes: number | null;
  noteLink: string;
  /** 別ノートへの切替によって自動停止した行かどうか。「直前の操作を取り消す」の再開判定に使う。 */
  autoSwitched: boolean;
}

export type LogRow = { type: 'entry'; entry: TimeLogEntry } | { type: 'raw'; line: string };
type EntryRow = Extract<LogRow, { type: 'entry' }>;

declare const normalizedLogBrand: unique symbol;

/**
 * 正規形（parse → serialize を通した状態）のログ全文。書式のゆらぎを吸収済みのため、
 * この型どうしなら単純な文字列比較で内容の一致を判定できる。
 * 生の文字列から作れるのは normalizeLog だけなので、正規化の回数が型で追える。
 */
export type NormalizedLog = string & { readonly [normalizedLogBrand]: true };

export type UndoLastActionResult =
  | { kind: 'none' }
  /** 最上部の行を再オープンした（終了の取り消し） */
  | { kind: 'reopened'; rows: LogRow[]; entry: TimeLogEntry }
  /** 最上部の行を削除した（開始の取り消し）。reopened は切替により再開した前タスク */
  | { kind: 'removed'; rows: LogRow[]; entry: TimeLogEntry; reopened: TimeLogEntry | null };

export type StartTrackingPlan =
  | { kind: 'noop' }
  | { kind: 'started'; rows: LogRow[] }
  | { kind: 'switched'; rows: LogRow[]; previous: TimeLogEntry };

const HEADER_START_CELL = '開始';
const HEADER = '| 開始 | 終了 | 分 | 対象ノート | 終了理由 |';
const SEPARATOR = '| --- | --- | --- | --- | --- |';
const AUTO_SWITCH_REASON = '自動切替';

function splitRow(line: string): string[] {
  const withoutOuterPipes = line.trim().replace(/^\|/, '').replace(/\|$/, '');
  return withoutOuterPipes.split('|').map((cell) => cell.trim());
}

function isSeparatorRow(cells: string[]): boolean {
  return cells.every((cell) => /^:?-+:?$/.test(cell));
}

/**
 * 1データ行を解析する。壊れている場合は null を返す（呼び出し側で生の行として保持する）。
 * 現行形式（5列）・旧形式（終了理由列がない4列）のどちらでもない列数、および終了理由列に
 * 空文字・`自動切替` 以外の値が入っている行は、余分な内容が書き戻し時に消えないよう null を返す。
 */
function parseEntryCells(cells: string[]): TimeLogEntry | null {
  if (cells.length !== 4 && cells.length !== 5) return null;

  // 日時のパースは1行あたりのコストがそのまま全体のコストになるため、開始・終了とも1回だけ解析し、
  // 妥当性の判定と分の算出の両方にその結果を使う。
  const [startRaw, endRaw, , noteRaw, endReasonRaw] = cells;
  const startMs = parseDateTimeMs(startRaw);
  if (startMs === null) return null;

  const noteMatch = noteRaw.match(/^\[\[(.+)\]\]$/);
  if (!noteMatch) return null;

  const end = endRaw === '' ? null : endRaw;
  let minutes: number | null = null;
  if (end !== null) {
    const endMs = parseDateTimeMs(end);
    if (endMs === null) return null;
    minutes = Math.round((endMs - startMs) / 60000);
    if (minutes < 0) return null;
  }

  if (endReasonRaw !== undefined && endReasonRaw !== '' && endReasonRaw !== AUTO_SWITCH_REASON) {
    return null;
  }

  return {
    start: startRaw,
    end,
    minutes,
    noteLink: noteMatch[1],
    autoSwitched: endReasonRaw === AUTO_SWITCH_REASON,
  };
}

/**
 * ログをテーブル行単位で解析する。ヘッダー・区切り行はシリアライズ時に再生成するため保持しない。
 * データ行として解釈できない行は raw として原文のまま保持し、書き戻し時に消えないようにする。
 */
export function parseLogRows(content: string): LogRow[] {
  const lines = content.split(/\r?\n/);
  if (lines.length > 0 && lines[lines.length - 1] === '') lines.pop();

  const rows: LogRow[] = [];
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line.startsWith('|')) {
      rows.push({ type: 'raw', line: rawLine });
      continue;
    }

    const cells = splitRow(line);
    if (cells.length < 4) {
      rows.push({ type: 'raw', line: rawLine });
      continue;
    }
    if (isSeparatorRow(cells) || cells[0] === HEADER_START_CELL) continue;

    const entry = parseEntryCells(cells);
    rows.push(entry ? { type: 'entry', entry } : { type: 'raw', line: rawLine });
  }
  return rows;
}

/** ログ行からエントリ行だけを取り出す。 */
export function entriesOf(rows: LogRow[]): TimeLogEntry[] {
  const entries: TimeLogEntry[] = [];
  for (const row of rows) {
    if (row.type === 'entry') entries.push(row.entry);
  }
  return entries;
}

/** エントリ行が1件でもあるか。 */
export function hasEntryRow(rows: LogRow[]): boolean {
  return rows.some((row) => row.type === 'entry');
}

export function parseTimeLog(content: string): TimeLogEntry[] {
  return entriesOf(parseLogRows(content));
}

function serializeEntryRow(entry: TimeLogEntry): string {
  const end = entry.end ?? '';
  const minutes = entry.end !== null && entry.minutes !== null ? String(entry.minutes) : '';
  const endReason = entry.autoSwitched ? AUTO_SWITCH_REASON : '';
  return `| ${entry.start} | ${end} | ${minutes} | [[${entry.noteLink}]] | ${endReason} |`;
}

export function serializeLogRows(rows: LogRow[]): NormalizedLog {
  const lines = rows.map((row) => (row.type === 'entry' ? serializeEntryRow(row.entry) : row.line));
  return ([HEADER, SEPARATOR, ...lines].join('\n') + '\n') as NormalizedLog;
}

/** 生のログ内容を正規形へそろえる。ファイルから読んだ文字列を比較に使う前に1度だけ通す。 */
export function normalizeLog(content: string): NormalizedLog {
  return serializeLogRows(parseLogRows(content));
}

export function serializeTimeLog(entries: TimeLogEntry[]): NormalizedLog {
  return serializeLogRows(entries.map((entry) => ({ type: 'entry', entry })));
}

/**
 * 再計算時にログを正規形へ書き戻すべきか判定する。書き戻すなら正規形を、不要なら null を返す。
 * エントリ行が1件も無いファイルは対象外にする。設定タブのログファイルパス入力は1文字ごとに
 * refreshFromLogFile を呼ぶため、入力途中のパスがたまたま既存ノートと一致すると、そのノートの
 * 中身が丸ごとヘッダー付きの1行ずつの raw 行として書き換えられてしまう事故を防ぐ。
 */
export function logRewriteFor(content: string, rows: LogRow[]): NormalizedLog | null {
  if (!hasEntryRow(rows)) return null;
  const normalized = serializeLogRows(rows);
  return normalized === content ? null : normalized;
}

/**
 * エントリ行だけを開始時刻の降順（新しい順）に並べ替える。壊れた行は位置そのものが原文の情報
 * なので、元のインデックスへ固定したままエントリ行のスロットだけを詰め直す。
 * 開始時刻が同じ行は元の相対順を保つ（`Array.prototype.sort` は安定ソート）。並べ替え後の内容が
 * 既に降順であれば出力は入力と一致し、再実行しても結果が変わらない（べき等）。
 */
export function sortEntriesDescending(rows: LogRow[]): LogRow[] {
  const sorted = rows
    .filter((row): row is EntryRow => row.type === 'entry')
    .sort((a, b) => (a.entry.start < b.entry.start ? 1 : a.entry.start > b.entry.start ? -1 : 0));
  let next = 0;
  return rows.map((row) => (row.type === 'entry' ? sorted[next++] : row));
}

export function startRow(rows: LogRow[], start: string, noteLink: string): LogRow[] {
  return [
    { type: 'entry', entry: { start, end: null, minutes: null, noteLink, autoSwitched: false } },
    ...rows,
  ];
}

/**
 * 未終了行のうち開始時刻が最も新しいものを探す（配列上の位置ではなく開始時刻の大小で判定する。
 * docs/spec.md 1.1・4 基準58〜59）。降順に並んだログでは配列の先頭と一致するが、並べ替え未実施の
 * 昇順ログや手修正で順序が崩れたログでも正しく動く。開始時刻が同じ行は配列上でより上にある行
 * （＝より先に見つかった行）を新しいものとして扱う（docs/spec.md 1.1）。
 */
function findNewestOpenRowIndex(rows: LogRow[]): number {
  let newestIndex = -1;
  for (let i = 0; i < rows.length; i++) {
    const row = rows[i];
    if (row.type !== 'entry' || row.entry.end !== null) continue;
    if (newestIndex === -1 || row.entry.start > (rows[newestIndex] as EntryRow).entry.start) {
      newestIndex = i;
    }
  }
  return newestIndex;
}

/** 指定した行インデックスの未終了行を終了させる。対象が未終了のエントリ行でなければ何もしない。 */
export function closeOpenRowAt(
  rows: LogRow[],
  index: number,
  end: string,
  autoSwitched: boolean,
): LogRow[] {
  const target = rows[index];
  if (!target || target.type !== 'entry' || target.entry.end !== null) return rows;
  const updated: LogRow = {
    type: 'entry',
    entry: {
      ...target.entry,
      end,
      minutes: diffMinutes(target.entry.start, end),
      autoSwitched,
    },
  };
  return rows.map((row, i) => (i === index ? updated : row));
}

export function planStartTracking(
  rows: LogRow[],
  start: string,
  noteLink: string,
  isTargetNote: (entry: TimeLogEntry) => boolean,
): StartTrackingPlan {
  const openIndex = findNewestOpenRowIndex(rows);
  if (openIndex === -1) return { kind: 'started', rows: startRow(rows, start, noteLink) };

  const previous = (rows[openIndex] as EntryRow).entry;
  if (isTargetNote(previous)) return { kind: 'noop' };

  const closed = closeOpenRowAt(rows, openIndex, start, true);
  return { kind: 'switched', rows: startRow(closed, start, noteLink), previous };
}

export function closeNewestOpenRow(rows: LogRow[], end: string, autoSwitched: boolean): LogRow[] {
  const index = findNewestOpenRowIndex(rows);
  if (index === -1) return rows;
  return closeOpenRowAt(rows, index, end, autoSwitched);
}

/**
 * 未終了エントリのうち開始時刻が最も新しいものを探す（配列上の位置ではなく開始時刻の大小で判定
 * する。docs/spec.md 1.1・4 基準58〜59）。findNewestOpenRowIndex と同じ判定ルールを LogRow では
 * なく TimeLogEntry[] に対して行う版。
 */
export function findNewestOpenEntryIndex(entries: TimeLogEntry[]): number {
  let newestIndex = -1;
  for (let i = 0; i < entries.length; i++) {
    if (entries[i].end !== null) continue;
    if (newestIndex === -1 || entries[i].start > entries[newestIndex].start) {
      newestIndex = i;
    }
  }
  return newestIndex;
}

export function countOpenEntries(entries: TimeLogEntry[]): number {
  return entries.filter((entry) => entry.end === null).length;
}

/** 条件に合う未終了エントリが残っているか。 */
export function hasOpenEntryWhere(
  entries: TimeLogEntry[],
  matches: (entry: TimeLogEntry) => boolean,
): boolean {
  return entries.some((entry) => entry.end === null && matches(entry));
}

/** 条件に合う未終了のエントリ行のうち、配列上で最初の行のインデックスを返す。無ければ -1。ログ最上部の行に限らない。 */
export function findOpenRowIndexWhere(
  rows: LogRow[],
  matches: (entry: TimeLogEntry) => boolean,
): number {
  return rows.findIndex(
    (row) => row.type === 'entry' && row.entry.end === null && matches(row.entry),
  );
}

/**
 * エントリ行のインデックスを開始時刻の降順（新しい順）に並べたリストを返す。開始時刻が同じ行は
 * 配列上でより上にある行（＝より小さいインデックス）を新しいものとして扱う（docs/spec.md 1.1）。
 */
function entryIndicesByNewest(rows: LogRow[]): number[] {
  const indices: number[] = [];
  for (let i = 0; i < rows.length; i++) {
    if (rows[i].type === 'entry') indices.push(i);
  }
  return indices.sort((a, b) => {
    const startA = (rows[a] as EntryRow).entry.start;
    const startB = (rows[b] as EntryRow).entry.start;
    if (startA !== startB) return startA < startB ? 1 : -1;
    return a - b;
  });
}

/**
 * 直前の操作を取り消す。壊れた行はそのまま残し、開始時刻が最も新しいエントリ行の状態で遷移を
 * 決める（配列上の位置ではなく開始時刻の大小で判定する。docs/spec.md 1.1・4 基準58〜59）。
 */
export function undoLastAction(rows: LogRow[]): UndoLastActionResult {
  const byNewest = entryIndicesByNewest(rows);
  if (byNewest.length === 0) return { kind: 'none' };

  const newestIndex = byNewest[0];
  const newestRow = rows[newestIndex] as EntryRow;
  if (newestRow.entry.end !== null) {
    const reopened: TimeLogEntry = {
      ...newestRow.entry,
      end: null,
      minutes: null,
      autoSwitched: false,
    };
    const updated: EntryRow = { type: 'entry', entry: reopened };
    return {
      kind: 'reopened',
      rows: rows.map((row, i) => (i === newestIndex ? updated : row)),
      entry: reopened,
    };
  }

  // 「次に新しいエントリ行」も開始時刻の順位で決める（配列上の直下ではない）。
  const previousIndex = byNewest.length > 1 ? byNewest[1] : -1;

  let reopened: TimeLogEntry | null = null;
  let workingRows = rows;
  if (previousIndex !== -1) {
    const previousRow = rows[previousIndex] as EntryRow;
    if (previousRow.entry.autoSwitched) {
      reopened = {
        ...previousRow.entry,
        end: null,
        minutes: null,
        autoSwitched: false,
      };
      const updated: EntryRow = { type: 'entry', entry: reopened };
      workingRows = rows.map((row, i) => (i === previousIndex ? updated : row));
    }
  }

  return {
    kind: 'removed',
    rows: workingRows.filter((_, i) => i !== newestIndex),
    entry: newestRow.entry,
    reopened,
  };
}
