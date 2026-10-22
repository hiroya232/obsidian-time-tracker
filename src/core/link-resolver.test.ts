import { describe, expect, it } from 'vitest';
import {
  createLinkResolver,
  createVaultFileFallback,
  isLinkToFile,
  resolvesToFile,
} from './link-resolver';

interface FakeFile {
  path: string;
}

function createDeps(files: Record<string, string>) {
  const calls = { resolve: 0, linktext: 0 };
  const deps = {
    resolve: (link: string): FakeFile | null => {
      calls.resolve += 1;
      const path = files[link];
      return path === undefined ? null : { path };
    },
    linktext: (file: FakeFile): string => {
      calls.linktext += 1;
      return file.path.replace(/\.md$/, '');
    },
  };
  return { deps, calls };
}

describe('createLinkResolver', () => {
  it('同じリンクを何度引いても解決は1回だけ行う', () => {
    const { deps, calls } = createDeps({ タスク1: '_Tasks/タスク1.md' });
    const resolver = createLinkResolver(deps);

    for (let i = 0; i < 100; i += 1) {
      expect(resolver.resolveFile('タスク1')?.path).toBe('_Tasks/タスク1.md');
    }

    expect(calls.resolve).toBe(1);
  });

  it('解決できないリンクも「解決できない」ことを覚えて問い合わせを繰り返さない', () => {
    const { deps, calls } = createDeps({});
    const resolver = createLinkResolver(deps);

    expect(resolver.resolveFile('存在しないノート')).toBeNull();
    expect(resolver.resolveFile('存在しないノート')).toBeNull();

    expect(calls.resolve).toBe(1);
  });

  it('解決できないリンクは原文のまま返す', () => {
    const { deps } = createDeps({});
    const resolver = createLinkResolver(deps);

    expect(resolver.canonicalLink('壊れたリンク')).toBe('壊れたリンク');
  });

  it('同一ノートへの別表記を同じ正規リンクへそろえる', () => {
    const { deps, calls } = createDeps({
      タスク1: '_Tasks/タスク1.md',
      'タスク1.md': '_Tasks/タスク1.md',
      '_Tasks/タスク1': '_Tasks/タスク1.md',
    });
    const resolver = createLinkResolver(deps);

    expect(resolver.canonicalLink('タスク1')).toBe('_Tasks/タスク1');
    expect(resolver.canonicalLink('タスク1.md')).toBe('_Tasks/タスク1');
    expect(resolver.canonicalLink('_Tasks/タスク1')).toBe('_Tasks/タスク1');

    // リンク表記は3種類あるが、解決先ファイルは1つなので linktext は1回で済む
    expect(calls.resolve).toBe(3);
    expect(calls.linktext).toBe(1);
  });

  it('ファイルからの正規リンクもパス単位でメモ化する', () => {
    const { deps, calls } = createDeps({});
    const resolver = createLinkResolver(deps);
    const file = { path: '_Tasks/タスク1.md' };

    expect(resolver.canonicalLinkForFile(file)).toBe('_Tasks/タスク1');
    expect(resolver.canonicalLinkForFile({ path: '_Tasks/タスク1.md' })).toBe('_Tasks/タスク1');

    expect(calls.linktext).toBe(1);
  });
});

describe('createVaultFileFallback', () => {
  it('拡張子のない完全パス・拡張子付きパス・一意なbasenameを解決する', () => {
    const task = { path: '_Tasks/タスク1.md' };
    const resolve = createVaultFileFallback([task]);

    expect(resolve('_Tasks/タスク1')).toBe(task);
    expect(resolve('_Tasks/タスク1.md')).toBe(task);
    expect(resolve('タスク1')).toBe(task);
    expect(resolve('/_Tasks/タスク1')).toBe(task);
  });

  it('NBSPを含む移行リンクを通常スペースのファイル名へ解決する', () => {
    const task = { path: '_Tasks/PBI：課題 #2686.md' };
    const resolve = createVaultFileFallback([task]);

    expect(resolve('PBI：課題\u00a0#2686')).toBe(task);
  });

  it('ネストしたログからの相対リンクを解決する', () => {
    const task = { path: '_Tasks/タスク1.md' };
    const resolve = createVaultFileFallback([task], 'logs/time-log.md');

    expect(resolve('../_Tasks/タスク1')).toBe(task);
  });

  it('Unicode正規化で衝突するパスも元の表記どおりに解決する', () => {
    const nbsp = { path: '_Tasks/課題\u00a0.md' };
    const normal = { path: '_Tasks/課題.md' };
    const resolve = createVaultFileFallback([nbsp, normal]);

    expect(resolve('_Tasks/課題\u00a0')).toBe(nbsp);
    expect(resolve('_Tasks/課題')).toBe(normal);
  });

  it('同名basenameが複数ある場合は曖昧なリンクを解決しない', () => {
    const first = { path: '_Tasks/タスク1.md' };
    const second = { path: 'Archive/タスク1.md' };
    const resolve = createVaultFileFallback([first, second]);

    expect(resolve('タスク1')).toBeNull();
    expect(resolve('_Tasks/タスク1')).toBe(first);
  });

  it('存在しないリンクは解決しない', () => {
    const resolve = createVaultFileFallback([{ path: '_Tasks/タスク1.md' }]);

    expect(resolve('存在しないノート')).toBeNull();
  });
});

describe('resolvesToFile / isLinkToFile', () => {
  const target = { path: '_Tasks/タスク1.md' };
  const other = { path: '_Tasks/タスク2.md' };
  const resolver = () =>
    createLinkResolver(
      createDeps({ タスク1: '_Tasks/タスク1.md', タスク2: '_Tasks/タスク2.md' }).deps,
    );

  it('解決できるリンクが対象ファイルへ解決されるなら、どちらも true を返す', () => {
    expect(resolvesToFile(resolver(), 'タスク1', target)).toBe(true);
    expect(isLinkToFile(resolver(), 'タスク1', target)).toBe(true);
  });

  it('解決できるリンクが別のファイルへ解決されるなら、どちらも false を返す', () => {
    expect(resolvesToFile(resolver(), 'タスク2', target)).toBe(false);
    expect(isLinkToFile(resolver(), 'タスク2', target)).toBe(false);
    expect(resolvesToFile(resolver(), 'タスク1', other)).toBe(false);
    expect(isLinkToFile(resolver(), 'タスク1', other)).toBe(false);
  });

  it('解決できないリンクは、resolvesToFile が false、isLinkToFile が原文と正規のリンク表記の一致で判定する', () => {
    // linktext は拡張子を除いたパスを返すため、対象ファイルの正規のリンク表記は `_Tasks/タスク1`。
    const unresolved = () => createLinkResolver(createDeps({}).deps);

    expect(resolvesToFile(unresolved(), '_Tasks/タスク1', target)).toBe(false);
    expect(isLinkToFile(unresolved(), '_Tasks/タスク1', target)).toBe(true);
    expect(isLinkToFile(unresolved(), 'タスク1', target)).toBe(false);
    expect(isLinkToFile(unresolved(), '_Tasks/タスク1', other)).toBe(false);
  });
});
