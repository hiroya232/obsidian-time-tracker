import { describe, expect, it } from 'vitest';
import { aggregateByNote, aggregateByNoteAndDate } from './aggregate';
import { TimeLogEntry } from './log';

describe('aggregateByNote', () => {
  it('同じノートの複数セッションを合計する', () => {
    const entries: TimeLogEntry[] = [
      {
        start: '2026-08-09 09:00',
        end: '2026-08-09 10:00',
        minutes: 60,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
      {
        start: '2026-08-09 13:00',
        end: '2026-08-09 13:30',
        minutes: 30,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    ];
    const result = aggregateByNote(entries);
    expect(result.get('タスク1')).toBe(1.5);
  });

  it('ノートごとに独立して集計する', () => {
    const entries: TimeLogEntry[] = [
      {
        start: '2026-08-09 09:00',
        end: '2026-08-09 10:00',
        minutes: 60,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
      {
        start: '2026-08-09 13:00',
        end: '2026-08-09 13:45',
        minutes: 45,
        noteLink: 'タスク2',
        autoSwitched: false,
      },
    ];
    const result = aggregateByNote(entries);
    expect(result.get('タスク1')).toBe(1);
    expect(result.get('タスク2')).toBe(0.75);
  });

  it('未終了行は集計に含めない', () => {
    const entries: TimeLogEntry[] = [
      {
        start: '2026-08-09 09:00',
        end: '2026-08-09 10:00',
        minutes: 60,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
      {
        start: '2026-08-09 13:00',
        end: null,
        minutes: null,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    ];
    const result = aggregateByNote(entries);
    expect(result.get('タスク1')).toBe(1);
  });

  it('エントリが無ければ空のMapを返す', () => {
    expect(aggregateByNote([]).size).toBe(0);
  });

  it('0.25時間刻みに丸める', () => {
    const entries: TimeLogEntry[] = [
      {
        start: '2026-08-09 09:00',
        end: '2026-08-09 10:05',
        minutes: 65,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    ];
    const result = aggregateByNote(entries);
    expect(result.get('タスク1')).toBe(1);
  });

  it('合計後に1回だけ丸める（セッションごとに丸めると値が過大になる）', () => {
    const entries: TimeLogEntry[] = Array.from({ length: 6 }, (_, i) => {
      const hour = String(9 + i).padStart(2, '0');
      return {
        start: `2026-08-09 ${hour}:00`,
        end: `2026-08-09 ${hour}:10`,
        minutes: 10,
        noteLink: 'タスク1',
        autoSwitched: false,
      };
    });
    const result = aggregateByNote(entries);
    // 10分刻みは単体では0.25時間側に丸まるが、6セッション合計60分は1時間ちょうど。
    // セッションごとに丸めていれば 0.25 * 6 = 1.5 になってしまう。
    expect(result.get('タスク1')).toBe(1);
  });
});

describe('aggregateByNoteAndDate', () => {
  it('同一ノート・同一日の複数セッションを1要素に合算する', () => {
    const entries: TimeLogEntry[] = [
      {
        start: '2026-08-17 09:00',
        end: '2026-08-17 10:00',
        minutes: 60,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
      {
        start: '2026-08-17 13:00',
        end: '2026-08-17 13:30',
        minutes: 30,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    ];
    const result = aggregateByNoteAndDate(entries);
    expect(result.get('タスク1')).toEqual(['2026-08-17 90']);
  });

  it('日をまたぐセッションは開始日に全量を計上する', () => {
    const entries: TimeLogEntry[] = [
      {
        start: '2026-08-17 23:30',
        end: '2026-08-18 00:30',
        minutes: 60,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    ];
    const result = aggregateByNoteAndDate(entries);
    expect(result.get('タスク1')).toEqual(['2026-08-17 60']);
  });

  it('複数日の記録を日付降順（新しい順）で返す', () => {
    const entries: TimeLogEntry[] = [
      {
        start: '2026-08-14 09:00',
        end: '2026-08-14 10:00',
        minutes: 60,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
      {
        start: '2026-08-17 09:00',
        end: '2026-08-17 10:30',
        minutes: 90,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
      {
        start: '2026-08-16 09:00',
        end: '2026-08-16 09:45',
        minutes: 45,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    ];
    const result = aggregateByNoteAndDate(entries);
    expect(result.get('タスク1')).toEqual(['2026-08-17 90', '2026-08-16 45', '2026-08-14 60']);
  });

  it('未終了行は集計に含めない', () => {
    const entries: TimeLogEntry[] = [
      {
        start: '2026-08-17 09:00',
        end: '2026-08-17 10:00',
        minutes: 60,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
      {
        start: '2026-08-17 13:00',
        end: null,
        minutes: null,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    ];
    const result = aggregateByNoteAndDate(entries);
    expect(result.get('タスク1')).toEqual(['2026-08-17 60']);
  });

  it('ノートごとに独立して集計する', () => {
    const entries: TimeLogEntry[] = [
      {
        start: '2026-08-17 09:00',
        end: '2026-08-17 10:00',
        minutes: 60,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
      {
        start: '2026-08-17 09:00',
        end: '2026-08-17 09:45',
        minutes: 45,
        noteLink: 'タスク2',
        autoSwitched: false,
      },
    ];
    const result = aggregateByNoteAndDate(entries);
    expect(result.get('タスク1')).toEqual(['2026-08-17 60']);
    expect(result.get('タスク2')).toEqual(['2026-08-17 45']);
  });

  it('canonicalLink で異なるリンク表記のノートを1件に統合する', () => {
    const entries: TimeLogEntry[] = [
      {
        start: '2026-08-17 09:00',
        end: '2026-08-17 10:00',
        minutes: 60,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
      {
        start: '2026-08-17 13:00',
        end: '2026-08-17 13:30',
        minutes: 30,
        noteLink: 'タスク1.md',
        autoSwitched: false,
      },
    ];
    const result = aggregateByNoteAndDate(entries, () => 'タスク1');
    expect(result.get('タスク1')).toEqual(['2026-08-17 90']);
  });

  it('分は整数のまま保持し、時間へ丸めない', () => {
    const entries: TimeLogEntry[] = [
      {
        start: '2026-08-17 09:00',
        end: '2026-08-17 10:05',
        minutes: 65,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
      {
        start: '2026-08-17 11:00',
        end: '2026-08-17 11:40',
        minutes: 40,
        noteLink: 'タスク1',
        autoSwitched: false,
      },
    ];
    const result = aggregateByNoteAndDate(entries);
    expect(result.get('タスク1')).toEqual(['2026-08-17 105']);
  });

  it('エントリが無ければ空のMapを返す', () => {
    expect(aggregateByNoteAndDate([]).size).toBe(0);
  });
});
