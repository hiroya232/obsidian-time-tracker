import { describe, expect, it } from 'vitest';
import { aggregateByNote } from './aggregate';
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

  it('時間・小数2桁に丸める', () => {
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
    expect(result.get('タスク1')).toBe(1.08);
  });
});
