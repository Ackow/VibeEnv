#!/usr/bin/env python3
"""将《团团笔记_学员提示词与验收单.md》渲染为清爽极简的单页 HTML，提示词用代码框展示并支持一键复制。"""
import html
import pathlib
import re
import sys


def render_inline(text: str) -> str:
    code_tokens: list[str] = []

    def stash_code(m: re.Match) -> str:
        code_tokens.append(f"<code>{html.escape(m.group(1))}</code>")
        return f"\x00CODE{len(code_tokens) - 1}\x00"

    escaped = re.sub(r"`([^`]+)`", stash_code, text)
    link_tokens: list[str] = []

    def stash_link(m: re.Match) -> str:
        u = m.group(1)
        link_tokens.append(f'<a href="{html.escape(u)}" target="_blank" rel="noopener">{html.escape(u)}</a>')
        return f"\x00LINK{len(link_tokens) - 1}\x00"

    escaped = re.sub(r"<(https?://[^>]+)>", stash_link, escaped)
    escaped = html.escape(escaped)
    escaped = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", escaped)
    escaped = re.sub(r"\*([^*]+)\*", r"<em>\1</em>", escaped)

    for idx, tok in enumerate(link_tokens):
        escaped = escaped.replace(f"\x00LINK{idx}\x00", tok)
    for idx, tok in enumerate(code_tokens):
        escaped = escaped.replace(f"\x00CODE{idx}\x00", tok)
    return escaped


def md_to_html(md_text: str) -> str:
    lines = md_text.splitlines()
    out: list[str] = []
    i = 0
    n = len(lines)
    box_idx = 0

    while i < n:
        stripped = lines[i].strip()
        if not stripped:
            i += 1
            continue

        if stripped == "---":
            out.append("<hr />")
            i += 1
            continue

        if stripped.startswith("# "):
            out.append(f"<h1>{render_inline(stripped[2:].strip())}</h1>")
            i += 1
            continue
        if stripped.startswith("## "):
            out.append(f"<h2>{render_inline(stripped[3:].strip())}</h2>")
            i += 1
            continue
        if stripped.startswith("### "):
            out.append(f"<h3>{render_inline(stripped[4:].strip())}</h3>")
            i += 1
            continue

        # 围栏代码块 ```
        if stripped.startswith("```"):
            i += 1
            code_lines: list[str] = []
            while i < n and not lines[i].strip().startswith("```"):
                code_lines.append(lines[i])
                i += 1
            if i < n:
                i += 1
            raw_code = "\n".join(code_lines)
            box_idx += 1
            out.append(render_code_box(raw_code, box_idx))
            continue

        # 提示词引用块（> 开头）：直接用干净的代码框框起来，右上角附一键复制
        if stripped.startswith(">"):
            quote_lines: list[str] = []
            while i < n and lines[i].strip().startswith(">"):
                q = lines[i].strip()[1:]
                if q.startswith(" "):
                    q = q[1:]
                quote_lines.append(q)
                i += 1
            raw_prompt = "\n".join(quote_lines).strip()
            box_idx += 1
            out.append(render_code_box(raw_prompt, box_idx))
            continue

        # 表格
        if stripped.startswith("|") and i + 1 < n and re.match(r"^\|[\s:\-|]+\|$", lines[i + 1].strip()):
            headers = [c.strip() for c in stripped.strip("|").split("|")]
            i += 2
            rows: list[list[str]] = []
            while i < n and lines[i].strip().startswith("|"):
                rows.append([c.strip() for c in lines[i].strip().strip("|").split("|")])
                i += 1
            thead = "".join(f"<th>{render_inline(c)}</th>" for c in headers)
            tbody = "".join("<tr>" + "".join(f"<td>{render_inline(c)}</td>" for c in r) + "</tr>" for r in rows)
            out.append(f"<table><thead><tr>{thead}</tr></thead><tbody>{tbody}</tbody></table>")
            continue

        # 无序列表 / 勾选列表（保留最朴素的 Markdown 展示）
        if stripped.startswith("- "):
            items: list[str] = []
            while i < n and (lines[i].strip().startswith("- ") or lines[i].startswith("  ")):
                cur = lines[i].strip()
                if cur.startswith("- [ ] ") or cur.startswith("- [x] "):
                    checked = " checked" if cur.startswith("- [x] ") else ""
                    txt = cur[6:].strip()
                    items.append(f'<li class="task"><label><input type="checkbox"{checked} /> {render_inline(txt)}</label></li>')
                elif cur.startswith("- "):
                    item_text = cur[2:].strip()
                    sub_lines: list[str] = []
                    while i + 1 < n and lines[i + 1].startswith("  ") and not lines[i + 1].strip().startswith("- "):
                        i += 1
                        sub_lines.append(lines[i].strip())
                    if sub_lines:
                        raw_cmd = "\n".join(c.strip("`") for c in sub_lines)
                        box_idx += 1
                        items.append(f"<li>{render_inline(item_text)}{render_code_box(raw_cmd, box_idx)}</li>")
                    else:
                        items.append(f"<li>{render_inline(item_text)}</li>")
                i += 1
            out.append(f"<ul>{''.join(items)}</ul>")
            continue

        # 普通段落
        para = [stripped]
        i += 1
        while i < n and lines[i].strip() and not lines[i].strip().startswith(("#", ">", "- ", "|", "---", "```")):
            para.append(lines[i].strip())
            i += 1
        out.append(f"<p>{render_inline(' '.join(para))}</p>")

    return "\n".join(out)


def render_code_box(text: str, idx: int) -> str:
    bid = f"box-{idx}"
    return (
        f'<div class="code-box">'
        f'<button class="copy-btn" data-target="{bid}" onclick="copyBox(this)">复制</button>'
        f'<pre><code id="{bid}">{html.escape(text)}</code></pre>'
        f'</div>'
    )


TEMPLATE = """<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>团团笔记 · 提示词练习单</title>
<style>
  * { box-sizing: border-box; }
  body {
    margin: 0;
    padding: 32px 20px 64px;
    background: #ffffff;
    color: #1f2328;
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif;
    font-size: 15px;
    line-height: 1.75;
  }
  main {
    max-width: 820px;
    margin: 0 auto;
  }
  h1 {
    font-size: 26px;
    margin: 0 0 16px;
    padding-bottom: 10px;
    border-bottom: 1px solid #d8dee4;
  }
  h2 {
    font-size: 20px;
    margin: 30px 0 12px;
    padding-bottom: 6px;
    border-bottom: 1px solid #eaeef2;
  }
  h3 {
    font-size: 16.5px;
    margin: 22px 0 8px;
  }
  p { margin: 10px 0; }
  hr {
    border: 0;
    border-top: 1px solid #d8dee4;
    margin: 24px 0;
  }
  a { color: #0969da; text-decoration: none; }
  a:hover { text-decoration: underline; }
  code {
    font-family: ui-monospace, SFMono-Regular, "SF Mono", Consolas, monospace;
    font-size: 0.9em;
    background: #f3f4f6;
    padding: 2px 5px;
    border-radius: 4px;
  }
  .code-box {
    position: relative;
    margin: 12px 0;
    background: #f6f8fa;
    border: 1px solid #d0d7de;
    border-radius: 8px;
  }
  .code-box pre {
    margin: 0;
    padding: 14px 68px 14px 16px;
    white-space: pre-wrap;
    word-break: break-word;
    font-family: ui-monospace, SFMono-Regular, "SF Mono", Consolas, "PingFang SC", "Microsoft YaHei", monospace;
    font-size: 14px;
    line-height: 1.65;
    color: #1f2328;
  }
  .code-box pre code {
    background: transparent;
    padding: 0;
    font-size: inherit;
    font-family: inherit;
  }
  .copy-btn {
    position: absolute;
    top: 10px;
    right: 10px;
    border: 1px solid #d0d7de;
    background: #ffffff;
    color: #24292f;
    font-size: 12.5px;
    padding: 4px 10px;
    border-radius: 6px;
    cursor: pointer;
  }
  .copy-btn:hover { background: #eef1f5; }
  .copy-btn.copied {
    border-color: #1a7f37;
    color: #1a7f37;
    background: #dafbe1;
  }
  ul { padding-left: 22px; margin: 10px 0; }
  li { margin: 6px 0; }
  li.task { list-style: none; margin-left: -20px; }
  li.task input { margin-right: 6px; }
  table {
    width: 100%;
    border-collapse: collapse;
    margin: 14px 0;
    font-size: 14px;
  }
  th, td {
    border: 1px solid #d0d7de;
    padding: 8px 12px;
    text-align: left;
  }
  th { background: #f6f8fa; }
</style>
</head>
<body>
<main>
__CONTENT__
</main>
<script>
function copyBox(btn) {
  const el = document.getElementById(btn.dataset.target);
  if (!el) return;
  const text = el.textContent;
  const ok = () => {
    btn.textContent = "已复制";
    btn.classList.add("copied");
    setTimeout(() => { btn.textContent = "复制"; btn.classList.remove("copied"); }, 1400);
  };
  if (navigator.clipboard && navigator.clipboard.writeText) {
    navigator.clipboard.writeText(text).then(ok).catch(() => fallback(text, ok));
  } else {
    fallback(text, ok);
  }
}
function fallback(text, cb) {
  const ta = document.createElement("textarea");
  ta.value = text;
  ta.style.position = "fixed";
  ta.style.opacity = "0";
  document.body.appendChild(ta);
  ta.select();
  try { document.execCommand("copy"); } catch (e) {}
  document.body.removeChild(ta);
  cb();
}
</script>
</body>
</html>
"""


def main():
    if len(sys.argv) != 3:
        raise SystemExit("Usage: build-prompt-sheet.py <input.md> <output.html>")
    src = pathlib.Path(sys.argv[1])
    dst = pathlib.Path(sys.argv[2])
    body_html = md_to_html(src.read_text(encoding="utf-8"))
    dst.write_text(TEMPLATE.replace("__CONTENT__", body_html), encoding="utf-8")
    print(f"OK generated minimal prompt sheet -> {dst} ({dst.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
