import { describe, expect, it } from 'vitest';
import { pausedStatusFor, STATUS_COMPLETED, STATUS_IN_PROGRESS, STATUS_PAUSED } from './status';

describe('pausedStatusFor', () => {
  it('着手中なら保留を返す', () => {
    expect(pausedStatusFor(STATUS_IN_PROGRESS)).toBe(STATUS_PAUSED);
  });

  it('完了なら上書きしない', () => {
    expect(pausedStatusFor(STATUS_COMPLETED)).toBeNull();
  });

  it('Backlogなら上書きしない', () => {
    expect(pausedStatusFor('10_Backlog')).toBeNull();
  });

  it('既に保留なら上書きしない', () => {
    expect(pausedStatusFor(STATUS_PAUSED)).toBeNull();
  });

  it('undefinedなら上書きしない', () => {
    expect(pausedStatusFor(undefined)).toBeNull();
  });

  it('nullなら上書きしない', () => {
    expect(pausedStatusFor(null)).toBeNull();
  });

  it('文字列以外（数値）なら上書きしない', () => {
    expect(pausedStatusFor(1)).toBeNull();
  });

  it('リスト型（要素数1の配列）で着手中なら保留を返す', () => {
    expect(pausedStatusFor([STATUS_IN_PROGRESS])).toBe(STATUS_PAUSED);
  });

  it('リスト型（要素数1の配列）で着手中以外なら上書きしない', () => {
    expect(pausedStatusFor([STATUS_COMPLETED])).toBeNull();
  });

  it('要素数2以上の配列は非対応として上書きしない', () => {
    expect(pausedStatusFor([STATUS_IN_PROGRESS, STATUS_PAUSED])).toBeNull();
  });

  it('空配列は上書きしない', () => {
    expect(pausedStatusFor([])).toBeNull();
  });
});
