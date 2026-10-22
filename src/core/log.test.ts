import { describe, expect, it } from 'vitest';
import {
  closeNewestOpenRow,
  closeOpenRowAt,
  countOpenEntries,
  entriesOf,
  findNewestOpenEntryIndex,
  findOpenRowIndexWhere,
  hasEntryRow,
  hasOpenEntryWhere,
  type LogRow,
  logRewriteFor,
  normalizeLog,
  planStartTracking,
  parseLogRows,
  parseTimeLog,
  serializeLogRows,
  serializeTimeLog,
  sortEntriesDescending,
  startRow,
  type TimeLogEntry,
  undoLastAction,
} from './log';

const VALID_LOG = `| 開始 | 終了 | 分 | 対象ノート | 終了理由 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] | 自動切替 |
| 2026-08-09 13:00 |  |  | [[タスク2]] |  |
`;

describe('parseTimeLog', () => {
  it('ヘッダー・区切り行を無視してデータ行だけを読む', () => {
    const entries = parseTimeLog(VALID_LOG);
    expect(entries).toHaveLength(2);
  });

  it('終了列が空の行は未終了として読む', () => {
    const entries = parseTimeLog(VALID_LOG);
    expect(entries[1]).toEqual({
      start: '2026-08-09 13:00',
      end: null,
      minutes: null,
      noteLink: 'タスク2',
      autoSwitched: false,
    });
  });

  it('終了理由列が `自動切替` の行は autoSwitched: true として読む', () => {
    const log = `| 開始 | 終了 | 分 | 対象ノート | 終了理由 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] | 自動切替 |
`;
    const entries = parseTimeLog(log);
    expect(entries[0].autoSwitched).toBe(true);
  });

  it('旧ヘッダーの表を読み込んで書き戻すと新ヘッダーに正規化する', () => {
    const legacy = `| 開始 | 終了 | 分 | ノート | 切替 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] | 自動切替 |
`;
    expect(serializeLogRows(parseLogRows(legacy))).toBe(
      `| 開始 | 終了 | 分 | 対象ノート | 終了理由 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] | 自動切替 |
`,
    );
  });

  it('終了理由列がない旧形式（4列）の行は autoSwitched: false として読む', () => {
    const legacy = `| 開始 | 終了 | 分 | ノート |
| --- | --- | --- | --- |
| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] |
`;
    const entries = parseTimeLog(legacy);
    expect(entries).toHaveLength(1);
    expect(entries[0].autoSwitched).toBe(false);
  });

  it('分は保存値を信頼せず開始・終了から再計算する（改ざん値を無視）', () => {
    const tampered = `| 開始 | 終了 | 分 | ノート | 切替 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:15 | 2026-08-09 10:45 | 9999 | [[タスク1]] |  |
`;
    const entries = parseTimeLog(tampered);
    expect(entries[0].minutes).toBe(90);
  });

  it('開始列が壊れた行は読み飛ばす', () => {
    const broken = `| 開始 | 終了 | 分 | ノート | 切替 |
| --- | --- | --- | --- | --- |
| not-a-date | 2026-08-09 10:45 | 90 | [[タスク1]] |  |
| 2026-08-09 13:00 |  |  | [[タスク2]] |  |
`;
    const entries = parseTimeLog(broken);
    expect(entries).toHaveLength(1);
    expect(entries[0].noteLink).toBe('タスク2');
  });

  it('終了列が壊れている行（日付でも空でもない）は丸ごと読み飛ばす', () => {
    const broken = `| 開始 | 終了 | 分 | ノート | 切替 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:15 | garbage | 90 | [[タスク1]] |  |
| 2026-08-09 13:00 |  |  | [[タスク2]] |  |
`;
    const entries = parseTimeLog(broken);
    expect(entries).toHaveLength(1);
    expect(entries[0].noteLink).toBe('タスク2');
  });

  it('ノート列が内部リンク形式でない行は読み飛ばす', () => {
    const broken = `| 開始 | 終了 | 分 | ノート | 切替 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | タスク1 |  |
`;
    const entries = parseTimeLog(broken);
    expect(entries).toHaveLength(0);
  });

  it('存在しない暦日（2月31日）の開始行は読み飛ばす', () => {
    const broken = `| 開始 | 終了 | 分 | ノート | 切替 |
| --- | --- | --- | --- | --- |
| 2026-02-31 09:00 | 2026-02-31 10:00 | 60 | [[タスク1]] |  |
| 2026-08-09 13:00 |  |  | [[タスク2]] |  |
`;
    const entries = parseTimeLog(broken);
    expect(entries).toHaveLength(1);
    expect(entries[0].noteLink).toBe('タスク2');
  });

  it('終了が開始より前（負の時間）の行は読み飛ばす', () => {
    const broken = `| 開始 | 終了 | 分 | ノート | 切替 |
| --- | --- | --- | --- | --- |
| 2026-08-09 10:45 | 2026-08-09 09:15 | -90 | [[タスク1]] |  |
`;
    const entries = parseTimeLog(broken);
    expect(entries).toHaveLength(0);
  });

  it('極短時間（0分）のセッションも破棄せず記録する', () => {
    const log = `| 開始 | 終了 | 分 | ノート | 切替 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:15 | 2026-08-09 09:15 | 0 | [[タスク1]] |  |
`;
    const entries = parseTimeLog(log);
    expect(entries).toHaveLength(1);
    expect(entries[0].minutes).toBe(0);
  });

  it('空文字列は空配列を返す', () => {
    expect(parseTimeLog('')).toEqual([]);
  });

  it('列数が現行(5列)・旧形式(4列)のどちらでもない行は読み飛ばす', () => {
    const broken = `| 開始 | 終了 | 分 | 対象ノート | 終了理由 | 余分 |
| --- | --- | --- | --- | --- | --- |
| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] | 自動切替 | おまけ |
| 2026-08-09 13:00 |  |  | [[タスク2]] |  |
`;
    const entries = parseTimeLog(broken);
    expect(entries).toHaveLength(1);
    expect(entries[0].noteLink).toBe('タスク2');
  });

  it('終了理由列が未知の値なら読み飛ばす', () => {
    const broken = `| 開始 | 終了 | 分 | 対象ノート | 終了理由 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] | 手動停止 |
| 2026-08-09 13:00 |  |  | [[タスク2]] |  |
`;
    const entries = parseTimeLog(broken);
    expect(entries).toHaveLength(1);
    expect(entries[0].noteLink).toBe('タスク2');
  });

  it('終了理由列が `自動` の行は未知の値として読み飛ばす', () => {
    const broken = `| 開始 | 終了 | 分 | 対象ノート | 終了理由 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] | 自動 |
| 2026-08-09 13:00 |  |  | [[タスク2]] |  |
`;
    const entries = parseTimeLog(broken);
    expect(entries).toHaveLength(1);
    expect(entries[0].noteLink).toBe('タスク2');
  });
});

describe('parseLogRows / serializeLogRows', () => {
  it('壊れた行を raw として保持し、書き戻しても消えない', () => {
    const content = `| 開始 | 終了 | 分 | ノート | 切替 |
| --- | --- | --- | --- | --- |
| not-a-date | 2026-08-09 10:45 | 90 | [[タスク1]] |  |
| 2026-08-09 13:00 |  |  | [[タスク2]] |  |
`;
    const rows = parseLogRows(content);
    expect(rows).toEqual([
      { type: 'raw', line: '| not-a-date | 2026-08-09 10:45 | 90 | [[タスク1]] |  |' },
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 13:00',
          end: null,
          minutes: null,
          noteLink: 'タスク2',
          autoSwitched: false,
        },
      },
    ]);

    const serialized = serializeLogRows(rows);
    expect(serialized).toContain('| not-a-date | 2026-08-09 10:45 | 90 | [[タスク1]] |  |');
  });

  it('列数超過・不正な切替値の行も raw として保持し、内容が消えない', () => {
    const content = `| 開始 | 終了 | 分 | ノート | 切替 | 余分 |
| --- | --- | --- | --- | --- | --- |
| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] | 自動切替 | おまけ |
| 2026-08-09 11:00 | 2026-08-09 12:00 | 60 | [[タスク2]] | 手動 |
`;
    const rows = parseLogRows(content);
    expect(rows).toEqual([
      {
        type: 'raw',
        line: '| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] | 自動切替 | おまけ |',
      },
      { type: 'raw', line: '| 2026-08-09 11:00 | 2026-08-09 12:00 | 60 | [[タスク2]] | 手動 |' },
    ]);

    const serialized = serializeLogRows(rows);
    expect(serialized).toContain('| おまけ |');
    expect(serialized).toContain('| 手動 |');
  });

  it('ヘッダー・区切り行は保持せず、シリアライズ時に再生成される（ラウンドトリップ）', () => {
    const rows = parseLogRows(VALID_LOG);
    expect(rows.every((row) => row.type === 'entry')).toBe(true);
    expect(serializeLogRows(rows)).toBe(VALID_LOG);
  });
});

describe('serializeTimeLog', () => {
  it('parse(serialize(x)) が元のエントリと一致する（ラウンドトリップ）', () => {
    const entries = parseTimeLog(VALID_LOG);
    const roundTripped = parseTimeLog(serializeTimeLog(entries));
    expect(roundTripped).toEqual(entries);
  });

  it('エントリ0件でもヘッダーと区切り行だけを出力する', () => {
    const output = serializeTimeLog([]);
    expect(output).toBe(
      '| 開始 | 終了 | 分 | 対象ノート | 終了理由 |\n| --- | --- | --- | --- | --- |\n',
    );
  });

  it('自動切り替え行は終了理由に `自動切替` を出力する', () => {
    const output = serializeTimeLog([
      {
        start: '2026-08-09 09:15',
        end: '2026-08-09 10:45',
        minutes: 90,
        noteLink: 'タスク1',
        autoSwitched: true,
      },
    ]);
    expect(output).toContain(
      '| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] | 自動切替 |',
    );
  });
});

describe('startRow', () => {
  it('空のログでは1行だけの配列になる', () => {
    const rows = startRow([], '2026-08-09 09:15', 'タスク1');
    expect(rows).toEqual([
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:15',
          end: null,
          minutes: null,
          noteLink: 'タスク1',
          autoSwitched: false,
        },
      },
    ]);
  });

  it('既存行がある場合は先頭に追加する', () => {
    const existing: LogRow = {
      type: 'entry',
      entry: {
        start: '2026-08-09 08:00',
        end: '2026-08-09 08:30',
        minutes: 30,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    };

    const rows = startRow([existing], '2026-08-09 09:15', 'タスク2');

    expect(rows).toEqual([
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:15',
          end: null,
          minutes: null,
          noteLink: 'タスク2',
          autoSwitched: false,
        },
      },
      existing,
    ]);
  });
});

describe('sortEntriesDescending', () => {
  const entryAt = (start: string, noteLink: string): LogRow => ({
    type: 'entry',
    entry: { start, end: null, minutes: null, noteLink, autoSwitched: false },
  });

  it('昇順のログを降順に並べ替える', () => {
    const rows: LogRow[] = [
      entryAt('2026-08-09 09:00', 'タスク1'),
      entryAt('2026-08-09 10:00', 'タスク2'),
      entryAt('2026-08-09 11:00', 'タスク3'),
    ];

    expect(sortEntriesDescending(rows)).toEqual([
      entryAt('2026-08-09 11:00', 'タスク3'),
      entryAt('2026-08-09 10:00', 'タスク2'),
      entryAt('2026-08-09 09:00', 'タスク1'),
    ]);
  });

  it('壊れた行は元の位置に残り、エントリ行だけが詰め直される', () => {
    const rawRow: LogRow = { type: 'raw', line: '| broken | row |' };
    const rows: LogRow[] = [
      entryAt('2026-08-09 09:00', 'タスク1'),
      rawRow,
      entryAt('2026-08-09 11:00', 'タスク3'),
      entryAt('2026-08-09 10:00', 'タスク2'),
    ];

    expect(sortEntriesDescending(rows)).toEqual([
      entryAt('2026-08-09 11:00', 'タスク3'),
      rawRow,
      entryAt('2026-08-09 10:00', 'タスク2'),
      entryAt('2026-08-09 09:00', 'タスク1'),
    ]);
  });

  it('開始時刻が同じ行は元の相対順を保つ（安定ソート）', () => {
    const first = entryAt('2026-08-09 09:00', 'タスク1');
    const second = entryAt('2026-08-09 09:00', 'タスク2');

    expect(sortEntriesDescending([first, second])).toEqual([first, second]);
  });

  it('同一時刻が3件以上あっても元の相対順を保つ', () => {
    const a = entryAt('2026-08-09 09:00', 'タスクA');
    const b = entryAt('2026-08-09 09:00', 'タスクB');
    const c = entryAt('2026-08-09 09:00', 'タスクC');
    const later = entryAt('2026-08-09 10:00', 'タスクD');

    expect(sortEntriesDescending([a, b, c, later])).toEqual([later, a, b, c]);
  });

  it('入力配列を破壊しない', () => {
    const rows: LogRow[] = [
      entryAt('2026-08-09 09:00', 'タスク1'),
      entryAt('2026-08-09 11:00', 'タスク2'),
    ];
    const snapshot = structuredClone(rows);

    sortEntriesDescending(rows);

    expect(rows).toEqual(snapshot);
  });

  it('すでに降順のログは内容が変わらない（べき等）', () => {
    const rows: LogRow[] = [
      entryAt('2026-08-09 11:00', 'タスク3'),
      entryAt('2026-08-09 10:00', 'タスク2'),
      entryAt('2026-08-09 09:00', 'タスク1'),
    ];

    expect(sortEntriesDescending(rows)).toEqual(rows);
  });

  it('同一時刻のタイを含めて、並べ替えた結果をもう一度通しても変わらない（べき等）', () => {
    const rows: LogRow[] = [
      entryAt('2026-08-09 09:00', 'タスク1'),
      entryAt('2026-08-09 09:00', 'タスク2'),
      entryAt('2026-08-09 10:00', 'タスク3'),
    ];

    const sorted = sortEntriesDescending(rows);
    expect(sortEntriesDescending(sorted)).toEqual(sorted);
  });

  it('エントリ行が無ければ何もしない', () => {
    const rawRow: LogRow = { type: 'raw', line: '| broken | row |' };
    expect(sortEntriesDescending([rawRow])).toEqual([rawRow]);
  });

  it('空配列を渡すと空配列を返す', () => {
    expect(sortEntriesDescending([])).toEqual([]);
  });
});

describe('planStartTracking', () => {
  type EntryRow = Extract<LogRow, { type: 'entry' }>;
  const start = '2026-08-09 10:00';
  const rawRow: LogRow = { type: 'raw', line: '| broken | row |' };
  const closedTask1: EntryRow = {
    type: 'entry',
    entry: {
      start: '2026-08-09 08:00',
      end: '2026-08-09 08:30',
      minutes: 30,
      noteLink: 'タスク1',
      autoSwitched: false,
    },
  };
  const openTask1: EntryRow = {
    type: 'entry',
    entry: {
      start: '2026-08-09 09:00',
      end: null,
      minutes: null,
      noteLink: 'タスク1',
      autoSwitched: false,
    },
  };
  const openTask1Later: EntryRow = {
    type: 'entry',
    entry: {
      start: '2026-08-09 09:30',
      end: null,
      minutes: null,
      noteLink: 'タスク1',
      autoSwitched: false,
    },
  };
  const openTask2: EntryRow = {
    type: 'entry',
    entry: {
      start: '2026-08-09 09:30',
      end: null,
      minutes: null,
      noteLink: 'タスク2',
      autoSwitched: false,
    },
  };

  it('未終了行がないログでは started になり、未終了行を追加する', () => {
    const rows: LogRow[] = [];

    expect(planStartTracking(rows, start, 'タスク1', () => false)).toEqual({
      kind: 'started',
      rows: [{ ...openTask1, entry: { ...openTask1.entry, start } }],
    });
  });

  it('全行が閉じているログでは started になり、先頭に追加される', () => {
    const rows: LogRow[] = [closedTask1];

    const result = planStartTracking(rows, start, 'タスク2', () => false);

    expect(result.kind).toBe('started');
    if (result.kind !== 'started') return;
    expect(result.rows).toEqual([
      { ...openTask2, entry: { ...openTask2.entry, start } },
      closedTask1,
    ]);
  });

  it('raw 行だけのログでは started になり、raw 行を保持する', () => {
    const rows: LogRow[] = [rawRow];

    const result = planStartTracking(rows, start, 'タスク1', () => false);

    expect(result).toEqual({
      kind: 'started',
      rows: [{ ...openTask1, entry: { ...openTask1.entry, start } }, rawRow],
    });
  });

  it('最上部の未終了行が同一ノートなら noop になる', () => {
    const rows: LogRow[] = [openTask1];

    expect(
      planStartTracking(rows, start, '別表記のタスク1', (entry) => entry.noteLink === 'タスク1'),
    ).toEqual({
      kind: 'noop',
    });
  });

  it('最上部の未終了行が別ノートなら switched になり、自動切替で閉じて新しい行を先頭に追加する', () => {
    const rows: LogRow[] = [openTask1];

    expect(planStartTracking(rows, start, 'タスク2', () => false)).toEqual({
      kind: 'switched',
      rows: [
        { ...openTask2, entry: { ...openTask2.entry, start } },
        {
          type: 'entry',
          entry: {
            ...openTask1.entry,
            end: start,
            minutes: 60,
            autoSwitched: true,
          },
        },
      ],
      previous: openTask1.entry,
    });
  });

  it('未終了行が複数あり最上部が同一ノートなら、下位の未終了行にも触れず noop になる', () => {
    const rows: LogRow[] = [openTask1Later, openTask1];

    const result = planStartTracking(
      rows,
      start,
      'タスク1',
      (entry) => entry.noteLink === 'タスク1',
    );

    expect(result).toEqual({ kind: 'noop' });
    expect(rows).toEqual([openTask1Later, openTask1]);
  });

  it('未終了行が複数あり最上部が別ノートなら、最上部だけを閉じる', () => {
    const rows: LogRow[] = [openTask2, openTask1];

    const result = planStartTracking(rows, start, 'タスク3', () => false);

    expect(result.kind).toBe('switched');
    if (result.kind !== 'switched') return;
    expect(result.rows).toEqual([
      {
        type: 'entry',
        entry: {
          start,
          end: null,
          minutes: null,
          noteLink: 'タスク3',
          autoSwitched: false,
        },
      },
      {
        type: 'entry',
        entry: {
          ...openTask2.entry,
          end: start,
          minutes: 30,
          autoSwitched: true,
        },
      },
      openTask1,
    ]);
  });

  it('未終了行の前に raw 行があっても最上部の未終了行を判定し、raw 行を保持する', () => {
    const rows: LogRow[] = [rawRow, openTask1];

    const result = planStartTracking(
      rows,
      start,
      'タスク1',
      (entry) => entry.noteLink === 'タスク1',
    );

    expect(result).toEqual({ kind: 'noop' });
    expect(rows).toEqual([rawRow, openTask1]);
  });

  it('isTargetNote が true ならリンク表記が違っても noop になる', () => {
    const rows: LogRow[] = [openTask1];

    const result = planStartTracking(rows, start, 'タスク1.md', () => true);

    expect(result).toEqual({ kind: 'noop' });
  });

  it('started と switched は入力 rows を破壊しない', () => {
    const startedRows: LogRow[] = [rawRow];
    const switchedRows: LogRow[] = [openTask1];

    const startedBefore = JSON.stringify(startedRows);
    const switchedBefore = JSON.stringify(switchedRows);
    planStartTracking(startedRows, start, 'タスク1', () => false);
    planStartTracking(switchedRows, start, 'タスク2', () => false);

    expect(JSON.stringify(startedRows)).toBe(startedBefore);
    expect(JSON.stringify(switchedRows)).toBe(switchedBefore);
  });

  it('noop の結果を使わず同じ入力で再度呼んでも結果が同じ', () => {
    const rows: LogRow[] = [openTask1];
    const isTargetNote = (entry: TimeLogEntry) => entry.noteLink === 'タスク1';

    const first = planStartTracking(rows, start, 'タスク1', isTargetNote);
    const second = planStartTracking(rows, start, 'タスク1', isTargetNote);

    expect(first).toEqual({ kind: 'noop' });
    expect(second).toEqual(first);
  });

  it('配列上の位置と開始時刻の順位が逆（並べ替え未実施の昇順ログ）でも、開始時刻が最も新しい行を対象にする', () => {
    // 配列上は openTask1（09:00）が上、openTask2（09:30）が下だが、開始時刻は openTask2 の方が新しい。
    const rows: LogRow[] = [openTask1, openTask2];

    const result = planStartTracking(rows, start, 'タスク3', () => false);

    expect(result.kind).toBe('switched');
    if (result.kind !== 'switched') return;
    expect(result.previous).toEqual(openTask2.entry);
    expect(result.rows).toEqual([
      {
        type: 'entry',
        entry: { start, end: null, minutes: null, noteLink: 'タスク3', autoSwitched: false },
      },
      openTask1,
      {
        type: 'entry',
        entry: { ...openTask2.entry, end: start, minutes: 30, autoSwitched: true },
      },
    ]);
  });
});

describe('findNewestOpenEntryIndex / countOpenEntries', () => {
  const entries: TimeLogEntry[] = [
    {
      start: '2026-08-09 09:15',
      end: '2026-08-09 09:30',
      minutes: 15,
      noteLink: 'タスク1',
      autoSwitched: false,
    },
    {
      start: '2026-08-09 10:00',
      end: null,
      minutes: null,
      noteLink: 'タスク2',
      autoSwitched: false,
    },
    {
      start: '2026-08-09 11:00',
      end: null,
      minutes: null,
      noteLink: 'タスク3',
      autoSwitched: false,
    },
  ];

  it('未終了行が複数ある場合、開始時刻が最も新しい行のインデックスを返す', () => {
    expect(findNewestOpenEntryIndex(entries)).toBe(2);
  });

  it('配列上の位置と開始時刻の順位が逆（並べ替え未実施の昇順ログ）でも、開始時刻の大小で判定する', () => {
    const ascending: TimeLogEntry[] = [
      {
        start: '2026-08-09 09:00',
        end: null,
        minutes: null,
        noteLink: 'タスク古い',
        autoSwitched: false,
      },
      {
        start: '2026-08-09 11:00',
        end: null,
        minutes: null,
        noteLink: 'タスク新しい',
        autoSwitched: false,
      },
    ];
    expect(findNewestOpenEntryIndex(ascending)).toBe(1);
  });

  it('未終了行の件数を数える（重複検知用）', () => {
    expect(countOpenEntries(entries)).toBe(2);
  });

  it('未終了行が無ければ-1を返す', () => {
    expect(findNewestOpenEntryIndex([entries[0]])).toBe(-1);
  });
});

describe('closeNewestOpenRow', () => {
  it('最上部の未終了行だけを終了させ、raw行・下位の未終了行はそのまま残す', () => {
    const rows: LogRow[] = [
      { type: 'raw', line: '| broken | row | data | here |' },
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 10:00',
          end: null,
          minutes: null,
          noteLink: 'タスク2',
          autoSwitched: false,
        },
      },
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: null,
          minutes: null,
          noteLink: 'タスク1古い未終了',
          autoSwitched: false,
        },
      },
    ];
    const closed = closeNewestOpenRow(rows, '2026-08-09 10:30', false);
    expect(closed[0]).toEqual(rows[0]);
    expect(closed[1]).toEqual({
      type: 'entry',
      entry: {
        start: '2026-08-09 10:00',
        end: '2026-08-09 10:30',
        minutes: 30,
        noteLink: 'タスク2',
        autoSwitched: false,
      },
    });
    expect(closed[2]).toEqual(rows[2]);
  });

  it('autoSwitched を true で閉じると切替フラグが記録される', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 10:00',
          end: null,
          minutes: null,
          noteLink: 'タスク2',
          autoSwitched: false,
        },
      },
    ];
    const closed = closeNewestOpenRow(rows, '2026-08-09 10:30', true);
    expect((closed[0] as { type: 'entry'; entry: TimeLogEntry }).entry.autoSwitched).toBe(true);
  });

  it('未終了行が無ければ何もしない', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: '2026-08-09 09:30',
          minutes: 30,
          noteLink: 'タスク1',
          autoSwitched: false,
        },
      },
    ];
    expect(closeNewestOpenRow(rows, '2026-08-09 10:00', false)).toEqual(rows);
  });

  it('配列上の位置と開始時刻の順位が逆（並べ替え未実施の昇順ログ）でも、開始時刻が最も新しい行を閉じる', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: null,
          minutes: null,
          noteLink: 'タスク古い',
          autoSwitched: false,
        },
      },
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 10:00',
          end: null,
          minutes: null,
          noteLink: 'タスク新しい',
          autoSwitched: false,
        },
      },
    ];
    const closed = closeNewestOpenRow(rows, '2026-08-09 10:30', false);
    expect(closed[0]).toEqual(rows[0]);
    expect(closed[1]).toEqual({
      type: 'entry',
      entry: {
        start: '2026-08-09 10:00',
        end: '2026-08-09 10:30',
        minutes: 30,
        noteLink: 'タスク新しい',
        autoSwitched: false,
      },
    });
  });
});

describe('closeOpenRowAt', () => {
  it('指定インデックスの未終了行が最下部でなくても終了させる', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: null,
          minutes: null,
          noteLink: 'タスク1',
          autoSwitched: false,
        },
      },
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 10:00',
          end: null,
          minutes: null,
          noteLink: 'タスク2',
          autoSwitched: false,
        },
      },
    ];
    const closed = closeOpenRowAt(rows, 0, '2026-08-09 09:30', false);
    expect(closed[0]).toEqual({
      type: 'entry',
      entry: {
        start: '2026-08-09 09:00',
        end: '2026-08-09 09:30',
        minutes: 30,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    });
    expect(closed[1]).toEqual(rows[1]);
  });

  it('指定インデックスが既に終了済みの行なら何もしない', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: '2026-08-09 09:30',
          minutes: 30,
          noteLink: 'タスク1',
          autoSwitched: false,
        },
      },
    ];
    expect(closeOpenRowAt(rows, 0, '2026-08-09 10:00', false)).toEqual(rows);
  });

  it('指定インデックスが raw 行なら何もしない', () => {
    const rows: LogRow[] = [{ type: 'raw', line: '| broken | row |' }];
    expect(closeOpenRowAt(rows, 0, '2026-08-09 10:00', false)).toEqual(rows);
  });
});

describe('undoLastAction', () => {
  it('切替フラグが立っている場合、直上の行を削除し前タスクの計測を再開する', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 10:00',
          end: null,
          minutes: null,
          noteLink: 'タスク2',
          autoSwitched: false,
        },
      },
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: '2026-08-09 10:00',
          minutes: 60,
          noteLink: 'タスク1',
          autoSwitched: true,
        },
      },
    ];
    const undone = undoLastAction(rows);
    expect(undone).toEqual({
      kind: 'removed',
      rows: [
        {
          type: 'entry',
          entry: {
            start: '2026-08-09 09:00',
            end: null,
            minutes: null,
            noteLink: 'タスク1',
            autoSwitched: false,
          },
        },
      ],
      entry: {
        start: '2026-08-09 10:00',
        end: null,
        minutes: null,
        noteLink: 'タスク2',
        autoSwitched: false,
      },
      reopened: {
        start: '2026-08-09 09:00',
        end: null,
        minutes: null,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    });
  });

  it('最上部の未終了行と自動切替行の間に raw 行があっても、それを飛ばして前タスクを再開する', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 10:00',
          end: null,
          minutes: null,
          noteLink: 'タスク2',
          autoSwitched: false,
        },
      },
      { type: 'raw', line: '| broken | row |' },
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: '2026-08-09 10:00',
          minutes: 60,
          noteLink: 'タスク1',
          autoSwitched: true,
        },
      },
    ];

    const undone = undoLastAction(rows);

    expect(undone).toEqual({
      kind: 'removed',
      rows: [
        { type: 'raw', line: '| broken | row |' },
        {
          type: 'entry',
          entry: {
            start: '2026-08-09 09:00',
            end: null,
            minutes: null,
            noteLink: 'タスク1',
            autoSwitched: false,
          },
        },
      ],
      entry: {
        start: '2026-08-09 10:00',
        end: null,
        minutes: null,
        noteLink: 'タスク2',
        autoSwitched: false,
      },
      reopened: {
        start: '2026-08-09 09:00',
        end: null,
        minutes: null,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    });
  });

  it('切替フラグが立っていない場合（同一分内の偶然の一致でも）は直上の行を削除するだけ', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 10:00',
          end: null,
          minutes: null,
          noteLink: 'タスク2',
          autoSwitched: false,
        },
      },
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: '2026-08-09 10:00',
          minutes: 60,
          noteLink: 'タスク1',
          autoSwitched: false,
        },
      },
    ];
    expect(undoLastAction(rows)).toEqual({
      kind: 'removed',
      rows: [rows[1]],
      entry: {
        start: '2026-08-09 10:00',
        end: null,
        minutes: null,
        noteLink: 'タスク2',
        autoSwitched: false,
      },
      reopened: null,
    });
  });

  it('最初の1行しかない場合は単に削除する', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: null,
          minutes: null,
          noteLink: 'タスク1',
          autoSwitched: false,
        },
      },
    ];
    expect(undoLastAction(rows)).toEqual({
      kind: 'removed',
      rows: [],
      entry: {
        start: '2026-08-09 09:00',
        end: null,
        minutes: null,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
      reopened: null,
    });
  });

  it('空のログでは何もしない', () => {
    expect(undoLastAction([])).toEqual({ kind: 'none' });
  });

  it('raw行のみのログでは何もしない', () => {
    expect(undoLastAction([{ type: 'raw', line: '| broken | row |' }])).toEqual({ kind: 'none' });
  });

  it('raw行（壊れた行）は取り消し操作の影響を受けず保持される', () => {
    const rows: LogRow[] = [
      { type: 'raw', line: '| broken | row | data | here |' },
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 10:00',
          end: null,
          minutes: null,
          noteLink: 'タスク2',
          autoSwitched: false,
        },
      },
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: '2026-08-09 10:00',
          minutes: 60,
          noteLink: 'タスク1',
          autoSwitched: true,
        },
      },
    ];
    const undone = undoLastAction(rows);
    expect(undone).toEqual({
      kind: 'removed',
      rows: [
        { type: 'raw', line: '| broken | row | data | here |' },
        {
          type: 'entry',
          entry: {
            start: '2026-08-09 09:00',
            end: null,
            minutes: null,
            noteLink: 'タスク1',
            autoSwitched: false,
          },
        },
      ],
      entry: {
        start: '2026-08-09 10:00',
        end: null,
        minutes: null,
        noteLink: 'タスク2',
        autoSwitched: false,
      },
      reopened: {
        start: '2026-08-09 09:00',
        end: null,
        minutes: null,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    });
  });

  it('最上部の行が閉じている場合、終了と分をクリアして再オープンする', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: '2026-08-09 10:00',
          minutes: 60,
          noteLink: 'タスク1',
          autoSwitched: false,
        },
      },
    ];

    expect(undoLastAction(rows)).toEqual({
      kind: 'reopened',
      rows: [
        {
          type: 'entry',
          entry: {
            start: '2026-08-09 09:00',
            end: null,
            minutes: null,
            noteLink: 'タスク1',
            autoSwitched: false,
          },
        },
      ],
      entry: {
        start: '2026-08-09 09:00',
        end: null,
        minutes: null,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    });
  });

  it('閉じた最上部の行のautoSwitchedも再オープン時にfalseへ戻す', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: '2026-08-09 10:00',
          minutes: 60,
          noteLink: 'タスク1',
          autoSwitched: true,
        },
      },
    ];

    const undone = undoLastAction(rows);
    expect(undone.kind).toBe('reopened');
    if (undone.kind === 'reopened') {
      expect(undone.entry.autoSwitched).toBe(false);
      expect(undone.rows[0]).toEqual({ type: 'entry', entry: undone.entry });
    }
  });

  it('再オープン後にもう一度呼ぶと開始の取り消しになる', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: '2026-08-09 10:00',
          minutes: 60,
          noteLink: 'タスク1',
          autoSwitched: false,
        },
      },
    ];

    const firstUndo = undoLastAction(rows);
    expect(firstUndo.kind).toBe('reopened');
    if (firstUndo.kind !== 'reopened') return;

    expect(undoLastAction(firstUndo.rows)).toEqual({
      kind: 'removed',
      rows: [],
      entry: firstUndo.entry,
      reopened: null,
    });
  });

  it('閉じた最上部の行の下に未終了行があれば、再オープン後に2件になる', () => {
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: '2026-08-09 10:00',
          minutes: 60,
          noteLink: 'タスク2',
          autoSwitched: false,
        },
      },
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 08:00',
          end: null,
          minutes: null,
          noteLink: 'タスク1',
          autoSwitched: false,
        },
      },
    ];

    const undone = undoLastAction(rows);
    expect(undone.kind).toBe('reopened');
    if (undone.kind === 'reopened') {
      expect(
        undone.rows.filter((row) => row.type === 'entry' && row.entry.end === null),
      ).toHaveLength(2);
    }
  });

  it('配列上の位置と開始時刻の順位が逆（並べ替え未実施の昇順ログ）でも、開始時刻が最も新しい行を対象にする（基準58）', () => {
    // 配列上は最下部（タスク2、10:00開始）が、開始時刻では最も新しい。
    const rows: LogRow[] = [
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 09:00',
          end: '2026-08-09 10:00',
          minutes: 60,
          noteLink: 'タスク1',
          autoSwitched: true,
        },
      },
      {
        type: 'entry',
        entry: {
          start: '2026-08-09 10:00',
          end: null,
          minutes: null,
          noteLink: 'タスク2',
          autoSwitched: false,
        },
      },
    ];

    const undone = undoLastAction(rows);

    expect(undone).toEqual({
      kind: 'removed',
      rows: [
        {
          type: 'entry',
          entry: {
            start: '2026-08-09 09:00',
            end: null,
            minutes: null,
            noteLink: 'タスク1',
            autoSwitched: false,
          },
        },
      ],
      entry: {
        start: '2026-08-09 10:00',
        end: null,
        minutes: null,
        noteLink: 'タスク2',
        autoSwitched: false,
      },
      reopened: {
        start: '2026-08-09 09:00',
        end: null,
        minutes: null,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    });
  });
});

describe('normalizeLog', () => {
  it('列の余分な空白、末尾改行、旧ヘッダー・区切り行の表記差を吸収する', () => {
    const variant = `|開始|終了|分|ノート|切替|
| :--- | ---: | --- | --- | :--- |
| 2026-08-09 09:00  |  2026-08-09 10:00 | 60 | [[タスク1]] | 自動切替 |`;
    const canonical = `| 開始 | 終了 | 分 | 対象ノート | 終了理由 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:00 | 2026-08-09 10:00 | 60 | [[タスク1]] | 自動切替 |
`;

    expect(normalizeLog(variant)).toBe(canonical);
    expect(normalizeLog(`${variant}\n`)).toBe(canonical);
  });

  it('エントリの実際の変更は異なる文字列になる', () => {
    const original = `| 開始 | 終了 | 分 | 対象ノート | 終了理由 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:00 | 2026-08-09 10:00 | 60 | [[タスク1]] |  |`;
    const changed = original.replace('10:00', '10:01');

    expect(normalizeLog(original)).not.toBe(normalizeLog(changed));
  });

  it('raw行の内容を失わない', () => {
    const rawLine = '  | not-a-date | 2026-08-09 10:00 | 60 | [[タスク1]] |  |  ';
    const content = `| 開始 | 終了 | 分 | 対象ノート | 終了理由 |\n${rawLine}`;

    expect(normalizeLog(content)).toContain(rawLine);
  });
});

describe('logRewriteFor', () => {
  it('内容がすでに正規形と一致する場合は null を返す', () => {
    const rows = parseLogRows(VALID_LOG);
    expect(logRewriteFor(VALID_LOG, rows)).toBeNull();
  });

  it('分列だけが古い場合は開始・終了から再算出した正規形を返す', () => {
    const stale = `| 開始 | 終了 | 分 | 対象ノート | 終了理由 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:00 | 2026-08-09 10:00 | 999 | [[タスク1]] |  |
`;
    const rows = parseLogRows(stale);
    const rewrite = logRewriteFor(stale, rows);
    expect(rewrite).not.toBeNull();
    expect(rewrite).toContain('| 2026-08-09 09:00 | 2026-08-09 10:00 | 60 | [[タスク1]] |  |');
  });

  it('エントリ行が1件も無いファイルは書き戻し対象にしない（raw行のみ）', () => {
    const content = '# ただのノート\n\n本文だけで表が無い。';
    const rows = parseLogRows(content);
    expect(logRewriteFor(content, rows)).toBeNull();
  });

  it('エントリ行が1件も無いファイルは書き戻し対象にしない（空文字列）', () => {
    expect(logRewriteFor('', parseLogRows(''))).toBeNull();
  });

  it('壊れた行が混在していても、書き戻す正規形にその行が原文のまま残る', () => {
    const rawLine = '| not-a-date | 2026-08-09 10:00 | 60 | [[タスク1]] |  |';
    const stale = `| 開始 | 終了 | 分 | 対象ノート | 終了理由 |
| --- | --- | --- | --- | --- |
${rawLine}
| 2026-08-09 09:00 | 2026-08-09 10:00 | 999 | [[タスク2]] |  |
`;
    const rows = parseLogRows(stale);
    const rewrite = logRewriteFor(stale, rows);
    expect(rewrite).not.toBeNull();
    expect(rewrite).toContain(rawLine);
  });

  it('返した正規形をもう一度通すと null になる（冪等）', () => {
    const stale = `| 開始 | 終了 | 分 | 対象ノート | 終了理由 |
| --- | --- | --- | --- | --- |
| 2026-08-09 09:00 | 2026-08-09 10:00 | 999 | [[タスク1]] |  |
`;
    const rows = parseLogRows(stale);
    const rewrite = logRewriteFor(stale, rows);
    expect(rewrite).not.toBeNull();
    const rewrittenRows = parseLogRows(rewrite as string);
    expect(logRewriteFor(rewrite as string, rewrittenRows)).toBeNull();
  });
});

describe('entriesOf / hasEntryRow', () => {
  const rows = parseLogRows(`| 開始 | 終了 | 分 | 対象ノート | 終了理由 |
| --- | --- | --- | --- | --- |
| 2026-08-09 13:00 |  |  | [[タスク2]] |  |
壊れた行
| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] |  |
`);

  it('エントリ行だけを元の順序で取り出す', () => {
    expect(entriesOf(rows).map((entry) => entry.noteLink)).toEqual(['タスク2', 'タスク1']);
  });

  it('エントリ行が1件でもあれば true を返す', () => {
    expect(hasEntryRow(rows)).toBe(true);
  });

  it('エントリ行がなければ（壊れた行だけ・空でも）空配列と false を返す', () => {
    const onlyRaw = parseLogRows('壊れた行\n| a | b |\n');
    expect(entriesOf(onlyRaw)).toEqual([]);
    expect(hasEntryRow(onlyRaw)).toBe(false);
    expect(entriesOf([])).toEqual([]);
    expect(hasEntryRow([])).toBe(false);
  });
});

describe('hasOpenEntryWhere / findOpenRowIndexWhere', () => {
  const closed = '| 2026-08-09 09:15 | 2026-08-09 10:45 | 90 | [[タスク1]] |  |';
  const open1 = '| 2026-08-09 13:00 |  |  | [[タスク1]] |  |';
  const open2 = '| 2026-08-09 14:00 |  |  | [[タスク2]] |  |';
  // 0: 壊れた行, 1: タスク1の終了行, 2: タスク1の未終了行, 3: タスク2の未終了行
  const rows = parseLogRows(['壊れた行', closed, open1, open2].join('\n'));
  const entries = entriesOf(rows);
  const isTask = (noteLink: string) => (entry: TimeLogEntry) => entry.noteLink === noteLink;

  it('終了済みの行は条件に合っても未終了として数えない', () => {
    const closedOnly = entriesOf(parseLogRows(closed));
    expect(hasOpenEntryWhere(closedOnly, isTask('タスク1'))).toBe(false);
    expect(findOpenRowIndexWhere(parseLogRows(closed), isTask('タスク1'))).toBe(-1);
  });

  it('終了行と未終了行が混在していても、条件に合う未終了エントリを見つける', () => {
    expect(hasOpenEntryWhere(entries, isTask('タスク1'))).toBe(true);
    expect(hasOpenEntryWhere(entries, isTask('タスク2'))).toBe(true);
  });

  it('条件に合う未終了エントリがなければ false / -1 を返す', () => {
    expect(hasOpenEntryWhere(entries, isTask('タスク3'))).toBe(false);
    expect(findOpenRowIndexWhere(rows, isTask('タスク3'))).toBe(-1);
  });

  it('エントリがなければ false / -1 を返す', () => {
    expect(hasOpenEntryWhere([], () => true)).toBe(false);
    expect(findOpenRowIndexWhere([], () => true)).toBe(-1);
    expect(findOpenRowIndexWhere(parseLogRows('壊れた行'), () => true)).toBe(-1);
  });

  it('壊れた行と終了行を飛ばし、条件に合う未終了行の配列上のインデックスを返す', () => {
    expect(findOpenRowIndexWhere(rows, isTask('タスク1'))).toBe(2);
    expect(findOpenRowIndexWhere(rows, isTask('タスク2'))).toBe(3);
  });

  it('条件に合う未終了行が複数あるときは配列上で最初の行を返す（最上部の行に限らない）', () => {
    expect(findOpenRowIndexWhere(rows, () => true)).toBe(2);
    const duplicated = parseLogRows([closed, open1, open1].join('\n'));
    expect(findOpenRowIndexWhere(duplicated, isTask('タスク1'))).toBe(1);
  });
});
