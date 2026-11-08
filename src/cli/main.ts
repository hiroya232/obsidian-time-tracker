import fs from 'node:fs';
import path from 'node:path';
import manifest from '../../manifest.json';
import { Recalculation } from '../app/recalculation';
import { Tracking } from '../app/tracking';
import { formatElapsed, parseDateTime } from '../core/duration';
import { createVaultFileFallback } from '../core/link-resolver';
import { entriesOf, findNewestOpenEntryIndex } from '../core/log';
import { DEFAULT_SETTINGS, type TimeTrackerSettings } from '../core/settings';
import {
  ConsoleNotifier,
  NodeLogStore,
  NodeNoteResolverFactory,
  NodeTaskNoteStore,
} from './node-ports';

const USAGE = `使い方: time-tracker <command> [note]
  start <note>     note の計測を開始する（計測中の別ノートは自動切替で停止する）
  stop             計測中のノートを停止する
  complete <note>  note を完了にする（note を計測中なら先に停止する）
  status           計測中のノートを表示する
note は vault からのパス（拡張子は省略可）か、vault 内で一意なノート名。
カレントディレクトリを vault のルートとして扱う。`;

/** プラグインの設定タブで保存した値を使う。Obsidian が data.json に書く。 */
function loadSettings(vaultRoot: string): TimeTrackerSettings {
  const dataPath = path.join(vaultRoot, '.obsidian', 'plugins', manifest.id, 'data.json');
  const saved = fs.existsSync(dataPath) ? JSON.parse(fs.readFileSync(dataPath, 'utf8')) : {};
  return { ...DEFAULT_SETTINGS, ...saved };
}

async function main(argv: string[]): Promise<number> {
  const [command, noteArg] = argv;
  const vaultRoot = process.cwd();
  const settings = loadSettings(vaultRoot);
  const logStore = new NodeLogStore(vaultRoot, settings.logFilePath);
  const taskNotes = new NodeTaskNoteStore(vaultRoot);
  const resolvers = new NodeNoteResolverFactory(taskNotes);
  const notifier = new ConsoleNotifier();
  const recalculation = new Recalculation({
    logStore,
    taskNotes,
    resolvers,
    notifier,
    getSettings: () => settings,
    isDisposed: () => false,
    refreshActiveSession: () => {},
    resetHistories: () => {},
  });
  // undo・redo は Obsidian のコマンドで行う。CLI は1回ごとに終わるため履歴を持てない。
  const tracking = new Tracking({
    logStore,
    taskNotes,
    resolvers,
    notifier,
    recalculation,
    history: { record: () => {} },
    getSettings: () => settings,
    now: () => new Date(),
    onEntriesChanged: () => {},
  });

  // ログが無ければ read が作る。ノートの一覧は1回だけ走査して使い回すため、作られるログも一覧に含めてリンク表記を決める。
  await logStore.read();

  const resolveNote = (link: string | undefined) => {
    if (!link) return null;
    const note = createVaultFileFallback(taskNotes.listMarkdown())(link);
    if (!note) console.error(`ノートが見つからないか、同名のノートが複数あります: ${link}`);
    return note;
  };

  const printStatus = async () => {
    const entries = entriesOf((await logStore.read()).rows);
    const index = findNewestOpenEntryIndex(entries);
    if (index === -1) {
      console.log('計測中のノートはありません');
      return;
    }
    const { start, noteLink } = entries[index];
    const elapsed = formatElapsed(Date.now() - parseDateTime(start).getTime());
    console.log(`計測中: [[${noteLink}]] ${start} から ${elapsed}`);
  };

  switch (command) {
    case 'start':
    case 'complete': {
      const note = resolveNote(noteArg);
      if (!note) return 1;
      await (command === 'start' ? tracking.start(note) : tracking.complete(note));
      break;
    }
    case 'stop':
      await tracking.stop();
      break;
    case 'status':
      break;
    default:
      console.error(USAGE);
      return 1;
  }
  await printStatus();
  return 0;
}

main(process.argv.slice(2)).then(
  (code) => {
    process.exitCode = code;
  },
  (error: unknown) => {
    console.error(error);
    process.exitCode = 1;
  },
);
