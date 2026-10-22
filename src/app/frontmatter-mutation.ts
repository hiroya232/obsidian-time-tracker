import {
  applyFrontmatterUpdates,
  type Frontmatter,
  type FrontmatterSettings,
  snapshotFrontmatter,
} from '../core/frontmatter';
import type { UndoFrontmatterSnapshot } from '../core/undo';
import type { NoteRef, TaskNoteStore } from './ports';

/** processFrontMatter 1回分の、書き換え前後のスナップショット対。 */
export interface FrontmatterSnapshotPair {
  before: UndoFrontmatterSnapshot;
  after: UndoFrontmatterSnapshot;
}

/**
 * processFrontMatter 1回で frontmatter を書き換え、書き換え前後のスナップショットを返す
 * （取り消し・やり直し用）。値の判定・書き換えは、metadataCache ではなくライブの frontmatter を
 * 受け取る mutate の中で行う。
 */
export async function mutateFrontmatter(
  taskNotes: TaskNoteStore,
  settings: FrontmatterSettings,
  file: NoteRef,
  mutate: (frontmatter: Frontmatter) => void,
): Promise<FrontmatterSnapshotPair> {
  const captured: { pair?: FrontmatterSnapshotPair } = {};
  await taskNotes.mutate(file, (frontmatter) => {
    const before = snapshotFrontmatter(file.path, frontmatter, settings);
    mutate(frontmatter);
    captured.pair = {
      before,
      after: snapshotFrontmatter(file.path, frontmatter, settings),
    };
  });
  if (captured.pair === undefined) {
    throw new Error(`Time tracker: processFrontMatter did not run for ${file.path}`);
  }
  return captured.pair;
}

/** updates を書き込み removeKeys を削除する。書き換え前後のスナップショットを返す（取り消し・やり直し用）。 */
export function writeFrontmatterUpdates(
  taskNotes: TaskNoteStore,
  settings: FrontmatterSettings,
  file: NoteRef,
  updates: Record<string, unknown>,
  removeKeys: string[] = [],
): Promise<FrontmatterSnapshotPair> {
  return mutateFrontmatter(taskNotes, settings, file, (frontmatter) =>
    applyFrontmatterUpdates(frontmatter, settings, updates, removeKeys),
  );
}
