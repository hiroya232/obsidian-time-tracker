const {
  DOMAIN,
  APPLICATION,
  INFRASTRUCTURE,
  NODE_MODULES,
  TEST_FILE,
  options,
} = require("./helpers.cjs");

// typescript が無いと depcruise は .ts を解析できず、違反を検出しないまま終了コード0で終わる
// （理由は docs/decisions/0018-define-app-layers-and-lint-with-dependency-cruiser.md）。
// depcruise は実行時のディレクトリ（プロジェクト直下）を起点に typescript を探すので、ここでも揃える。
try {
  require.resolve("typescript", { paths: [process.cwd()] });
} catch {
  throw new Error(
    "共通のアーキテクチャルールには typescript が要る。プロジェクト直下の devDependency に typescript を追加し、プロジェクト直下で depcruise を実行すること（docs/decisions/0018-define-app-layers-and-lint-with-dependency-cruiser.md）。",
  );
}

// 依存の種類（local など）はモノレポのワークスペース経由の import で変わるため、解決先のパスで判定する。
const projectFileOutside = (allowedLayers) => ({
  couldNotResolve: false,
  dependencyTypesNot: ["core"],
  pathNot: [...allowedLayers, NODE_MODULES],
});

/** @type {import('dependency-cruiser').IConfiguration} */
module.exports = {
  forbidden: [
    {
      name: "domain-inward-only",
      comment:
        "domain は domain 以外のプロジェクト内ファイルを import できない。業務ルールの外側（application・infrastructure・エントリ）への依存を無くすこと。",
      severity: "error",
      from: { path: DOMAIN },
      to: projectFileOutside([DOMAIN]),
    },
    {
      name: "application-inward-only",
      comment:
        "application は domain と application 以外のプロジェクト内ファイルを import できない。infrastructure・エントリへの依存を、ポート（interface）越しの依存に置き換えること。",
      severity: "error",
      from: { path: APPLICATION },
      to: projectFileOutside([DOMAIN, APPLICATION]),
    },
    {
      name: "infrastructure-inward-only",
      comment:
        "infrastructure は層の外（エントリなど）のファイルを import できない。組み立てはエントリ側で行うこと。",
      severity: "error",
      from: { path: INFRASTRUCTURE },
      to: projectFileOutside([DOMAIN, APPLICATION, INFRASTRUCTURE]),
    },
    {
      name: "domain-no-node-builtins",
      comment:
        "domain は Node.js の組み込みモジュールを import できない（テストファイルを除く）。I/O はポートの実装（infrastructure）に移すこと。",
      severity: "error",
      from: { path: DOMAIN, pathNot: [TEST_FILE] },
      to: { dependencyTypes: ["core"] },
    },
    {
      name: "no-circular",
      comment:
        "実行時の循環依存を禁止する（import type だけで閉じる循環は対象外）。依存の向きを片方に揃えること。",
      severity: "error",
      from: {},
      to: {
        circular: true,
        viaOnly: { dependencyTypesNot: ["type-only"] },
      },
    },
    {
      name: "no-unresolvable",
      comment:
        "解決できない import は層のルールをすり抜けるため、それ自体を違反にする。import 先のパスか依存の導入を直すこと。",
      severity: "error",
      from: {},
      to: { couldNotResolve: true },
    },
  ],
  options,
};
