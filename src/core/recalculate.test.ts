import { describe, expect, it } from 'vitest';
import {
  actualHoursUpdateFor,
  dailyMinutesUpdateFor,
  frontmatterListPropertyValueFor,
  frontmatterPropertyValueFor,
  type RecalculateSummary,
  recalculateSummaryDetail,
} from './recalculate';

describe('frontmatterPropertyValueFor', () => {
  it('frontmatter内の数値プロパティを数値として読む', () => {
    expect(
      frontmatterPropertyValueFor('---\nactual_workload: 1.33\n---\n本文', 'actual_workload'),
    ).toEqual({ present: true, value: 1.33 });
  });

  it('nullや空値は存在するnullとして読む', () => {
    expect(
      frontmatterPropertyValueFor('---\nactual_workload: null\n---', 'actual_workload'),
    ).toEqual({
      present: true,
      value: null,
    });
    expect(frontmatterPropertyValueFor('---\nactual_workload:\n---', 'actual_workload')).toEqual({
      present: true,
      value: null,
    });
  });

  it('プロパティがない場合は未存在として読む', () => {
    expect(frontmatterPropertyValueFor('---\nstatus: Done\n---', 'actual_workload')).toEqual({
      present: false,
      value: undefined,
    });
  });

  it('ネストしたYAMLキーをトップレベルのプロパティと誤認しない', () => {
    expect(
      frontmatterPropertyValueFor('---\nnotes:\n  actual_workload: 1.33\n---', 'actual_workload'),
    ).toEqual({ present: false, value: undefined });
  });
});

describe('actualHoursUpdateFor', () => {
  it('ログの累計と異なる値はログの値へ更新する', () => {
    expect(actualHoursUpdateFor(0, 1.33)).toBe(1.33);
    expect(actualHoursUpdateFor(undefined, 1.33)).toBe(1.33);
  });

  it('ログの累計と同じ値なら更新しない', () => {
    expect(actualHoursUpdateFor(1.33, 1.33)).toBeNull();
  });

  it('ログにないノートの既存値は0へ戻す', () => {
    expect(actualHoursUpdateFor(2.08, null)).toBe(0);
    expect(actualHoursUpdateFor(null, null)).toBe(0);
  });

  it('ログにないノートへactual_workload: 0を新規作成しない', () => {
    expect(actualHoursUpdateFor(undefined, null)).toBeNull();
    expect(actualHoursUpdateFor(0, null)).toBeNull();
  });

  it('文字列などキャッシュ上の型が異なる値も数値へ正規化する', () => {
    expect(actualHoursUpdateFor('1.33', 1.33)).toBe(1.33);
    expect(actualHoursUpdateFor('0', null)).toBe(0);
  });
});

describe('frontmatterListPropertyValueFor', () => {
  it('ブロックシーケンス形式のリストを配列として読む', () => {
    expect(
      frontmatterListPropertyValueFor(
        '---\ndaily_minutes:\n  - 2026-08-17 90\n  - 2026-08-16 45\n---\n本文',
        'daily_minutes',
      ),
    ).toEqual({ present: true, value: ['2026-08-17 90', '2026-08-16 45'] });
  });

  it('プロパティがない場合は未存在として読む', () => {
    expect(frontmatterListPropertyValueFor('---\nstatus: Done\n---', 'daily_minutes')).toEqual({
      present: false,
      value: [],
    });
  });

  it('空配列は存在する空リストとして読む', () => {
    expect(frontmatterListPropertyValueFor('---\ndaily_minutes: []\n---', 'daily_minutes')).toEqual(
      { present: true, value: [] },
    );
  });

  it('ネストしたYAMLキーをトップレベルのプロパティと誤認しない', () => {
    expect(
      frontmatterListPropertyValueFor(
        '---\nnotes:\n  daily_minutes:\n    - 2026-08-17 90\n---',
        'daily_minutes',
      ),
    ).toEqual({ present: false, value: [] });
  });

  it('スカラー値など解釈できない形式は存在するが空のリストとして読む（上書き対象になる）', () => {
    expect(
      frontmatterListPropertyValueFor('---\ndaily_minutes: broken\n---', 'daily_minutes'),
    ).toEqual({ present: true, value: [] });
  });

  it('要素がクォートされていても中身を読む', () => {
    expect(
      frontmatterListPropertyValueFor(
        '---\ndaily_minutes:\n  - "2026-08-17 90"\n  - \'2026-08-16 45\'\n---',
        'daily_minutes',
      ),
    ).toEqual({ present: true, value: ['2026-08-17 90', '2026-08-16 45'] });
  });

  it('リスト項目でない行に到達したら読み取りを打ち切る', () => {
    expect(
      frontmatterListPropertyValueFor(
        '---\ndaily_minutes:\n  - 2026-08-17 90\nactual_workload: 1.5\n---',
        'daily_minutes',
      ),
    ).toEqual({ present: true, value: ['2026-08-17 90'] });
  });
});

describe('dailyMinutesUpdateFor', () => {
  it('ログの内訳と異なる配列は新しい配列へ更新する', () => {
    expect(dailyMinutesUpdateFor(undefined, ['2026-08-17 90'])).toEqual({
      action: 'set',
      value: ['2026-08-17 90'],
    });
    expect(dailyMinutesUpdateFor(['2026-08-16 45'], ['2026-08-17 90'])).toEqual({
      action: 'set',
      value: ['2026-08-17 90'],
    });
  });

  it('ログの内訳と同じ配列（順序も一致）なら更新しない', () => {
    expect(
      dailyMinutesUpdateFor(['2026-08-17 90', '2026-08-16 45'], ['2026-08-17 90', '2026-08-16 45']),
    ).toEqual({ action: 'none' });
  });

  it('要素は同じでも順序が違えば更新する（正規の並びへ揃える）', () => {
    expect(
      dailyMinutesUpdateFor(['2026-08-16 45', '2026-08-17 90'], ['2026-08-17 90', '2026-08-16 45']),
    ).toEqual({ action: 'set', value: ['2026-08-17 90', '2026-08-16 45'] });
  });

  it('ログにないノートの既存配列はプロパティごと削除する', () => {
    expect(dailyMinutesUpdateFor(['2026-08-17 90'], null)).toEqual({ action: 'delete' });
    expect(dailyMinutesUpdateFor([], null)).toEqual({ action: 'delete' });
  });

  it('ログにないノートへ新規作成しない', () => {
    expect(dailyMinutesUpdateFor(undefined, null)).toEqual({ action: 'none' });
  });

  it('リストでない壊れた現在値も、ログに記録があれば上書きする', () => {
    expect(dailyMinutesUpdateFor('broken', ['2026-08-17 90'])).toEqual({
      action: 'set',
      value: ['2026-08-17 90'],
    });
  });
});

describe('recalculateSummaryDetail', () => {
  const clean: RecalculateSummary = {
    updatedCount: 3,
    resetCount: 0,
    unresolvedCount: 0,
    failedCount: 0,
    logRewriteFailed: false,
  };

  it('問題が無ければ空文字を返す', () => {
    expect(recalculateSummaryDetail(clean)).toBe('');
  });

  it('未解決リンクがあれば件数を付記する', () => {
    expect(recalculateSummaryDetail({ ...clean, unresolvedCount: 2 })).toBe('、未解決リンク 2件');
  });

  it('更新失敗があれば件数を付記する', () => {
    expect(recalculateSummaryDetail({ ...clean, failedCount: 1 })).toBe('、更新失敗 1件');
  });

  it('ログの書き戻しが失敗していればその旨を付記する', () => {
    expect(recalculateSummaryDetail({ ...clean, logRewriteFailed: true })).toBe(
      '、ログの書き戻し失敗',
    );
  });

  it('複数の問題が同時にあれば連結して付記する（累計を再計算コマンドと同じ語彙・順序）', () => {
    expect(
      recalculateSummaryDetail({
        ...clean,
        unresolvedCount: 2,
        failedCount: 1,
        logRewriteFailed: true,
      }),
    ).toBe('、未解決リンク 2件、更新失敗 1件、ログの書き戻し失敗');
  });
});
