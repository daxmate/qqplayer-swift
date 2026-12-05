#!/usr/bin/env python3
"""文档引用存在性检查：`docs/**/*.md` 与根目录 `*.md` 里点名的仓库相对路径必须真实存在。

为什么有它：文档漂移最常见的形态不是「写错了话」，而是「点名的文件已被改名/删除」——
读者点进去是空的，CI 却全绿。本脚本只做一件事：把严格限定的反引号路径 token 抽出来，
逐个断言存在于当前工作树。

判定口径（刻意窄，宁可漏报不可误报）：
- 只扫反引号行内代码，且 token 必须
  - 是仓库相对路径（不以 `~/`、`/`、`http` 开头）；
  - 含 `/`；
  - 扩展名属于 EXTENSIONS。
- 排除动态/示意形态：含 `${…}`、`<>`、`*`、`…`、`...`、空格、`#`，
  以及 `build/` / `DerivedData` 路径。
- 存在性按两个根依次解析：仓库根 → 源码根 `TingFi/`（文档长期用 target 内简写，
  如 `Models/WidgetData.swift`）；两处都没有 = 红。不做全仓按文件名猜测。
- 命中路径必须存在，否则红；刻意的示例路径登记在 `scripts/doc-references-allowlist.txt`
  （每行「路径  # 理由」）。
- `path.swift:123` 这类带行号的 token 因扩展名不匹配而自然跳过（行号本身不可守护，
  文档里应尽量改用符号名）。

用法：
  python3 scripts/check-doc-references.py            # 检查当前仓库
  python3 scripts/check-doc-references.py --selftest # 用 /tmp 合成仓库自证判据
"""

from __future__ import annotations

import argparse
import re
import shutil
import sys
import tempfile
from pathlib import Path

EXTENSIONS = {
    ".swift", ".py", ".sh", ".yml", ".yaml", ".json",
    ".md", ".tsv", ".plist", ".entitlements", ".xcconfig",
}

ALLOWLIST_REL = Path("scripts/doc-references-allowlist.txt")

# 行内代码：单行、成对反引号；不跨行（文档里的代码块不会被匹配到）。
CODE_SPAN_RE = re.compile(r"`([^`\n]+)`")

EXCLUDED_SUBSTRINGS = ("$" + "{", "<", ">", "*", "…", "...", " ", "#")

# 存在性判定的查找根（按顺序）：仓库根 → 源码根 TingFi/。
# 文档里长期用 target 内相对简写（如 `Models/WidgetData.swift`），它不是仓库相对路径，
# 但读者关心的仍是「这个源文件还在不在」；只补这一层，不按文件名猜测、不做全仓搜索。
RESOLUTION_ROOTS = (Path("."), Path("TingFi"))


def is_candidate(token: str) -> bool:
    """按文档化的窄口径判断 token 是否值得检查。"""
    if not token:
        return False
    if token.startswith(("~/", "/", "http://", "https://")):
        return False
    if "/" not in token:
        return False
    if any(bad in token for bad in EXCLUDED_SUBSTRINGS):
        return False
    if token.startswith("build/") or "/build/" in token or "DerivedData" in token:
        return False
    return Path(token).suffix.lower() in EXTENSIONS


def load_allowlist(root: Path) -> dict[str, str]:
    """读 allowlist；返回 路径 -> 理由。文件不存在 = 空表。"""
    path = root / ALLOWLIST_REL
    allowed: dict[str, str] = {}
    if not path.is_file():
        return allowed
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line:
            continue
        token, _, reason = line.partition("#")
        token = token.strip()
        if token:
            allowed[token] = reason.strip()
    return allowed


def iter_docs(root: Path) -> list[Path]:
    docs = sorted((root / "docs").rglob("*.md")) if (root / "docs").is_dir() else []
    root_docs = sorted(p for p in root.glob("*.md") if p.is_file())
    seen: set[Path] = set()
    result: list[Path] = []
    for path in docs + root_docs:
        key = path.resolve()
        if key not in seen:
            seen.add(key)
            result.append(path)
    return result


def scan(root: Path, allowlist: dict[str, str] | None = None):
    """返回 (doc_count, token_count, missing, allowlisted_hits)。missing 元素 = (doc, lineno, token)。"""
    allowlist = allowlist or {}
    docs = iter_docs(root)
    tokens = 0
    missing = []
    allowlisted_hits = 0

    for doc in docs:
        text = doc.read_text(encoding="utf-8", errors="replace")
        for lineno, line in enumerate(text.splitlines(), start=1):
            for match in CODE_SPAN_RE.finditer(line):
                token = match.group(1)
                if not is_candidate(token):
                    continue
                tokens += 1
                if token in allowlist:
                    allowlisted_hits += 1
                    continue
                if not _resolves(root, token):
                    missing.append((doc, lineno, token))

    return len(docs), tokens, missing, allowlisted_hits


def _resolves(root: Path, token: str) -> bool:
    return any((root / base / token).exists() for base in RESOLUTION_ROOTS)


def main(root: Path | None = None) -> int:
    root = root or Path(__file__).resolve().parent.parent
    allowlist = load_allowlist(root)
    doc_count, token_count, missing, allowlisted_hits = scan(root, allowlist)

    print(f"检查 {doc_count} 份文档（docs/**/*.md + 根目录 *.md），"
          f"命中 {token_count} 个路径 token（allowlist 放行 {allowlisted_hits} 个）")
    if missing:
        print(f"❌ {len(missing)} 处引用指向不存在的路径：")
        for doc, lineno, token in missing:
            rel = doc.relative_to(root) if doc.is_relative_to(root) else doc
            print(f"  {rel}:{lineno}: {token}")
        return 1
    print("✅ 全部路径存在")
    return 0


def _expect(condition: bool, message: str, failures: list[str]) -> None:
    print(("  ✅ " if condition else "  ❌ ") + message)
    if not condition:
        failures.append(message)


def selftest() -> int:
    """在 /tmp 合成仓库里证明：存在通过 / 缺失变红 / allowlist 放行 / 排除形态不误报。"""
    base = Path(tempfile.mkdtemp(prefix="docref-selftest-"))
    failures: list[str] = []
    try:
        root = base / "repo"
        (root / "docs" / "nested").mkdir(parents=True)
        (root / "TingFi" / "Services").mkdir(parents=True)
        (root / "TingFi" / "Services" / "Real.swift").write_text("// real\n", encoding="utf-8")

        (root / "docs" / "good.md").write_text(
            "见 `TingFi/Services/Real.swift` 与 `docs/nested/note.md`。\n",
            encoding="utf-8",
        )
        (root / "docs" / "nested" / "note.md").write_text("说明。\n", encoding="utf-8")
        (root / "README.md").write_text("根文档：`TingFi/Services/Real.swift`。\n", encoding="utf-8")

        allowlist_path = root / ALLOWLIST_REL
        allowlist_path.parent.mkdir(parents=True, exist_ok=True)
        allowlist_path.write_text(
            "docs/example/ghost.swift  # 自证用的刻意示例\n",
            encoding="utf-8",
        )

        # 1) 存在的路径 + 根目录文档都通过
        doc_count, token_count, missing, _ = scan(root, load_allowlist(root))
        _expect(doc_count == 3, f"扫描到 3 份文档（实际 {doc_count}）", failures)
        _expect(token_count == 3 and not missing,
                f"存在的路径全部通过（token={token_count}, missing={missing}）", failures)

        # 2) 注入不存在路径 → 必须变红（先回读确认注入生效）
        bad = root / "docs" / "bad.md"
        bad.write_text("坏引用：`TingFi/Services/Ghost.swift`。\n", encoding="utf-8")
        bad_text = bad.read_text(encoding="utf-8")
        _expect("TingFi/Services/Ghost.swift" in bad_text, "注入已落盘（回读命中）", failures)
        _, _, missing, _ = scan(root, load_allowlist(root))
        _expect([t for _, _, t in missing] == ["TingFi/Services/Ghost.swift"],
                f"不存在的路径必须报出（实际 {missing}）", failures)

        # 3) allowlist 放行刻意示例
        (root / "docs" / "example.md").write_text(
            "示例：`docs/example/ghost.swift`。\n", encoding="utf-8"
        )
        _, _, missing, allowlisted_hits = scan(root, load_allowlist(root))
        _expect(allowlisted_hits == 1, f"allowlist 命中 1 次（实际 {allowlisted_hits}）", failures)
        _expect([t for _, _, t in missing] == ["TingFi/Services/Ghost.swift"],
                "allowlist 路径不再报错、其它缺失仍报", failures)

        # 4) 被排除的形态不得误报（全部指向不存在的路径）
        excluded_examples = [
            "~/Library/Logs/ghost.swift",
            "/usr/local/ghost.swift",
            "https://example.com/ghost.md",
            "$" + "{SRCROOT}/ghost.swift",
            "docs/*.md",
            "docs/a…b.md",
            "docs/a...b.md",
            "docs/a b.md",
            "docs/ghost.md#section",
            "build/ghost.swift",
            "DerivedData/ghost.swift",
            "TingFi/Services/Ghost",
        ]
        (root / "docs" / "excluded.md").write_text(
            "\n".join("`" + item + "`" for item in excluded_examples) + "\n",
            encoding="utf-8",
        )
        _, _, missing, _ = scan(root, load_allowlist(root))
        _expect([t for _, _, t in missing] == ["TingFi/Services/Ghost.swift"],
                f"排除形态未误报（missing={[t for _, _, t in missing]}）", failures)

        # 5) 带行号的引用自然跳过（扩展名不匹配）
        (root / "docs" / "lineno.md").write_text(
            "旧写法：`TingFi/Services/Ghost.swift:588`。\n", encoding="utf-8"
        )
        _, _, missing, _ = scan(root, load_allowlist(root))
        _expect([t for _, _, t in missing] == ["TingFi/Services/Ghost.swift"],
                "带行号 token 自然跳过", failures)
    finally:
        shutil.rmtree(base, ignore_errors=True)

    if failures:
        print(f"❌ selftest 失败 {len(failures)} 项")
        return 1
    print("✅ selftest 全过（存在通过 / 缺失变红 / allowlist 放行 / 排除形态不误报 / 行号跳过）")
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="检查文档里的仓库路径引用是否存在")
    parser.add_argument("--selftest", action="store_true", help="用 /tmp 合成仓库自证判据")
    args = parser.parse_args()
    sys.exit(selftest() if args.selftest else main())
