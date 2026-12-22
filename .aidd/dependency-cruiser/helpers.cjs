const DOMAIN = "(^|/)domain/";
const APPLICATION = "(^|/)application/";
const INFRASTRUCTURE = "(^|/)infrastructure/";
const LAYERS = [DOMAIN, APPLICATION, INFRASTRUCTURE];
const NODE_MODULES = "(^|/)node_modules/";
const TEST_FILE = "[.](test|spec)[.][cm]?[jt]sx?$";
const SOURCE_FILE = "[.][cm]?[jt]sx?$";

/**
 * 層の外にあるソースファイルを違反にする `required` ルールを返す。
 * どの依存にも一致しない `to.path` を要求することで、`module` に一致したファイルすべてを違反にする。
 *
 * @param {{ entries: string[] }} params entries はエントリとして認めるパスの正規表現。
 */
function unlayeredFilesRule({ entries }) {
  return {
    name: "no-unlayered-files",
    comment:
      "ソースファイルは domain / application / infrastructure のいずれか、またはエントリに置く。",
    severity: "error",
    module: {
      path: SOURCE_FILE,
      pathNot: [...LAYERS, NODE_MODULES, ...entries],
    },
    to: { path: "^no-module-has-this-path$" },
  };
}

/**
 * npm パッケージ名から、`to.path` に渡す正規表現の配列を作る。
 * 解決先は node_modules/<名前>、node_modules/@types/<名前>（@scope/name は @types/scope__name）、未解決時の import 文字列の3通りになる。
 *
 * @param {string[]} names
 */
function packagePaths(names) {
  const escape = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const installed = names.map(escape).join("|");
  const typesOnly = names
    .map((name) => escape(name.replace(/^@([^/]+)\//, "$1__")))
    .join("|");
  return [
    `(^|/)node_modules/(${installed})/`,
    `(^|/)node_modules/@types/(${typesOnly})/`,
    `^(${installed})(/|$)`,
  ];
}

// 利用側が足す options は extends の浅いマージで丸ごと置き換わるため、
// 利用側は `{ ...options, 足す分 }` のように展開して使う（README を参照）。
const options = {
  doNotFollow: { path: [NODE_MODULES] },
  // import type だけの依存も検査対象にする。
  tsPreCompilationDeps: true,
  // package.json の exports と、型定義だけのパッケージ（main が空で types だけ）を解決できるようにする。
  enhancedResolveOptions: {
    exportsFields: ["exports"],
    conditionNames: ["import", "require", "node", "default", "types"],
    mainFields: ["module", "main", "types", "typings"],
  },
};

module.exports = {
  DOMAIN,
  APPLICATION,
  INFRASTRUCTURE,
  NODE_MODULES,
  TEST_FILE,
  options,
  unlayeredFilesRule,
  packagePaths,
};
