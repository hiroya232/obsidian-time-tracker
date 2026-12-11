#!/usr/bin/env bash
# PR 本文の「## プレビュー」節に、プレビュー環境の URL を書く・消す。
# 使い方: preview-urls.sh <PR 番号> [--clear]
# --clear が無ければ、標準入力の Markdown を範囲に書く。
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 || ($# -eq 2 && $2 != --clear) ]]; then
  echo "::error title=preview-urls::使い方: preview-urls.sh <PR 番号> [--clear]" >&2
  exit 1
fi
pr=$1
mode=${2:-write}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [[ $mode == write ]]; then
  cat >"$tmp/urls"
  if ! grep -q '[^[:space:]]' "$tmp/urls"; then
    echo "::error title=preview-urls::標準入力が空。書く URL を渡す。" >&2
    exit 1
  fi
fi

# 本文は引数や環境変数の長さの上限を超えうるため、ファイルで受け渡す。
gh api "repos/$GITHUB_REPOSITORY/pulls/$pr" >"$tmp/pr.json"

python3 - "$mode" "$tmp" <<'PY'
import json, re, sys

mode, tmp = sys.argv[1], sys.argv[2]
START_PREFIX = "<!-- preview-urls:start"
START = "<!-- preview-urls:start（ここから preview-urls:end までは CI が書き換える。手で書くものはこの外に置く） -->"
END = "<!-- preview-urls:end -->"

with open(f"{tmp}/pr.json", encoding="utf-8") as f:
    body = json.load(f)["body"] or ""
# Web UI で編集した本文は CRLF のことがあるので、本文の改行に合わせる。
nl = "\r\n" if "\r\n" in body else "\n"
heading = re.compile(r"^## .*?\r?$", re.M)

# コードブロックで引用した見出しやマーカーを本物と取り違えないよう、ブロックを空白に置き換えた写しで位置を探す。
def mask(text):
    out, fence = [], None
    for line in text.splitlines(keepends=True):
        m = re.match(r" {0,3}(`{3,}|~{3,})", line)
        if fence is None and m:
            fence = m.group(1)
        elif fence and m and m.group(1).startswith(fence) and not line.strip().strip(fence[0]):
            out.append(re.sub(r"[^\r\n]", " ", line))
            fence = None
            continue
        out.append(re.sub(r"[^\r\n]", " ", line) if fence else line)
    return "".join(out)

plain = mask(body)
# インラインコードやインデントしたコード例の中のマーカーを避けるため、行頭のものだけを数える。
ms = re.search(r"^ {0,3}" + re.escape(START_PREFIX), plain, re.M)
me = re.search(r"^ {0,3}" + re.escape(END), plain[ms.end():], re.M) if ms else None
has_range = bool(ms and me)
if has_range:
    s = ms.start()
    e = ms.end() + me.end()

if mode == "write":
    with open(f"{tmp}/urls", encoding="utf-8") as f:
        urls = f.read().strip("\r\n").replace("\r\n", "\n").replace("\n", nl)
    block = f"{START}{nl}{urls}{nl}{END}"
    if has_range:
        new = body[:s] + block + body[e:]
    elif m := re.search(r"^## プレビュー[ \t]*\r?$", plain, re.M):
        eol = m.end() - (1 if m.group().endswith("\r") else 0)
        new = body[:eol] + nl + nl + block + body[eol:]
    else:
        section = f"## プレビュー{nl}{nl}{block}{nl}{nl}"
        heads = list(heading.finditer(plain))
        if len(heads) >= 2:
            new = body[: heads[1].start()] + section + body[heads[1].start():]
        else:
            new = (body.rstrip("\r\n") + nl + nl if body.strip() else "") + section.rstrip("\r\n") + nl
else:
    new = body
    if has_range:
        heads = list(heading.finditer(plain))
        before = [h for h in heads if h.start() < s]
        after = [h for h in heads if h.start() >= e]
        h = before[-1] if before else None
        end = after[0].start() if after else len(body)
        rest = body[h.end():s] + body[e:end] if h else ""
        if h and h.group().rstrip("\r").rstrip() == "## プレビュー" and not rest.strip():
            new = body[: h.start()] + body[end:]
            if not after:
                new = new.rstrip("\r\n") + nl if new.strip() else ""
        else:
            new = body[:s] + re.sub(r"^(?:\r?\n)+", "", body[e:])

if new != body:
    with open(f"{tmp}/patch.json", "w", encoding="utf-8") as f:
        json.dump({"body": new}, f, ensure_ascii=False)
PY

if [[ -f $tmp/patch.json ]]; then
  gh api --method PATCH "repos/$GITHUB_REPOSITORY/pulls/$pr" --input "$tmp/patch.json" >/dev/null
fi
