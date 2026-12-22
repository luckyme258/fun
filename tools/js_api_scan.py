# SPDX-License-Identifier: GPL-3.0-or-later
# -*- coding: utf-8 -*-
"""T20 静态扫：统计真实站点 HTML 里前端 API 的使用率。

用途：给「JS 策略优先级」提供实测依据，替代拍脑袋排序。
不做网络请求——直接读 site_probe.ps1 已存下的 HTML 存档。

用法：
    python -X utf8 tools/js_api_scan.py [存档目录] [输出md]
默认存档目录 %TEMP%\\sites，默认输出 docs/JS-API-实测.md
"""
import io
import os
import re
import sys
import glob
import collections

# 我们这边**没有实现**（或只是假实现）的 API —— 用来判断"这个站会不会直接抛错中断"
MISSING = {
    'fetch': r'\bfetch\s*\(',
    'XMLHttpRequest': r'\bXMLHttpRequest\b',
    'localStorage': r'\blocalStorage\b',
    'sessionStorage': r'\bsessionStorage\b',
    'pushState': r'\bpushState\s*\(',
    'IntersectionObserver': r'\bIntersectionObserver\b',
    'setInterval': r'\bsetInterval\s*\(',
    'customElements': r'\bcustomElements\b',
}
# 我们有，但需要看用得有多普遍
HAVE = {
    'setTimeout': r'\bsetTimeout\s*\(',
    'addEventListener': r'\baddEventListener\s*\(',
    'innerHTML': r'\.innerHTML\b',
    'document.write': r'document\.write\s*\(',
    'MutationObserver': r'\bMutationObserver\b',
    'DOMParser': r'\bDOMParser\b',
    'querySelector': r'\bquerySelector(All)?\s*\(',
    'rAF': r'\brequestAnimationFrame\s*\(',
}
# 框架特征：命中说明"这页的 DOM 主要靠 JS 生成"，静态 HTML 里没内容
FRAME = {
    'React': r'react|_reactRoot|__NEXT_DATA__|data-reactroot',
    'Vue': r'vue(\.min)?\.js|__vue|data-v-',
    'jQuery': r'jquery',
    'Next.js': r'__NEXT_DATA__|_next/static',
    'Nuxt': r'__NUXT__',
    'webpack': r'webpack',
}


def latest_per_site(files):
    """同一站点可能有多份存档，只取最新那份（site_probe 每轮都会重抓）。"""
    best = {}
    for f in files:
        base = os.path.basename(f)
        base = re.sub(r'^\d+_', '', base)
        base = re.sub(r'\.html$', '', base)
        if base == 't':          # 旧的手工测试文件
            continue
        if base not in best or os.path.getmtime(f) > os.path.getmtime(best[base]):
            best[base] = f
    return best


def scan(path):
    raw = io.open(path, 'r', encoding='utf-8', errors='replace').read()
    # 只在内联 <script> 正文里数 API：HTML 属性里的 onclick 之类混进来会虚高
    inline = '\n'.join(m.group(2) or '' for m in
                       re.finditer(r'<script([^>]*)>(.*?)</script>', raw, re.S | re.I))
    srcs = re.findall(r'<script[^>]+src\s*=', raw, re.I)
    r = {
        'bytes': len(raw),
        'scripts': len(re.findall(r'<script', raw, re.I)),
        'ext': len(srcs),
        'inline_kb': len(inline) // 1024,
        'inline': inline,
        'raw': raw,
    }
    return r


def main():
    d = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.environ.get('TEMP', '.'), 'sites')
    out = sys.argv[2] if len(sys.argv) > 2 else r'docs\JS-API-实测.md'
    files = glob.glob(os.path.join(d, '*.html'))
    if not files:
        print('没有找到 html：', d)
        return 1
    sites = latest_per_site(files)

    rows = []
    for name in sorted(sites):
        r = scan(sites[name])
        rec = {'site': name, 'KB': r['bytes'] // 1024, 'script': r['scripts'],
               'ext': r['ext'], 'inline_kb': r['inline_kb']}
        miss_hits = []
        for k, pat in MISSING.items():
            n = len(re.findall(pat, r['inline'], re.I))
            rec['m_' + k] = n
            if n:
                miss_hits.append(k)
        for k, pat in HAVE.items():
            rec['h_' + k] = len(re.findall(pat, r['inline'], re.I))
        frames = [k for k, pat in FRAME.items()
                  if re.search(pat, r['raw'], re.I)]
        rec['frames'] = frames
        rec['miss'] = miss_hits
        rows.append(rec)

    # ---- 控制台表 ----
    print('%-14s %5s %4s %4s %5s | %s' % ('站点', 'KB', 'scr', 'ext', '行KB', '缺失 API 命中'))
    print('-' * 100)
    for rec in rows:
        print('%-14s %5d %4d %4d %5d | %s' % (
            rec['site'][:14], rec['KB'], rec['script'], rec['ext'], rec['inline_kb'],
            ','.join(rec['miss']) or '—'))

    # ---- 汇总：每个 API 出现在几个站 ----
    print('\n=== 缺失类：出现在几个站（共 %d 站）===' % len(rows))
    for k in MISSING:
        n = sum(1 for rec in rows if rec['m_' + k])
        tot = sum(rec['m_' + k] for rec in rows)
        print('%-22s %2d 站   共 %5d 次' % (k, n, tot))
    print('\n=== 已有类：出现在几个站 ===')
    for k in HAVE:
        n = sum(1 for rec in rows if rec['h_' + k])
        tot = sum(rec['h_' + k] for rec in rows)
        print('%-22s %2d 站   共 %5d 次' % (k, n, tot))

    # ---- 写 md ----
    L = []
    L.append('# JS API 实测：23 站静态扫（2026-12-22）\n')
    L.append('> 数据来源：`tools/site_probe.ps1` 已存下的 HTML 存档（%s 份，每站取最新一份）。\n' % len(rows))
    L.append('> 口径：只在**内联 `<script>` 正文**里数（HTML 属性里的 onclick 不计），正则粗匹配，')
    L.append('> 用途是**排优先级**，不是精确计数。\n')
    L.append('\n## 1　每站命中\n')
    L.append('| 站点 | KB | `<script>` 数 | 外链 | 内联 KB | 缺失 API 命中 | 框架特征 |')
    L.append('|---|---:|---:|---:|---:|---|---|')
    for rec in rows:
        L.append('| %s | %d | %d | %d | %d | %s | %s |' % (
            rec['site'], rec['KB'], rec['script'], rec['ext'], rec['inline_kb'],
            ', '.join('`%s`' % m for m in rec['miss']) or '—',
            ', '.join(rec['frames']) or '—'))
    L.append('\n## 2　按 API 汇总（这个排序才是优先级依据）\n')
    L.append('### 2.1　我们缺的（缺了可能直接抛错中断）\n')
    L.append('| API | 出现站数 | 总次数 | 我们的状态 |')
    L.append('|---|---:|---:|---|')
    state = {
        'fetch': '**不存在**（只有 iframe 内部钩子）',
        'XMLHttpRequest': '**不存在**',
        'localStorage': '**不存在**',
        'sessionStorage': '**不存在**',
        'pushState': '**不存在**',
        'IntersectionObserver': '**不存在**',
        'setInterval': '**不存在**',
        'customElements': '**不存在**',
    }
    for k in MISSING:
        n = sum(1 for rec in rows if rec['m_' + k])
        tot = sum(rec['m_' + k] for rec in rows)
        L.append('| `%s` | %d | %d | %s |' % (k, n, tot, state[k]))
    L.append('\n### 2.2　我们已经有的\n')
    L.append('| API | 出现站数 | 总次数 | 备注 |')
    L.append('|---|---:|---:|---|')
    note = {
        'setTimeout': '**假实现**：微任务立即跑，延时被忽略',
        'addEventListener': '有',
        'innerHTML': '有',
        'document.write': '需确认实现',
        'MutationObserver': '有',
        'DOMParser': '有',
        'querySelector': '有',
        'rAF': '**假实现**：微任务立即跑',
    }
    for k in HAVE:
        n = sum(1 for rec in rows if rec['h_' + k])
        tot = sum(rec['h_' + k] for rec in rows)
        L.append('| `%s` | %d | %d | %s |' % (k, n, tot, note[k]))
    io.open(out, 'w', encoding='utf-8', newline='\n').write('\n'.join(L) + '\n')
    print('\n写出：', out)
    return 0


if __name__ == '__main__':
    sys.exit(main())
