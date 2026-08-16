import { describe, expect, it } from 'vitest';
import {
  diffMinutes,
  formatDate,
  formatDateTime,
  formatElapsed,
  isValidDateTime,
  minutesToHours,
  parseDateTime,
  parseDateTimeMs,
} from './duration';

describe('formatDateTime', () => {
  it('YYYY-MM-DD HH:mm 形式にゼロ埋めして整形する', () => {
    expect(formatDateTime(new Date(2026, 0, 5, 9, 3))).toBe('2026-01-05 09:03');
  });
});

describe('formatDate', () => {
  it('YYYY-MM-DD 形式にゼロ埋めして整形する', () => {
    expect(formatDate(new Date(2026, 0, 5, 9, 3))).toBe('2026-01-05');
  });
});

describe('parseDateTime / diffMinutes', () => {
  it('開始・終了の分単位の差分を計算する', () => {
    expect(diffMinutes('2026-08-09 09:15', '2026-08-09 10:45')).toBe(90);
  });

  it('極短時間（0分）のセッションも0として扱う', () => {
    expect(diffMinutes('2026-08-09 09:15', '2026-08-09 09:15')).toBe(0);
  });

  it('日をまたぐ差分も計算できる', () => {
    expect(diffMinutes('2026-08-09 23:50', '2026-08-10 00:10')).toBe(20);
  });

  it('parseDateTimeはローカル日時としてパースする', () => {
    const date = parseDateTime('2026-08-09 09:15');
    expect(date.getFullYear()).toBe(2026);
    expect(date.getMonth()).toBe(7);
    expect(date.getDate()).toBe(9);
    expect(date.getHours()).toBe(9);
    expect(date.getMinutes()).toBe(15);
  });
});

describe('parseDateTimeMs', () => {
  it('ローカル日時のエポックミリ秒を返す', () => {
    expect(parseDateTimeMs('2026-08-09 09:15')).toBe(new Date(2026, 7, 9, 9, 15).getTime());
  });

  it('差分を分に換算できる（parseDateTime 経由と一致する）', () => {
    const start = parseDateTimeMs('2026-08-09 23:50');
    const end = parseDateTimeMs('2026-08-10 00:10');
    expect(start).not.toBeNull();
    expect(end).not.toBeNull();
    expect(Math.round(((end as number) - (start as number)) / 60000)).toBe(
      diffMinutes('2026-08-09 23:50', '2026-08-10 00:10'),
    );
  });

  it('存在しない日時は null', () => {
    expect(parseDateTimeMs('2026-02-31 09:00')).toBeNull();
    expect(parseDateTimeMs('2026-13-01 09:00')).toBeNull();
    expect(parseDateTimeMs('2026-08-09 25:00')).toBeNull();
  });

  it('形式が違う文字列は null', () => {
    expect(parseDateTimeMs('not-a-date')).toBeNull();
    expect(parseDateTimeMs('2026-08-09')).toBeNull();
    expect(parseDateTimeMs('2026-08-09 09:15:00')).toBeNull();
    expect(parseDateTimeMs('')).toBeNull();
  });
});

describe('isValidDateTime', () => {
  it('形式が正しく実在する日時はtrue', () => {
    expect(isValidDateTime('2026-08-09 09:15')).toBe(true);
  });

  it('存在しない日（2月31日）はfalse', () => {
    expect(isValidDateTime('2026-02-31 09:00')).toBe(false);
  });

  it('存在しない月（13月）はfalse', () => {
    expect(isValidDateTime('2026-13-01 09:00')).toBe(false);
  });

  it('範囲外の時刻（25時）はfalse', () => {
    expect(isValidDateTime('2026-08-09 25:00')).toBe(false);
  });

  it('形式自体が違う文字列はfalse', () => {
    expect(isValidDateTime('not-a-date')).toBe(false);
  });
});

describe('minutesToHours', () => {
  it('時間・小数2桁に丸める', () => {
    expect(minutesToHours(125)).toBe(2.08);
  });

  it('0分は0時間になる', () => {
    expect(minutesToHours(0)).toBe(0);
  });

  it('端数を四捨五入する', () => {
    expect(minutesToHours(90)).toBe(1.5);
  });
});

describe('formatElapsed', () => {
  it('HH:MM:SS 形式に整形する', () => {
    expect(formatElapsed(3661000)).toBe('01:01:01');
  });

  it('0ミリ秒は00:00:00になる', () => {
    expect(formatElapsed(0)).toBe('00:00:00');
  });

  it('負の値は0として扱う', () => {
    expect(formatElapsed(-1000)).toBe('00:00:00');
  });

  it('1時間未満は分秒のみ変化する', () => {
    expect(formatElapsed(65000)).toBe('00:01:05');
  });
});
