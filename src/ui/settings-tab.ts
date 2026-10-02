import { App, Plugin, PluginSettingTab, Setting } from 'obsidian';
import { DEFAULT_SETTINGS, TimeTrackerSettings } from '../core/settings';

/** 設定タブがプラグイン本体へ求める操作。main を import せず、本体側がこの形を満たす。 */
export interface SettingsHost {
  settings: TimeTrackerSettings;
  saveSettings(): Promise<void>;
  onLogFilePathChanged(): void;
  invalidateUndoSnapshot(): void;
  refreshFromLogFile(): Promise<void>;
}

export class TimeTrackerSettingTab extends PluginSettingTab {
  constructor(
    app: App,
    private readonly plugin: Plugin & SettingsHost,
  ) {
    super(app, plugin);
  }

  display(): void {
    const { containerEl } = this;
    containerEl.empty();

    new Setting(containerEl).setName('ログファイルのパス').addText((text) =>
      text.setValue(this.plugin.settings.logFilePath).onChange(async (value) => {
        this.plugin.settings.logFilePath = value.trim() || DEFAULT_SETTINGS.logFilePath;
        this.plugin.onLogFilePathChanged();
        await this.plugin.saveSettings();
        await this.plugin.refreshFromLogFile();
      }),
    );

    new Setting(containerEl)
      .setName('対象フォルダ')
      .setDesc('このフォルダ配下のノートでのみ計測を開始できます。空にすると制限しません。')
      .addText((text) =>
        text.setValue(this.plugin.settings.targetFolder).onChange(async (value) => {
          // 空文字は「制限しない」という意味を持つ設定値のため、他の項目と異なりデフォルト値へのフォールバックを行わない。
          this.plugin.settings.targetFolder = value.trim();
          this.plugin.invalidateUndoSnapshot();
          await this.plugin.saveSettings();
        }),
      );

    new Setting(containerEl).setName('実績プロパティ名').addText((text) =>
      text.setValue(this.plugin.settings.actualHoursProperty).onChange(async (value) => {
        this.plugin.settings.actualHoursProperty =
          value.trim() || DEFAULT_SETTINGS.actualHoursProperty;
        this.plugin.invalidateUndoSnapshot();
        await this.plugin.saveSettings();
      }),
    );

    new Setting(containerEl).setName('ステータスプロパティ名').addText((text) =>
      text.setValue(this.plugin.settings.statusProperty).onChange(async (value) => {
        this.plugin.settings.statusProperty = value.trim() || DEFAULT_SETTINGS.statusProperty;
        this.plugin.invalidateUndoSnapshot();
        await this.plugin.saveSettings();
      }),
    );

    new Setting(containerEl).setName('着手中ステータス値').addText((text) =>
      text.setValue(this.plugin.settings.statusInProgress).onChange(async (value) => {
        this.plugin.settings.statusInProgress = value.trim() || DEFAULT_SETTINGS.statusInProgress;
        this.plugin.invalidateUndoSnapshot();
        await this.plugin.saveSettings();
      }),
    );

    new Setting(containerEl).setName('保留ステータス値').addText((text) =>
      text.setValue(this.plugin.settings.statusPaused).onChange(async (value) => {
        this.plugin.settings.statusPaused = value.trim() || DEFAULT_SETTINGS.statusPaused;
        this.plugin.invalidateUndoSnapshot();
        await this.plugin.saveSettings();
      }),
    );

    new Setting(containerEl).setName('完了ステータス値').addText((text) =>
      text.setValue(this.plugin.settings.statusCompleted).onChange(async (value) => {
        this.plugin.settings.statusCompleted = value.trim() || DEFAULT_SETTINGS.statusCompleted;
        this.plugin.invalidateUndoSnapshot();
        await this.plugin.saveSettings();
      }),
    );

    new Setting(containerEl).setName('着手日プロパティ名').addText((text) =>
      text.setValue(this.plugin.settings.startDateProperty).onChange(async (value) => {
        this.plugin.settings.startDateProperty = value.trim() || DEFAULT_SETTINGS.startDateProperty;
        this.plugin.invalidateUndoSnapshot();
        await this.plugin.saveSettings();
      }),
    );

    new Setting(containerEl).setName('完了日プロパティ名').addText((text) =>
      text.setValue(this.plugin.settings.completeDateProperty).onChange(async (value) => {
        this.plugin.settings.completeDateProperty =
          value.trim() || DEFAULT_SETTINGS.completeDateProperty;
        this.plugin.invalidateUndoSnapshot();
        await this.plugin.saveSettings();
      }),
    );

    new Setting(containerEl)
      .setName('日別の内訳を記録する')
      .setDesc(
        '日付ごとの作業分数を frontmatter に配列で書き込みます。日別・月別の集計に使えます。',
      )
      .addToggle((toggle) =>
        toggle.setValue(this.plugin.settings.dailyMinutesEnabled).onChange(async (value) => {
          this.plugin.settings.dailyMinutesEnabled = value;
          this.plugin.invalidateUndoSnapshot();
          await this.plugin.saveSettings();
          // OFFの間に記録したセッションは daily_minutes に反映されていないため、
          // ONに戻した直後に全ノートを再計算して取りこぼしを埋める。
          if (value) {
            await this.plugin.refreshFromLogFile();
          }
        }),
      );

    new Setting(containerEl).setName('日別内訳プロパティ名').addText((text) =>
      text.setValue(this.plugin.settings.dailyMinutesProperty).onChange(async (value) => {
        this.plugin.settings.dailyMinutesProperty =
          value.trim() || DEFAULT_SETTINGS.dailyMinutesProperty;
        this.plugin.invalidateUndoSnapshot();
        await this.plugin.saveSettings();
      }),
    );

    new Setting(containerEl)
      .setName('ログをソースモードで開く')
      .setDesc(
        'ログファイルを開いたときに自動でソースモードへ切り替えます。行数が多いテーブルの描画コストを避けられます。',
      )
      .addToggle((toggle) =>
        toggle.setValue(this.plugin.settings.openLogInSourceMode).onChange(async (value) => {
          this.plugin.settings.openLogInSourceMode = value;
          await this.plugin.saveSettings();
        }),
      );
  }
}
