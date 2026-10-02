import { Notice } from 'obsidian';
import type { Notifier } from '../app/ports';

export class NoticeNotifier implements Notifier {
  notify(message: string): void {
    new Notice(message);
  }
}
