import { type App, type Plugin, PluginSettingTab, Setting } from 'obsidian';
import { DEFAULT_SETTINGS, type TimeTrackerSettings } from '../core/settings';

/** 設定タブがプラグイン本体へ求める操作。main を import せず、本体側がこの形を満たす。 */
export interface SettingsHost {
  settings: TimeTrackerSettings;
  saveSettings(): Promise<void>;
  onLogFilePathChanged(): void;
  invalidateUndoSnapshot(): void;
  refreshFromLogFile(): void;
}

type StringSettingKey = {
  [K in keyof TimeTrackerSettings]: TimeTrackerSettings[K] extends string ? K : never;
}[keyof TimeTrackerSettings];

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
        this.plugin.refreshFromLogFile();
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

    this.addTrimmedTextSetting(containerEl, '実績プロパティ名', 'actualHoursProperty');
    this.addTrimmedTextSetting(containerEl, 'ステータスプロパティ名', 'statusProperty');
    this.addTrimmedTextSetting(containerEl, '着手中ステータス値', 'statusInProgress');
    this.addTrimmedTextSetting(containerEl, '保留ステータス値', 'statusPaused');
    this.addTrimmedTextSetting(containerEl, '完了ステータス値', 'statusCompleted');
    this.addTrimmedTextSetting(containerEl, '着手日プロパティ名', 'startDateProperty');
    this.addTrimmedTextSetting(containerEl, '完了日プロパティ名', 'completeDateProperty');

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
            this.plugin.refreshFromLogFile();
          }
        }),
      );

    this.addTrimmedTextSetting(containerEl, '日別内訳プロパティ名', 'dailyMinutesProperty');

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

  /** 前後の空白を除いて保存し、空文字のときは既定値へ戻すテキスト設定を追加する。 */
  private addTrimmedTextSetting(containerEl: HTMLElement, name: string, key: StringSettingKey) {
    new Setting(containerEl).setName(name).addText((text) =>
      text.setValue(this.plugin.settings[key]).onChange(async (value) => {
        this.plugin.settings[key] = value.trim() || DEFAULT_SETTINGS[key];
        this.plugin.invalidateUndoSnapshot();
        await this.plugin.saveSettings();
      }),
    );
  }
}
