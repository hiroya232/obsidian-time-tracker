import { App, Modal, Setting } from 'obsidian';

export class OutsideFolderModal extends Modal {
  constructor(
    app: App,
    private readonly targetFolder: string,
    private readonly onConfirm: () => void,
  ) {
    super(app);
  }

  onOpen(): void {
    const { contentEl } = this;
    contentEl.createEl('p', {
      text: `${this.targetFolder} 以外のノートです。計測を開始しますか？`,
    });
    new Setting(contentEl)
      .addButton((button) =>
        button
          .setButtonText('開始する')
          .setCta()
          .onClick(() => {
            this.onConfirm();
            this.close();
          }),
      )
      .addButton((button) => button.setButtonText('キャンセル').onClick(() => this.close()));
  }

  onClose(): void {
    this.contentEl.empty();
  }
}
