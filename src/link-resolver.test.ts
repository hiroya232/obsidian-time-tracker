import { describe, expect, it } from 'vitest';
import { createLinkResolver } from './link-resolver';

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
