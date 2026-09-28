# セキュリティ構成

2 層防御:

- **L2: [`.devcontainer/init-firewall.sh`](.devcontainer/init-firewall.sh)**
  egress allowlist 以外をブロック（`postStartCommand` で起動時実行）
- **L1: ユーザレベルの `~/.claude/`（dotfiles 経由で配布）**
  危険コマンド deny / 機密パスアクセス検知 / プロンプトインジェクション検知。
  このテンプレートには同梱せず、dotfiles の `claude/settings.json` + `claude/hooks/` が
  コンテナ起動後に `~/.claude/` へ展開されて有効化される。

許可ドメインの追加は [`init-firewall.sh`](.devcontainer/init-firewall.sh) を直接編集する。deny ルールの追加は dotfiles の `claude/settings.json` を編集する（このリポジトリの管理外）。デフォルトで許可しているドメイン:

- **Anthropic**: `api.anthropic.com`, `claude.ai`, `downloads.claude.ai`, `console.anthropic.com`
- **OpenAI / Codex**: `auth.openai.com`, `chatgpt.com`, `api.openai.com`
- **その他**: GitHub, npm, PyPI（`pypi.org` / `files.pythonhosted.org` — codd-dev用。[AGENTS.md](AGENTS.md) 参照）, VS Code Marketplace, Statsig, Sentry

## Codex CLI 用の sandbox 緩和

`/codex:review`（Codex CLI）は内部サンドボックスに `bwrap`（bubblewrap）を使い、非特権ユーザー名前空間
（`CLONE_NEWUSER`）、mount、`/proc` の再マウントを要求する。Docker の既定 seccomp、AppArmor、`/proc` マスクは
これを拒否するため、`compose.yaml` の該当サービスに `security_opt: [seccomp:unconfined, apparmor=unconfined,
systempaths=unconfined]` を設定している。CI runner ではさらに
`kernel.apparmor_restrict_unprivileged_userns=0` を設定する。

- **境界は崩さない**: `SYS_ADMIN` や `privileged: true` は付与しない。コンテナの capability 制限（`cap_add: NET_ADMIN/NET_RAW` のみ）と
  `init-firewall.sh` による egress ホワイトリストが、Claude Code を `--dangerously-skip-permissions` で
  安全に運用するための境界として維持される。OpenAI 公式の secure devcontainer 実装
  （[openai/codex PR #17547](https://github.com/openai/codex/pull/17547)）も同じ方針（`SYS_ADMIN`/カスタム
  seccomp プロファイルではなく `seccomp:unconfined`）を採用している
- 反映には DevContainer の Rebuild が必要（`security_opt` はランタイム反映不可）

## Codex CLI 実行体の配置

Codex CLI の本体は `~/.codex/packages/standalone`（named volume）に置く。background server が
このパスを固定参照するためで、公式インストーラの既定レイアウトそのものである。`~/.codex` は
`auth.json` と同居する node 書き込み可の領域なので、実行体が改変されるとコンテナ再作成を跨いで
持続する。この構成は node 権限の奪取自体を L1/L2 で防ぐ方針を変えるものではなく、
実行体の改変を疑う場合は volume を削除して再作成する。

## ⚠️ 信頼できないリポジトリで起動しない

`.claude/settings.json` の `SessionStart` フック等を悪用する攻撃（GHSA-ph6w-f82w-28w6）が実証されている。
このテンプレート自体は `.claude/` を同梱しないが、開発対象としてクローンするリポジトリが独自に
`.claude/` や `.mcp.json` を持ち込む場合は、Claude Code 起動前に削除すること:

```bash
rm -rf .claude/ .mcp.json
```
