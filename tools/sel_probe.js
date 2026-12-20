// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// 选择器探针：不编译、不起窗口，直接用 node 跑 prelude 里的选择器解析器。
//
// 做法：把 src/js/bridge.zig 里那段 Zig 多行字符串（每行以 `\\` 开头）原样剥出来当 JS，
// 再从里面切出 cssUnescape / cssIdent / parseCompound / parseSelectorList 四个纯函数，
// 然后拿 WPT 自己的 selectors.js 两份清单对打：
//   ① invalidSelectors 必须抛 SyntaxError（否则 querySelector 少报错 = 真实站点会误放行）
//   ② validSelectors 不许抛（否则是把合法选择器判死 = 样式与查询直接失效）
//
// 用法：
//   node tools/sel_probe.js [selectors.js 路径] [bridge.zig 路径]
// 默认：
//   selectors.js = C:\Windows\TEMP\wpt\wpt\dom\nodes\selectors.js
//   bridge.zig   = 相对本脚本 ../src/js/bridge.zig
//
// 为什么值得单列一个工具：这套判据在编译前就能跑完（1 秒），比"改一处 → zig build 两分钟 → 看 WPT"
// 快两个数量级；2026-12-20 用它一轮揪出 32 条误抛（空白字符、[lang|="en"]、:nth-last-*、伪元素、|*）。

const fs = require('fs');
const path = require('path');

const selPath = process.argv[2] || 'C:\\Windows\\TEMP\\wpt\\wpt\\dom\\nodes\\selectors.js';
const zigPath = process.argv[3] || path.join(__dirname, '..', 'src', 'js', 'bridge.zig');

// ---- 1) 从 Zig 源码里剥出 prelude ----
const zig = fs.readFileSync(zigPath, 'utf8').split(/\r?\n/);
const jsLines = [];
for (const line of zig) {
  const m = /^\s*\\\\(.*)$/.exec(line);
  if (m) jsLines.push(m[1].replace(/^\s?/, ''));   // `\\` 后面通常跟两个空格缩进，去掉一个
}
const prelude = jsLines.join('\n');
if (!/function parseSelectorList/.test(prelude)) {
  console.error('剥出来的 prelude 里没有 parseSelectorList，检查 bridge.zig 的字符串前缀是否还是 \\\\');
  process.exit(2);
}

function slice(startMark, endMark) {
  const a = prelude.indexOf(startMark);
  if (a < 0) throw new Error('找不到起点: ' + startMark);
  const b = prelude.indexOf(endMark, a);
  if (b < 0) throw new Error('找不到终点: ' + endMark);
  return prelude.slice(a, b);
}

// 切片起点要包住 cssUnescape 依赖的两个辅助函数（__cpToStr / __skipEscTerm），
// 它们放在 cssUnescape 之前，只切到 cssUnescape 会 ReferenceError。
const code = slice('function __cpToStr(cp){', 'function matchCompound(');

// 解析器只依赖 domError / DOMException 两个外部符号；探针里给个最小替身，
// name 直接保留调用方写的名字（真实现会把它规范化成 SyntaxError，这一层探针不关心）。
class DOMException extends Error {
  constructor(msg, name) { super(msg); this.name = name || 'Error'; this.code = 0; }
}
const sandbox = 'function domError(msg, name){ throw new DOMException(msg, name); }\n' + code;
const api = new Function('DOMException', sandbox + '; return { parseSelectorList: parseSelectorList };')(DOMException);

// ---- 2) 载入 WPT 的选择器清单 ----
const selSrc = fs.readFileSync(selPath, 'utf8');
const sel = new Function(selSrc + '; return { invalidSelectors: invalidSelectors, validSelectors: validSelectors };')();

const noThrow = [], wrongThrow = [];
for (const s of sel.invalidSelectors) {
  let threw = false;
  try { api.parseSelectorList(s.selector); } catch (e) { threw = true; }
  if (!threw) noThrow.push(s);
}
for (const s of sel.validSelectors) {
  const flags = s.flags === undefined ? 0x01 : s.flags;
  if (!(flags & 0x01)) continue;                    // 只要 querySelector(All) 用的那些
  try { api.parseSelectorList(s.selector); } catch (e) { wrongThrow.push({ name: s.name, selector: s.selector, err: e.name + ': ' + e.message }); }
}

console.log('invalid 总数=' + sel.invalidSelectors.length + '  该抛没抛=' + noThrow.length);
console.log('valid 总数=' + sel.validSelectors.length + '  不该抛却抛=' + wrongThrow.length);
if (noThrow.length) {
  console.log('\n--- 该抛没抛 ---');
  for (const s of noThrow) console.log('  [' + s.name + '] ' + JSON.stringify(s.selector));
}
if (wrongThrow.length) {
  console.log('\n--- 不该抛却抛 ---');
  for (const s of wrongThrow) console.log('  [' + s.name + '] ' + JSON.stringify(s.selector) + '  -> ' + s.err);
}
process.exit(noThrow.length + wrongThrow.length ? 1 : 0);
