import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { NodeNoteResolverFactory, NodeTaskNoteStore, noteRefOf } from './node-ports';

let vaultRoot: string;

beforeEach(() => {
  vaultRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'time-tracker-cli-'));
  fs.mkdirSync(path.join(vaultRoot, '_Tasks'));
});

afterEach(() => {
  fs.rmSync(vaultRoot, { recursive: true, force: true });
});

function writeNote(vaultPath: string, content: string): void {
  fs.mkdirSync(path.dirname(path.join(vaultRoot, vaultPath)), { recursive: true });
  fs.writeFileSync(path.join(vaultRoot, vaultPath), content);
}

describe('NodeTaskNoteStore.mutate', () => {
  // Obsidian の外で書き換えたノートが、Obsidian の書いた行と書式で食い違うと、同期のたびに差分が出る。
  it('変えたキーだけを Obsidian と同じ書式で書き換え、他の行と本文を保つ', async () => {
    const note = '_Tasks/Task.md';
    writeNote(
      note,
      [
        '---',
        'tags:',
        '  - area/開発 # コメント',
        'task_status:',
        '  - 30_Paused',
        'due_date:',
        'start_date: 2026-02-19',
        'completion_date: 2026-03-01',
        'daily_minutes:',
        '  - 2026-03-01 30',
        '---',
        '本文',
        '',
      ].join('\n'),
    );
    const store = new NodeTaskNoteStore(vaultRoot);

    await store.mutate(noteRefOf(note), (frontmatter) => {
      frontmatter.task_status = ['40_Doing'];
      frontmatter.daily_minutes = ['2026-03-02 15', '2026-03-01 30'];
      frontmatter.actual_workload = 0.75;
      delete frontmatter.completion_date;
    });

    expect(fs.readFileSync(path.join(vaultRoot, note), 'utf8')).toBe(
      [
        '---',
        'tags:',
        '  - area/開発 # コメント',
        'task_status:',
        '  - 40_Doing',
        'due_date:',
        'start_date: 2026-02-19',
        'daily_minutes:',
        '  - 2026-03-02 15',
        '  - 2026-03-01 30',
        'actual_workload: 0.75',
        '---',
        '本文',
        '',
      ].join('\n'),
    );
  });
});

describe('NodeNoteResolverFactory', () => {
  // ログのリンク表記が Obsidian と食い違うと、同じノートの行が別ノートとして集計される。
  it('basename が一意ならノート名、重複すればフルパスをリンク表記にする', () => {
    writeNote('_Tasks/Unique.md', '');
    writeNote('_Tasks/Same.md', '');
    writeNote('Other/Same.md', '');
    writeNote('.obsidian/Hidden.md', '');
    const store = new NodeTaskNoteStore(vaultRoot);
    const resolver = new NodeNoteResolverFactory(store).create(noteRefOf('time-log.md'));

    expect(resolver.canonicalLinkForFile(noteRefOf('_Tasks/Unique.md'))).toBe('Unique');
    expect(resolver.canonicalLinkForFile(noteRefOf('_Tasks/Same.md'))).toBe('_Tasks/Same');
    expect(store.listMarkdown().map((note) => note.path)).not.toContain('.obsidian/Hidden.md');
  });
});
