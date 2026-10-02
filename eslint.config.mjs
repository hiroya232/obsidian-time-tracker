import { defineConfig } from 'eslint/config';
import tseslint from 'typescript-eslint';
import obsidianmd from 'eslint-plugin-obsidianmd';
import { restrictedImportsOptions } from 'eslint-plugin-obsidianmd/dist/lib/ruleOptions.js';

// 層の依存方向は core ← app ← adapters/ui ← main（docs/architecture.md）。
// obsidianmd は eslint-comments/no-restricted-disable でこのルールの無効化コメントを禁止している。
// 同じルールに層ごとの禁止を重ねるため、obsidianmd の禁止リスト（restrictedImportsOptions）を
// 各設定の paths に含め、上書きで消えないようにする。
// restrictedImportsOptions は obsidianmd の公開 export ではなく deep import で取得している。
// obsidianmd の更新で壊れたら、禁止リストを自前で定義し直す。
const layerImports = (layerPaths, layerPatterns) => [
  'error',
  {
    paths: [...restrictedImportsOptions, ...layerPaths],
    patterns: layerPatterns,
  },
];
const obsidianPath = {
  name: 'obsidian',
  message: 'obsidian への依存は adapters / ui / main に閉じる（docs/architecture.md）。',
};
// src 配下のディレクトリは core / app / adapters / ui のみのため、深さに依存しない glob でも
// 別ディレクトリへ誤検知しない。
const forbid = (layer, message) => ({ group: [`**/${layer}/**`], message });
const forbidMain = {
  group: ['**/main'],
  message: 'main は合成ルートで、各層から参照すると循環する。必要な操作は interface 経由で受け取る（docs/architecture.md）。',
};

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
    files: ['**/*.ts', '**/*.mts'],
    rules: {
      '@typescript-eslint/no-restricted-imports': layerImports([], []),
    },
  },
  {
    files: ['src/core/**/*.ts'],
    rules: {
      '@typescript-eslint/no-restricted-imports': layerImports(
        [obsidianPath],
        [
          forbid('app', 'core は app に依存しない。'),
          forbid('adapters', 'core は adapters に依存しない。'),
          forbid('ui', 'core は ui に依存しない。'),
          forbidMain,
        ],
      ),
    },
  },
  {
    files: ['src/app/**/*.ts'],
    rules: {
      '@typescript-eslint/no-restricted-imports': layerImports(
        [obsidianPath],
        [
          forbid('adapters', 'app は adapters に依存しない。I/O はポート経由にする。'),
          forbid('ui', 'app は ui に依存しない。'),
          forbidMain,
        ],
      ),
    },
  },
  {
    files: ['src/adapters/**/*.ts'],
    rules: {
      '@typescript-eslint/no-restricted-imports': layerImports(
        [],
        [forbid('ui', 'adapters は ui に依存しない。'), forbidMain],
      ),
    },
  },
  {
    files: ['src/ui/**/*.ts'],
    rules: {
      '@typescript-eslint/no-restricted-imports': layerImports([], [forbidMain]),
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
