import { defineConfig } from 'eslint/config';
import tseslint from 'typescript-eslint';
import obsidianmd from 'eslint-plugin-obsidianmd';

export default defineConfig([
  {
    // verify-vault はローカル動作確認専用のシンボリックリンクを含む（Git追跡対象外、AGENTS.md参照）
    ignores: ['dist/**', 'node_modules/**', 'apm_modules/**', 'verify-vault/**'],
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
    // ビルド用スクリプトはNode上でのみ実行され、プラグイン本体にバンドルされないため対象外にする
    files: ['esbuild.config.mjs'],
    rules: {
      'obsidianmd/no-nodejs-modules': 'off',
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
