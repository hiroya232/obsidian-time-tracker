import { defineConfig } from 'eslint/config';
import tseslint from 'typescript-eslint';
import obsidianmd from 'eslint-plugin-obsidianmd';

export default defineConfig([
  {
    // vault/ は検証用vaultの実ディレクトリ（Git追跡対象外、AGENTS.md参照）
    // .devcontainer/semgrep/tests/ は semgrep ルール検証用フィクスチャで、
    // eval・require 等の危険パターンを意図的に含むため対象外にする
    ignores: ['dist/**', 'node_modules/**', 'apm_modules/**', 'vault/**', '.devcontainer/semgrep/tests/**'],
  },
  ...obsidianmd.configs.recommended,
  {
    files: ['**/*.ts', '**/*.mts'],
    languageOptions: {
      parser: tseslint.parser,
      parserOptions: {
        project: './tsconfig.json',
        tsconfigRootDir: import.meta.dirname,
      },
    },
  },
  {
    // ビルド用スクリプトはNode上でのみ実行され、プラグイン本体にバンドルされないため対象外にする。
    // no-console: 反映結果をターミナルへ出すためのログで、プラグイン本体の実行時ログではない。
    // hardcoded-config-path: 検証用vaultへの反映先パス構築であり、Obsidian実行時のVault API呼び出しではない。
    files: ['esbuild.config.mjs'],
    rules: {
      'obsidianmd/no-nodejs-modules': 'off',
      'obsidianmd/rule-custom-message': 'off',
      'obsidianmd/hardcoded-config-path': 'off',
    },
  },
  {
    // esbuild.config.mjsのexternal一覧生成に必須の依存（tech-stack.md 5.3）のため許可する
    files: ['package.json'],
    rules: {
      'depend/ban-dependencies': 'off',
    },
  },
]);
