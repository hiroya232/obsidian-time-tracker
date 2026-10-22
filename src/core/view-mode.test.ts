import { describe, expect, it } from 'vitest';
import {
  INITIAL_VIEW_MODE_PROGRESS,
  isSourceMode,
  LIVE_PREVIEW_MODE,
  matchesViewMode,
  nextViewModeStep,
  SOURCE_MODE,
  viewModeOf,
  viewModeStateFor,
} from './view-mode';

describe('matchesViewMode', () => {
  it('mode:source かつ source:true はSOURCE_MODEと一致する', () => {
    expect(matchesViewMode({ mode: 'source', source: true }, SOURCE_MODE)).toBe(true);
  });

  it('mode:source かつ source:false（Live Preview）はSOURCE_MODEと一致しない', () => {
    expect(matchesViewMode({ mode: 'source', source: false }, SOURCE_MODE)).toBe(false);
  });

  it('mode:source かつ source:false（Live Preview）はLIVE_PREVIEW_MODEと一致する', () => {
    expect(matchesViewMode({ mode: 'source', source: false }, LIVE_PREVIEW_MODE)).toBe(true);
  });

  it('mode:source かつ source:true はLIVE_PREVIEW_MODEと一致しない', () => {
    expect(matchesViewMode({ mode: 'source', source: true }, LIVE_PREVIEW_MODE)).toBe(false);
  });

  it('mode:preview（読み取りビュー）はSOURCE_MODEともLIVE_PREVIEW_MODEとも一致しない', () => {
    expect(matchesViewMode({ mode: 'preview' }, SOURCE_MODE)).toBe(false);
    expect(matchesViewMode({ mode: 'preview' }, LIVE_PREVIEW_MODE)).toBe(false);
  });

  it('null・undefinedはどの目標状態とも一致しない', () => {
    expect(matchesViewMode(null, SOURCE_MODE)).toBe(false);
    expect(matchesViewMode(undefined, SOURCE_MODE)).toBe(false);
  });

  it('空オブジェクトはどの目標状態とも一致しない', () => {
    expect(matchesViewMode({}, SOURCE_MODE)).toBe(false);
  });

  it('余分なキーがあってもmode/sourceが一致すれば目標状態と一致する', () => {
    expect(
      matchesViewMode({ file: 'time-log.md', mode: 'source', source: true }, SOURCE_MODE),
    ).toBe(true);
  });
});

describe('viewModeOf', () => {
  it('mode/sourceだけを抜き出す', () => {
    expect(viewModeOf({ file: 'time-log.md', mode: 'preview', source: false })).toEqual({
      mode: 'preview',
      source: false,
    });
  });

  it('null・undefinedを渡してもmode/sourceがundefinedの形を返す', () => {
    expect(viewModeOf(null)).toEqual({ mode: undefined, source: undefined });
    expect(viewModeOf(undefined)).toEqual({ mode: undefined, source: undefined });
  });
});

describe('isSourceMode', () => {
  it('SOURCE_MODEと同じ値ならソースモードと判定する', () => {
    expect(isSourceMode({ mode: 'source', source: true })).toBe(true);
  });

  it('Live Preview相当の値はソースモードではない', () => {
    expect(isSourceMode({ mode: 'source', source: false })).toBe(false);
  });

  it('mode:previewはソースモードではない', () => {
    expect(isSourceMode({ mode: 'preview', source: undefined })).toBe(false);
  });
});

describe('viewModeStateFor', () => {
  it('既存のキー（fileなど）を保ったままSOURCE_MODEへ寄せる', () => {
    expect(viewModeStateFor({ file: 'time-log.md', mode: 'preview' }, SOURCE_MODE)).toEqual({
      file: 'time-log.md',
      mode: 'source',
      source: true,
    });
  });

  it('既存のキー（fileなど）を保ったままLIVE_PREVIEW_MODEへ寄せる', () => {
    expect(
      viewModeStateFor({ file: 'time-log.md', mode: 'source', source: true }, LIVE_PREVIEW_MODE),
    ).toEqual({
      file: 'time-log.md',
      mode: 'source',
      source: false,
    });
  });

  it('既存のmode/sourceを上書きする', () => {
    expect(viewModeStateFor({ mode: 'source', source: false }, SOURCE_MODE)).toEqual({
      mode: 'source',
      source: true,
    });
  });

  it('null・undefinedを渡しても目標状態を返す', () => {
    expect(viewModeStateFor(null, SOURCE_MODE)).toEqual({ mode: 'source', source: true });
    expect(viewModeStateFor(undefined, SOURCE_MODE)).toEqual({ mode: 'source', source: true });
  });

  it('引数のオブジェクトを変更しない', () => {
    const state = { mode: 'preview' };
    viewModeStateFor(state, SOURCE_MODE);
    expect(state).toEqual({ mode: 'preview' });
  });
});

describe('nextViewModeStep', () => {
  const DEFAULT_LIMITS = { maxAttempts: 25, stableTicks: 5 };

  it('初回は目標状態を観測していても必ず適用する（file-open時点の読みを信用しない）', () => {
    const step = nextViewModeStep(INITIAL_VIEW_MODE_PROGRESS, true, DEFAULT_LIMITS);
    expect(step.apply).toBe(true);
    expect(step.again).toBe(true);
    expect(step.next).toEqual({ attempts: 1, stable: 0 });
  });

  it('初回、目標状態でなければもちろん適用する', () => {
    const step = nextViewModeStep(INITIAL_VIEW_MODE_PROGRESS, false, DEFAULT_LIMITS);
    expect(step.apply).toBe(true);
    expect(step.next).toEqual({ attempts: 1, stable: 0 });
  });

  it('2回目以降、目標状態が続けば適用し直さずstableを積み増す', () => {
    const first = nextViewModeStep(INITIAL_VIEW_MODE_PROGRESS, true, DEFAULT_LIMITS);
    const second = nextViewModeStep(first.next, true, DEFAULT_LIMITS);
    expect(second.apply).toBe(false);
    expect(second.next).toEqual({ attempts: 2, stable: 1 });
  });

  it('目標状態がstableTicks回連続したら確定して打ち切る', () => {
    const limits = { maxAttempts: 25, stableTicks: 2 };
    let step = nextViewModeStep(INITIAL_VIEW_MODE_PROGRESS, true, limits);
    step = nextViewModeStep(step.next, true, limits);
    step = nextViewModeStep(step.next, true, limits);
    expect(step.again).toBe(false);
    expect(step.apply).toBe(false);
    expect(step.next).toEqual({ attempts: 3, stable: 2 });
  });

  it('安定している途中で目標状態から外れたらstableをリセットして再適用する', () => {
    let step = nextViewModeStep(INITIAL_VIEW_MODE_PROGRESS, true, DEFAULT_LIMITS);
    step = nextViewModeStep(step.next, true, DEFAULT_LIMITS);
    step = nextViewModeStep(step.next, false, DEFAULT_LIMITS); // Obsidian自身に上書きされた想定
    expect(step.apply).toBe(true);
    expect(step.again).toBe(true);
    expect(step.next).toEqual({ attempts: 3, stable: 0 });
  });

  it('目標状態に一度も一致しなくてもmaxAttemptsで打ち切る（無限ループ防止）', () => {
    const limits = { maxAttempts: 3, stableTicks: 5 };
    let step = nextViewModeStep(INITIAL_VIEW_MODE_PROGRESS, false, limits);
    step = nextViewModeStep(step.next, false, limits);
    step = nextViewModeStep(step.next, false, limits);
    expect(step.again).toBe(false);
    expect(step.next.attempts).toBe(3);
  });

  it('境界: maxAttempts:1では初回の適用後すぐ打ち切る', () => {
    const step = nextViewModeStep(INITIAL_VIEW_MODE_PROGRESS, false, {
      maxAttempts: 1,
      stableTicks: 5,
    });
    expect(step.apply).toBe(true);
    expect(step.again).toBe(false);
  });

  it('境界: stableTicks:1では初回適用の次に一致すれば即打ち切る', () => {
    const limits = { maxAttempts: 25, stableTicks: 1 };
    const first = nextViewModeStep(INITIAL_VIEW_MODE_PROGRESS, true, limits);
    const second = nextViewModeStep(first.next, true, limits);
    expect(second.again).toBe(false);
    expect(second.apply).toBe(false);
  });
});
