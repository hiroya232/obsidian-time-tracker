import { describe, expect, it } from 'vitest';
import { DEFAULT_SETTINGS } from '../core/settings';
import { STATUS_IN_PROGRESS, STATUS_PAUSED } from '../core/status';
import { mutateFrontmatter, writeFrontmatterUpdates } from './frontmatter-mutation';
import type { NoteRef, TaskNoteStore } from './ports';
import { InMemoryTaskNoteStore } from './testing/in-memory-ports';

const NOTE = '_Tasks/Alpha.md';
const settings = DEFAULT_SETTINGS;

function setup(frontmatter: Record<string, unknown>) {
  const taskNotes = new InMemoryTaskNoteStore();
  const file = taskNotes.add(NOTE, frontmatter);
  return { taskNotes, file };
}

describe('mutateFrontmatter', () => {
  it('書き換え前後のスナップショットを返し、ライブの frontmatter を書き換える', async () => {
    const { taskNotes, file } = setup({ task_status: STATUS_PAUSED, actual_workload: 1 });

    const pair = await mutateFrontmatter(taskNotes, settings, file, (frontmatter) => {
      frontmatter.task_status = STATUS_IN_PROGRESS;
      frontmatter.start_date = '2026-08-18';
    });

    expect(pair.before).toEqual({
      notePath: NOTE,
      status: STATUS_PAUSED,
      startDate: undefined,
      completeDate: undefined,
      actualHours: 1,
    });
    expect(pair.after).toEqual({
      notePath: NOTE,
      status: STATUS_IN_PROGRESS,
      startDate: '2026-08-18',
      completeDate: undefined,
      actualHours: 1,
    });
    expect(taskNotes.frontmatterOf(NOTE)).toStrictEqual({
      task_status: STATUS_IN_PROGRESS,
      actual_workload: 1,
      start_date: '2026-08-18',
    });
  });

  it('書き換えの失敗はそのまま伝わり、ノートは変わらない', async () => {
    const { taskNotes, file } = setup({ task_status: STATUS_PAUSED });
    taskNotes.failingPaths.add(NOTE);

    await expect(
      mutateFrontmatter(taskNotes, settings, file, (frontmatter) => {
        frontmatter.task_status = STATUS_IN_PROGRESS;
      }),
    ).rejects.toThrow('mutate failed');
    expect(taskNotes.frontmatterOf(NOTE)).toStrictEqual({ task_status: STATUS_PAUSED });
  });

  it('コールバックが実行されないストアでは、スナップショットを返せないため例外にする', async () => {
    const neverRuns: TaskNoteStore = {
      get: () => null,
      readContent: () => Promise.resolve(''),
      mutate: () => Promise.resolve(),
      listMarkdown: () => [],
    };
    const file: NoteRef = { path: NOTE, basename: 'Alpha' };

    await expect(mutateFrontmatter(neverRuns, settings, file, () => undefined)).rejects.toThrow(
      `processFrontMatter did not run for ${NOTE}`,
    );
  });
});

describe('writeFrontmatterUpdates', () => {
  it('updates を書き込み、removeKeys を削除する', async () => {
    const { taskNotes, file } = setup({
      task_status: STATUS_IN_PROGRESS,
      completion_date: '2026-08-17',
    });

    const pair = await writeFrontmatterUpdates(taskNotes, settings, file, { actual_workload: 2 }, [
      'completion_date',
    ]);

    expect(taskNotes.frontmatterOf(NOTE)).toStrictEqual({
      task_status: STATUS_IN_PROGRESS,
      actual_workload: 2,
    });
    expect(pair.before.completeDate).toBe('2026-08-17');
    expect(pair.after.completeDate).toBeUndefined();
    expect(pair.after.actualHours).toBe(2);
  });

  it('リスト型のステータスへ文字列を書くときは、要素数1の配列という形を保つ', async () => {
    const { taskNotes, file } = setup({ task_status: [STATUS_PAUSED] });

    await writeFrontmatterUpdates(taskNotes, settings, file, { task_status: STATUS_IN_PROGRESS });

    expect(taskNotes.frontmatterOf(NOTE)).toStrictEqual({ task_status: [STATUS_IN_PROGRESS] });
  });
});
