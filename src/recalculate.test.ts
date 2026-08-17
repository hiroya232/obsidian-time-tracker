import { describe, expect, it } from 'vitest';
import { actualHoursUpdateFor, frontmatterPropertyValueFor } from './recalculate';

describe('frontmatterPropertyValueFor', () => {
  it('frontmatter内の数値プロパティを数値として読む', () => {
    expect(
      frontmatterPropertyValueFor('---\nactual_workload: 1.33\n---\n本文', 'actual_workload'),
    ).toEqual({ present: true, value: 1.33 });
  });

  it('nullや空値は存在するnullとして読む', () => {
    expect(frontmatterPropertyValueFor('---\nactual_workload: null\n---', 'actual_workload')).toEqual({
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
      frontmatterPropertyValueFor(
        '---\nnotes:\n  actual_workload: 1.33\n---',
        'actual_workload',
      ),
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
