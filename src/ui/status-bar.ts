import { formatElapsed, parseDateTime } from '../core/duration';
import { findNewestOpenEntryIndex, type TimeLogEntry } from '../core/log';

/** ステータスバー項目のうち、このクラスが使う操作。Obsidian の HTMLElement がそのまま満たす。 */
export interface StatusBarItem {
  addClass(...classes: string[]): void;
  setText(text: string): void;
}

interface ActiveSession {
  start: string;
  noteLink: string;
}

/**
 * 計測中セッションを保持し、ステータスバーに `⏱ ノート 経過時間` を表示する（docs/spec.md 2.5）。
 * 計測中のセッションは未終了行のうち開始時刻が最も新しいもの（docs/spec.md 2.3）。
 * 経過時間を進めるには tick を1秒ごとなどに呼ぶ。
 */
export class StatusBar {
  private activeSession: ActiveSession | null = null;

  constructor(
    private readonly item: StatusBarItem,
    private readonly now: () => Date,
  ) {
    item.addClass('time-tracker-status-bar-item');
  }

  /** ログのエントリに合わせて計測中セッションを更新し、表示へ反映する。 */
  refresh(entries: TimeLogEntry[]): void {
    const openIndex = findNewestOpenEntryIndex(entries);
    if (openIndex === -1) {
      this.activeSession = null;
    } else {
      const entry = entries[openIndex];
      this.activeSession = { start: entry.start, noteLink: entry.noteLink };
    }
    this.tick();
  }

  /** 計測中のセッションがあるか。 */
  isTracking(): boolean {
    return this.activeSession !== null;
  }

  /** 経過時間の表示を現在時刻へ進める。 */
  tick(): void {
    if (!this.activeSession) {
      this.item.setText('');
      return;
    }

    const elapsedMs = this.now().getTime() - parseDateTime(this.activeSession.start).getTime();
    this.item.setText(`⏱ ${this.activeSession.noteLink} ${formatElapsed(elapsedMs)}`);
  }
}
