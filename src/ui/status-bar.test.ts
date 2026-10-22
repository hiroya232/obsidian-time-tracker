import { describe, expect, it } from 'vitest';
import type { TimeLogEntry } from '../core/log';
import { StatusBar, type StatusBarItem } from './status-bar';

class FakeItem implements StatusBarItem {
  readonly classes: string[] = [];
  text = '';

  addClass(...classes: string[]): void {
    this.classes.push(...classes);
  }

  setText(text: string): void {
    this.text = text;
  }
}

function openEntry(start: string, noteLink: string): TimeLogEntry {
  return { start, end: null, minutes: null, noteLink, autoSwitched: false };
}

function closedEntry(start: string, end: string, noteLink: string): TimeLogEntry {
  return { start, end, minutes: 30, noteLink, autoSwitched: false };
}

function setup() {
  let nowMs = new Date(2026, 7, 18, 10, 23, 45).getTime();
  const item = new FakeItem();
  const statusBar = new StatusBar(item, () => new Date(nowMs));
  return {
    item,
    statusBar,
    advance: (ms: number) => {
      nowMs += ms;
    },
  };
}

describe('StatusBar', () => {
  it('ステータスバー項目へ専用の CSS クラスを付ける', () => {
    const { item } = setup();

    expect(item.classes).toEqual(['time-tracker-status-bar-item']);
  });

  it('未終了行が無ければ計測中ではなく、表示は空になる', () => {
    const { item, statusBar } = setup();

    statusBar.refresh([closedEntry('2026-08-18 09:00', '2026-08-18 09:30', 'Alpha')]);

    expect(statusBar.isTracking()).toBe(false);
    expect(item.text).toBe('');
  });

  it('未終了行があれば計測中になり、ノートと経過時間を表示する', () => {
    const { item, statusBar } = setup();

    statusBar.refresh([openEntry('2026-08-18 09:00', 'Alpha')]);

    expect(statusBar.isTracking()).toBe(true);
    expect(item.text).toBe('⏱ Alpha 01:23:45');
  });

  it('未終了行が複数あるときは、開始時刻が最も新しいものを表示する', () => {
    const { item, statusBar } = setup();

    statusBar.refresh([
      openEntry('2026-08-18 08:00', 'Beta'),
      openEntry('2026-08-18 09:00', 'Alpha'),
      closedEntry('2026-08-18 10:00', '2026-08-18 10:10', 'Gamma'),
    ]);

    expect(item.text).toBe('⏱ Alpha 01:23:45');
  });

  it('tick で経過時間が現在時刻まで進む', () => {
    const { item, statusBar, advance } = setup();
    statusBar.refresh([openEntry('2026-08-18 09:00', 'Alpha')]);

    advance(15_000);
    statusBar.tick();

    expect(item.text).toBe('⏱ Alpha 01:24:00');
  });

  it('計測が終わったログで更新すると、計測中ではなくなり表示が消える', () => {
    const { item, statusBar } = setup();
    statusBar.refresh([openEntry('2026-08-18 09:00', 'Alpha')]);

    statusBar.refresh([closedEntry('2026-08-18 09:00', '2026-08-18 09:30', 'Alpha')]);

    expect(statusBar.isTracking()).toBe(false);
    expect(item.text).toBe('');
  });

  it('計測中でなければ tick は表示を空のままにする', () => {
    const { item, statusBar, advance } = setup();

    advance(60_000);
    statusBar.tick();

    expect(item.text).toBe('');
  });
});
