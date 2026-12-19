#!/usr/bin/env python3
"""開発規約の共通の核を、cwd のリポの AGENTS.md に合わせる (ADR 0259)。

核の文面の正本は、このプラグインの core/core.md だけ。各リポの AGENTS.md には、印で囲んだ区間として
写しを置く。Codex とクラウドのセッションには、取り込み (@import) も ~/.claude も届かないので、
リポジトリの中に本文が要る。写しのずれは、区間に入れたハッシュで機械が見る。

    rs-core-sync.py            # 正本と同じか (同じなら 0、違えば 1)
    rs-core-sync.py --write    # 正本に合わせて書く。区間の外は 1 バイトも変えない
    rs-core-sync.py --verify   # 区間が手で書き換えられていないかだけを見る。正本より古いだけなら 0

1 行目に状態を出す:
    current    正本と同じ
    stale      手は入っていないが、正本より古い (--write で追いつく)
    edited     区間の中が手で書き換えられている
    broken     印が片方だけ、または 2 組以上ある
    missing    区間が無い
    reference  規約の正本を、ほかのリポの AGENTS.md に置くと宣言している (写しを持たないのが正しい)

--verify を分けるのは CI のため。正本との差で落とすと、こちらの更新だけで全リポの PR が赤くなる
(ADR 0027 が跨ぎの契約を PR CI に置かないのと同じ理由)。

区間は最初の「## 」見出しの前に入れる。Codex は AGENTS.md を既定で 32 KiB までしか読まないので、
末尾に足すと大きいファイルでは届かない。
"""

import hashlib
import os
import re
import subprocess
import sys
from pathlib import Path

CORE = Path(__file__).resolve().parent.parent / "core" / "core.md"
IMPORT = b"@AGENTS.md"
BEGIN = re.compile(rb"^<!-- repo-core:begin sha256=([0-9a-f]{12})[^\n]*-->\r?\n", re.M)
END = re.compile(rb"^<!-- repo-core:end -->[ \t]*\r?$", re.M)
ANY_MARK = re.compile(rb"^<!-- repo-core:(?:begin|end)\b", re.M)
HEADING = re.compile(rb"^## ", re.M)
FENCE = re.compile(rb"^(?:```|~~~)", re.M)
REFERENCE = re.compile(rb"https://github\.com/[\w.-]+/[\w.-]+/blob/[\w./-]+/AGENTS\.md")
REFERENCE_LINES = 20  # 宣言は冒頭に置く。本文の途中のただのリンクを宣言と読まない


def digest(body):
    return hashlib.sha256(body.replace(b"\r\n", b"\n").strip(b"\n")).hexdigest()[:12].encode()


def region(core):
    note = (
        " 生成物。直すのは shinyaoguri/claude-plugins の plugins/repo-standards/core/core.md"
    ).encode()
    return (
        b"<!-- repo-core:begin sha256=" + digest(core) + note + b" -->\n"
        + core.strip(b"\n") + b"\n<!-- repo-core:end -->"
    )


def locate(text):
    """(状態, 開始, 終了, 区間の本文)。状態は found / missing / broken。"""
    marks = len(ANY_MARK.findall(text))
    if marks == 0:
        return "missing", None, None, None
    begin = BEGIN.search(text)
    end = END.search(text, begin.end()) if begin else None
    if marks != 2 or not end:
        return "broken", None, None, None
    stop = end.end() - (1 if end.group().endswith(b"\r") else 0)
    return "found", begin.start(), stop, (begin.group(1), text[begin.end():end.start()])


def state_of(text, core):
    kind, _, _, found = locate(text)
    if kind == "missing":
        head = b"\n".join(text.split(b"\n")[:REFERENCE_LINES])
        return "reference" if REFERENCE.search(head) else "missing"
    if kind == "broken":
        return "broken"
    stamped, body = found
    if stamped != digest(body):
        return "edited"
    return "current" if stamped == digest(core) else "stale"


def insert_at(text):
    """最初の「## 」見出しの位置。コードブロックの中の ## は見出しと数えない。無ければ末尾。"""
    for heading in HEADING.finditer(text):
        if len(FENCE.findall(text, 0, heading.start())) % 2 == 0:
            return heading.start()
    return len(text)


def place(text, core):
    kind, start, stop, _ = locate(text)
    new = region(core)
    if kind == "found":
        return text[:start] + new + text[stop:]
    at = insert_at(text)
    before, after = text[:at], text[at:]
    if before and not before.endswith(b"\n"):
        before += b"\n"
    if before and not before.endswith(b"\n\n"):
        before += b"\n"
    return before + new + b"\n" + (b"\n" + after if after else b"")


def load(root):
    """(AGENTS.md の中身, CLAUDE.md を @AGENTS.md に置き換えるか, 伝えること)。

    規約の本文を AGENTS.md に 1 本化する。Codex は CLAUDE.md を読まないので、CLAUDE.md だけの
    リポは中身を移し、AGENTS.md が CLAUDE.md への symlink なら向きを入れ替える。
    """
    agents, claude = root / "AGENTS.md", root / "CLAUDE.md"
    notes = []
    linked = agents.is_symlink() and agents.resolve() == claude.resolve()
    if agents.exists() and not linked:
        if not claude.exists():
            return agents.read_bytes(), True, notes
        if not claude.is_symlink() and not re.search(
            rb"^@(?:\./)?AGENTS\.md\s*$", claude.read_bytes(), re.M
        ):
            notes.append("CLAUDE.md が @AGENTS.md を取り込んでいない。Claude Code に核が届かないので 1 行足す")
        return agents.read_bytes(), False, notes
    if claude.exists():
        text = claude.read_bytes()
        if re.search(rb"^@\S+", text, re.M):
            notes.append("移した本文に @ の取り込みがある。Codex は解さないので、本文へ書き下すか CLAUDE.md へ戻す")
        return re.sub(rb"\A# CLAUDE\.md(?=\r?\n)", b"# AGENTS.md", text), True, notes
    return f"# {root.name}\n".encode(), True, notes


def main(argv):
    modes = {"--check", "--write", "--verify"}
    if len(argv) > 1 or (argv and argv[0] not in modes):
        print("使い方: rs-core-sync.py [--check | --write | --verify]", file=sys.stderr)
        return 2
    mode = argv[0] if argv else "--check"
    top = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=False
    )
    if top.returncode != 0:
        print("git リポジトリの中で実行する", file=sys.stderr)
        return 2
    root = Path(top.stdout.strip())
    core = Path(os.environ.get("REPO_CORE_MD") or CORE).read_bytes()
    agents, claude = root / "AGENTS.md", root / "CLAUDE.md"

    if mode != "--write":
        state = state_of(agents.read_bytes(), core) if agents.exists() else "missing"
        print(state)
        good = {"current", "reference"} | ({"stale"} if mode == "--verify" else set())
        if state not in good:
            print("直し方: 核は手で書かず、repo-standards プラグインの rs-core-sync.py --write で合わせる。"
                  "リポ固有の規約は区間の外に書く", file=sys.stderr)
        return 0 if state in good else 1

    text, rewrite_claude, notes = load(root)
    state = state_of(text, core)
    if state == "reference":
        print(state)
        return 0
    if state == "broken":
        print(state)
        print("印が揃っていない。どこまでが核か決められないので、印を手で直してから打ち直す", file=sys.stderr)
        return 1
    if agents.is_symlink():
        agents.unlink()
    updated = place(text, core)
    if not agents.exists() or agents.read_bytes() != updated:
        agents.write_bytes(updated)
    if rewrite_claude:
        claude.write_bytes(IMPORT + b"\n")
    print("current")
    for note in notes:
        print(f"注意: {note}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
