import { describe, expect, it } from 'vitest';
import { isWithinTargetFolder, normalizeTargetFolder } from './target-folder';

describe('isWithinTargetFolder', () => {
  it('対象フォルダ直下のノートは許可する', () => {
    expect(isWithinTargetFolder('_Tasks/タスク1.md', '_Tasks/')).toBe(true);
  });

  it('対象フォルダのネストしたノートは許可する', () => {
    expect(isWithinTargetFolder('_Tasks/2026/タスク.md', '_Tasks/')).toBe(true);
  });

  it('対象フォルダ外のノートはブロックする', () => {
    expect(isWithinTargetFolder('20_Projects/メモ.md', '_Tasks/')).toBe(false);
  });

  it('vaultルート直下のノートはブロックする', () => {
    expect(isWithinTargetFolder('雑記.md', '_Tasks/')).toBe(false);
  });

  it('前方一致するだけの別フォルダはブロックする', () => {
    expect(isWithinTargetFolder('_TasksArchive/旧.md', '_Tasks/')).toBe(false);
  });

  it('フォルダ名と同名のファイルはブロックする', () => {
    expect(isWithinTargetFolder('_Tasks.md', '_Tasks/')).toBe(false);
  });

  it('ネストした対象フォルダで前方一致するだけの別フォルダはブロックする', () => {
    expect(isWithinTargetFolder('A/B2/x.md', 'A/B/')).toBe(false);
  });

  it('末尾スラッシュなしの設定でも許可する', () => {
    expect(isWithinTargetFolder('_Tasks/タスク1.md', '_Tasks')).toBe(true);
  });

  it('空文字設定なら常に許可する', () => {
    expect(isWithinTargetFolder('20_Projects/メモ.md', '')).toBe(true);
  });

  it('空白のみの設定なら常に許可する', () => {
    expect(isWithinTargetFolder('20_Projects/メモ.md', '   ')).toBe(true);
  });

  it('スラッシュのみの設定なら常に許可する', () => {
    expect(isWithinTargetFolder('20_Projects/メモ.md', '/')).toBe(true);
  });
});

describe('normalizeTargetFolder', () => {
  it('末尾スラッシュを補完する', () => {
    expect(normalizeTargetFolder('_Tasks')).toBe('_Tasks/');
  });

  it('末尾スラッシュ済みはそのまま', () => {
    expect(normalizeTargetFolder('_Tasks/')).toBe('_Tasks/');
  });

  it('先頭スラッシュを除去する', () => {
    expect(normalizeTargetFolder('/_Tasks/')).toBe('_Tasks/');
  });

  it('スラッシュのみは空文字にする', () => {
    expect(normalizeTargetFolder('//')).toBe('');
  });

  it('空白のみは空文字にする', () => {
    expect(normalizeTargetFolder('  ')).toBe('');
  });

  it('空文字は空文字のまま', () => {
    expect(normalizeTargetFolder('')).toBe('');
  });
});
