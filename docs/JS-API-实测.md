# JS API 实测：23 站静态扫（2026-12-22）

> 数据来源：`tools/site_probe.ps1` 已存下的 HTML 存档（16 份，每站取最新一份）。

> 口径：只在**内联 `<script>` 正文**里数（HTML 属性里的 onclick 不计），正则粗匹配，
> 用途是**排优先级**，不是精确计数。


## 1　每站命中

| 站点 | KB | `<script>` 数 | 外链 | 内联 KB | 缺失 API 命中 | 框架特征 |
|---|---:|---:|---:|---:|---|---|
| 360百科 | 42 | 32 | 17 | 12 | — | jQuery |
| 36氪 | 24 | 3 | 0 | 21 | `setInterval` | — |
| Bing | 215 | 23 | 4 | 109 | `XMLHttpRequest`, `localStorage` | React |
| CNN | 7078 | 12 | 0 | 2798 | `fetch`, `XMLHttpRequest`, `localStorage`, `sessionStorage`, `pushState`, `IntersectionObserver`, `setInterval` | React, jQuery, webpack |
| DeepSeek对话 | 8 | 4 | 2 | 4 | `localStorage` | — |
| GitHub | 325 | 13 | 6 | 90 | — | React |
| Notion | 306 | 54 | 47 | 15 | — | React, Next.js |
| 必应中国 | 216 | 22 | 4 | 109 | `XMLHttpRequest`, `localStorage` | React |
| 搜狗百科 | 0 | 1 | 0 | 0 | — | — |
| 新浪新闻 | 315 | 144 | 43 | 95 | `setInterval` | jQuery |
| 澎湃新闻 | 54 | 30 | 25 | 32 | — | React, Next.js, webpack |
| 界面新闻 | 134 | 30 | 15 | 7 | — | jQuery |
| 百度百科 | 4 | 6 | 2 | 3 | — | — |
| 网易新闻 | 272 | 41 | 21 | 54 | — | — |
| 腾讯新闻 | 30 | 19 | 8 | 27 | `localStorage`, `IntersectionObserver` | React |
| 财新网 | 87 | 48 | 16 | 15 | `XMLHttpRequest` | jQuery |

## 2　按 API 汇总（这个排序才是优先级依据）

### 2.1　我们缺的（缺了可能直接抛错中断）

| API | 出现站数 | 总次数 | 我们的状态 |
|---|---:|---:|---|
| `fetch` | 1 | 14 | **不存在**（只有 iframe 内部钩子） |
| `XMLHttpRequest` | 4 | 7 | **不存在** |
| `localStorage` | 5 | 92 | **不存在** |
| `sessionStorage` | 1 | 84 | **不存在** |
| `pushState` | 1 | 3 | **不存在** |
| `IntersectionObserver` | 2 | 26 | **不存在** |
| `setInterval` | 3 | 12 | **不存在** |
| `customElements` | 0 | 0 | **不存在** |

### 2.2　我们已经有的

| API | 出现站数 | 总次数 | 备注 |
|---|---:|---:|---|
| `setTimeout` | 12 | 110 | **假实现**：微任务立即跑，延时被忽略 |
| `addEventListener` | 7 | 596 | 有 |
| `innerHTML` | 7 | 91 | 有 |
| `document.write` | 1 | 1 | 需确认实现 |
| `MutationObserver` | 1 | 4 | 有 |
| `DOMParser` | 1 | 1 | 有 |
| `querySelector` | 4 | 1272 | 有 |
| `rAF` | 3 | 21 | **假实现**：微任务立即跑 |
