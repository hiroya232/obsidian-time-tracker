import { describe, expect, it } from 'vitest';
import {
  INITIAL_SOURCE_MODE_PROGRESS,
  isSourceModeState,
  nextSourceModeStep,
  sourceModeStateFor,
} from './view-mode';

describe('isSourceModeState', () => {
  it('mode:source かつ source:true ならソースモードと判定する', () => {
    expect(isSourceModeState({ mode: 'source', source: true })).toBe(true);
  });

  it('mode:source かつ source:false（Live Preview）はソースモードではない', () => {
    expect(isSourceModeState({ mode: 'source', source: false })).toBe(false);
  });

  it('mode:preview（読み取りビュー）はソースモードではない', () => {
    expect(isSourceModeState({ mode: 'preview' })).toBe(false);
  });

  it('null・undefinedはソースモードではない', () => {
    expect(isSourceModeState(null)).toBe(false);
    expect(isSourceModeState(undefined)).toBe(false);
  });

  it('空オブジェクトはソースモードではない', () => {
    expect(isSourceModeState({})).toBe(false);
  });

  it('余分なキーがあってもmode/sourceが一致すればソースモードと判定する', () => {
    expect(isSourceModeState({ file: 'time-log.md', mode: 'source', source: true })).toBe(true);
  });
});

describe('sourceModeStateFor', () => {
  it('既存のキー（fileなど）を保ったままソースモードへ寄せる', () => {
    expect(sourceModeStateFor({ file: 'time-log.md', mode: 'preview' })).toEqual({
      file: 'time-log.md',
      mode: 'source',
      source: true,
    });
  });

  it('既存のmode/sourceを上書きする', () => {
    expect(sourceModeStateFor({ mode: 'source', source: false })).toEqual({
      mode: 'source',
      source: true,
    });
  });

  it('null・undefinedを渡してもソースモードの状態を返す', () => {
    expect(sourceModeStateFor(null)).toEqual({ mode: 'source', source: true });
    expect(sourceModeStateFor(undefined)).toEqual({ mode: 'source', source: true });
  });

  it('引数のオブジェクトを変更しない', () => {
    const state = { mode: 'preview' };
    sourceModeStateFor(state);
    expect(state).toEqual({ mode: 'preview' });
  });
});

describe('nextSourceModeStep', () => {
  const DEFAULT_LIMITS = { maxAttempts: 25, stableTicks: 5 };

  it('初回は目標状態を観測していても必ず適用する（file-open時点の読みを信用しない）', () => {
    const step = nextSourceModeStep(INITIAL_SOURCE_MODE_PROGRESS, true, DEFAULT_LIMITS);
    expect(step.apply).toBe(true);
    expect(step.again).toBe(true);
    expect(step.next).toEqual({ attempts: 1, stable: 0 });
  });

  it('初回、目標状態でなければもちろん適用する', () => {
    const step = nextSourceModeStep(INITIAL_SOURCE_MODE_PROGRESS, false, DEFAULT_LIMITS);
    expect(step.apply).toBe(true);
    expect(step.next).toEqual({ attempts: 1, stable: 0 });
  });

  it('2回目以降、目標状態が続けば適用し直さずstableを積み増す', () => {
    const first = nextSourceModeStep(INITIAL_SOURCE_MODE_PROGRESS, true, DEFAULT_LIMITS);
    const second = nextSourceModeStep(first.next, true, DEFAULT_LIMITS);
    expect(second.apply).toBe(false);
    expect(second.next).toEqual({ attempts: 2, stable: 1 });
  });

  it('目標状態がstableTicks回連続したら確定して打ち切る', () => {
    const limits = { maxAttempts: 25, stableTicks: 2 };
    let step = nextSourceModeStep(INITIAL_SOURCE_MODE_PROGRESS, true, limits);
    step = nextSourceModeStep(step.next, true, limits);
    step = nextSourceModeStep(step.next, true, limits);
    expect(step.again).toBe(false);
    expect(step.apply).toBe(false);
    expect(step.next).toEqual({ attempts: 3, stable: 2 });
  });

  it('安定している途中で目標状態から外れたらstableをリセットして再適用する', () => {
    let step = nextSourceModeStep(INITIAL_SOURCE_MODE_PROGRESS, true, DEFAULT_LIMITS);
    step = nextSourceModeStep(step.next, true, DEFAULT_LIMITS);
    step = nextSourceModeStep(step.next, false, DEFAULT_LIMITS); // Obsidian自身に上書きされた想定
    expect(step.apply).toBe(true);
    expect(step.again).toBe(true);
    expect(step.next).toEqual({ attempts: 3, stable: 0 });
  });

  it('目標状態に一度も一致しなくてもmaxAttemptsで打ち切る（無限ループ防止）', () => {
    const limits = { maxAttempts: 3, stableTicks: 5 };
    let step = nextSourceModeStep(INITIAL_SOURCE_MODE_PROGRESS, false, limits);
    step = nextSourceModeStep(step.next, false, limits);
    step = nextSourceModeStep(step.next, false, limits);
    expect(step.again).toBe(false);
    expect(step.next.attempts).toBe(3);
  });

  it('境界: maxAttempts:1では初回の適用後すぐ打ち切る', () => {
    const step = nextSourceModeStep(INITIAL_SOURCE_MODE_PROGRESS, false, {
      maxAttempts: 1,
      stableTicks: 5,
    });
    expect(step.apply).toBe(true);
    expect(step.again).toBe(false);
  });

  it('境界: stableTicks:1では初回適用の次に一致すれば即打ち切る', () => {
    const limits = { maxAttempts: 25, stableTicks: 1 };
    const first = nextSourceModeStep(INITIAL_SOURCE_MODE_PROGRESS, true, limits);
    const second = nextSourceModeStep(first.next, true, limits);
    expect(second.again).toBe(false);
    expect(second.apply).toBe(false);
  });
});
