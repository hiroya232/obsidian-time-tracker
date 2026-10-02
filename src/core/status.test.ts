import { describe, expect, it } from 'vitest';
import {
  pausedStatusFor,
  STATUS_COMPLETED,
  STATUS_IN_PROGRESS,
  STATUS_PAUSED,
  wrapLikeCurrent,
} from './status';

describe('wrapLikeCurrent', () => {
  it('現在値が配列なら要素数1の配列で返す', () => {
    expect(wrapLikeCurrent([STATUS_IN_PROGRESS], STATUS_PAUSED)).toEqual([STATUS_PAUSED]);
  });

  it('現在値が配列でなければスカラーのまま返す', () => {
    expect(wrapLikeCurrent(STATUS_IN_PROGRESS, STATUS_PAUSED)).toBe(STATUS_PAUSED);
  });

  it('デフォルト値と異なる設定値にも追従する', () => {
    expect(wrapLikeCurrent('OnHold', 'InProgress')).toBe('InProgress');
  });
});

describe('pausedStatusFor', () => {
  it('着手中なら保留を返す', () => {
    expect(pausedStatusFor(STATUS_IN_PROGRESS, STATUS_IN_PROGRESS, STATUS_PAUSED)).toBe(
      STATUS_PAUSED,
    );
  });

  it('完了なら上書きしない', () => {
    expect(pausedStatusFor(STATUS_COMPLETED, STATUS_IN_PROGRESS, STATUS_PAUSED)).toBeNull();
  });

  it('Backlogなら上書きしない', () => {
    expect(pausedStatusFor('10_Backlog', STATUS_IN_PROGRESS, STATUS_PAUSED)).toBeNull();
  });

  it('既に保留なら上書きしない', () => {
    expect(pausedStatusFor(STATUS_PAUSED, STATUS_IN_PROGRESS, STATUS_PAUSED)).toBeNull();
  });

  it('undefinedなら上書きしない', () => {
    expect(pausedStatusFor(undefined, STATUS_IN_PROGRESS, STATUS_PAUSED)).toBeNull();
  });

  it('nullなら上書きしない', () => {
    expect(pausedStatusFor(null, STATUS_IN_PROGRESS, STATUS_PAUSED)).toBeNull();
  });

  it('文字列以外（数値）なら上書きしない', () => {
    expect(pausedStatusFor(1, STATUS_IN_PROGRESS, STATUS_PAUSED)).toBeNull();
  });

  it('リスト型（要素数1の配列）で着手中なら要素数1の配列で保留を返す', () => {
    expect(pausedStatusFor([STATUS_IN_PROGRESS], STATUS_IN_PROGRESS, STATUS_PAUSED)).toEqual([
      STATUS_PAUSED,
    ]);
  });

  it('リスト型（要素数1の配列）で着手中以外なら上書きしない', () => {
    expect(pausedStatusFor([STATUS_COMPLETED], STATUS_IN_PROGRESS, STATUS_PAUSED)).toBeNull();
  });

  it('要素数2以上の配列は非対応として上書きしない', () => {
    expect(
      pausedStatusFor([STATUS_IN_PROGRESS, STATUS_PAUSED], STATUS_IN_PROGRESS, STATUS_PAUSED),
    ).toBeNull();
  });

  it('空配列は上書きしない', () => {
    expect(pausedStatusFor([], STATUS_IN_PROGRESS, STATUS_PAUSED)).toBeNull();
  });

  it('デフォルト値と異なる設定値にも追従する', () => {
    expect(pausedStatusFor('InProgress', 'InProgress', 'OnHold')).toBe('OnHold');
  });
});
