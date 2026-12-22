// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// JS 世界与 C++ 树之间的桥（T7-E A/B 级）
//
// 两条路，代价完全不同，别混：
//   - 结构变化（appendChild / textContent 整体替换）：序列化成 HTML 片段，走
//     fun_node_append_child_html / fun_node_set_html，内部 gumbo 解析 + rebuild_render_tree，
//     一次约 6ms 固定税。litehtml 的 rebuild_render_tree 是 private，公开路径只有这一条。
//   - 属性/样式变化（setAttribute / style / className / classList）：直连 fun_node_set_attr，
//     不解析 HTML、不重建渲染树，只作废布局缓存。
//
// appendChild 会返回新节点的真指针（追加后取父节点最后一个子元素），
// 所以挂上去之后再改样式是直连的，不必整段重写。
//
// 已知边界（B 级不处理）：只有被 append 的那一个节点拿到指针，它的后代暂时是 0，
// 后代的样式改动落不下去。要么后面补 __zf_find_child，要么等 create_element 进 ABI。

const std = @import("std");
const c = @import("quickjs_c");
const zf = @import("fun_canvas");

var g_doc: ?*anyopaque = null;
// ---- T7-W-C：iframe 帧源（宿主提供 src 内容）----
// 跨边界不做分配：内容写进 bridge 自己的复用缓冲，宿主只往里 append、不负责释放。
pub const FrameLoaderFn = *const fn (ctx: ?*anyopaque, url: []const u8, out: *std.ArrayListUnmanaged(u8), alloc: std.mem.Allocator) bool;
var g_frame_loader: ?FrameLoaderFn = null;
var g_frame_loader_ctx: ?*anyopaque = null;
var g_frame_buf: std.ArrayListUnmanaged(u8) = .empty;

/// 接上/摘下 iframe 内容源。f=null 表示不加载（真浏览器走 frames.zig 的上屏路径，不受影响）。
pub fn setFrameLoader(ctx: ?*anyopaque, f: ?FrameLoaderFn) void {
    g_frame_loader_ctx = ctx;
    g_frame_loader = f;
}

pub const Prelude =
    \\(function(){
    \\  var g = globalThis;
    \\  if (!g.__logs) g.__logs = [];
    \\  if (!g.__byPtr) g.__byPtr = {};   // element* -> JS 节点，命中测试反查用
    \\  // 维护性计数（只增不减，探针读它出证据）
    \\  if (!g.__stats) g.__stats = { replace: 0, replaced: 0, maxNodes: 0, maxTag: '', syncUp: 0 };
    \\  // T7-W-SLOW：querySelectorAll 的调用数/耗时/扫描节点/匹配尝试数。默认关（g.__selprof=1 才计数），
    \\  // 因为这是热路径上的两次分支，不能白付给产品。
    \\  if (!g.__sel) g.__sel = { on: (g.__selprof ? 1 : 0), c: 0, t: 0, n: 0, m: 0, p: 0, pt: 0, q: 0, qt: 0, sn: 0, pc: {}, tt: 0, at: 0, ain: 0, ak: 0, qe: 0, dp: 0 };
    \\  function esc(s){
    \\    return String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');
    \\  }
    \\  // DOMException：WPT 的 assert_throws_dom 只认 name/code，别的都算失败。
    \\  var DOM_CODES = {
    \\    INDEX_SIZE_ERR: 1, DOMSTRING_SIZE_ERR: 2, HIERARCHY_REQUEST_ERR: 3, WRONG_DOCUMENT_ERR: 4,
    \\    INVALID_CHARACTER_ERR: 5, NO_DATA_ALLOWED_ERR: 6, NO_MODIFICATION_ALLOWED_ERR: 7,
    \\    NOT_FOUND_ERR: 8, NOT_SUPPORTED_ERR: 9, INUSE_ATTRIBUTE_ERR: 10, INVALID_STATE_ERR: 11,
    \\    SYNTAX_ERR: 12, INVALID_MODIFICATION_ERR: 13, NAMESPACE_ERR: 14, INVALID_ACCESS_ERR: 15,
    \\    VALIDATION_ERR: 16, TYPE_MISMATCH_ERR: 17, SECURITY_ERR: 18, NETWORK_ERR: 19,
    \\    ABORT_ERR: 20, URL_MISMATCH_ERR: 21, QUOTA_EXCEEDED_ERR: 22, TIMEOUT_ERR: 23,
    \\    INVALID_NODE_TYPE_ERR: 24, DATA_CLONE_ERR: 25
    \\  };
    \\  // 旧式常量名 -> 标准 name。规范里 e.name 必须是 'HierarchyRequestError' 这种驼峰形式，
    \\  // 把 'HIERARCHY_REQUEST_ERR' 直接塞进 name 会让 assert_throws_dom 全判失败
    \\  // （实测 44 条 "threw HIERARCHY_REQUEST_ERR/3, expected DOMException"）。
    \\  var DOM_NAMES = {
    \\    INDEX_SIZE_ERR: 'IndexSizeError', DOMSTRING_SIZE_ERR: 'DOMStringSizeError',
    \\    HIERARCHY_REQUEST_ERR: 'HierarchyRequestError', WRONG_DOCUMENT_ERR: 'WrongDocumentError',
    \\    INVALID_CHARACTER_ERR: 'InvalidCharacterError', NO_DATA_ALLOWED_ERR: 'NoDataAllowedError',
    \\    NO_MODIFICATION_ALLOWED_ERR: 'NoModificationAllowedError', NOT_FOUND_ERR: 'NotFoundError',
    \\    NOT_SUPPORTED_ERR: 'NotSupportedError', INUSE_ATTRIBUTE_ERR: 'InUseAttributeError',
    \\    INVALID_STATE_ERR: 'InvalidStateError', SYNTAX_ERR: 'SyntaxError',
    \\    INVALID_MODIFICATION_ERR: 'InvalidModificationError', NAMESPACE_ERR: 'NamespaceError',
    \\    INVALID_ACCESS_ERR: 'InvalidAccessError', VALIDATION_ERR: 'ValidationError',
    \\    TYPE_MISMATCH_ERR: 'TypeMismatchError', SECURITY_ERR: 'SecurityError',
    \\    NETWORK_ERR: 'NetworkError', ABORT_ERR: 'AbortError',
    \\    URL_MISMATCH_ERR: 'URLMismatchError', QUOTA_EXCEEDED_ERR: 'QuotaExceededError',
    \\    TIMEOUT_ERR: 'TimeoutError', INVALID_NODE_TYPE_ERR: 'InvalidNodeTypeError',
    \\    DATA_CLONE_ERR: 'DataCloneError'
    \\  };
    \\  function DOMException(message, name){
    \\    this.message = message === undefined ? '' : String(message);
    \\    var raw = name === undefined ? 'Error' : String(name);
    \\    this.code = DOM_CODES[raw] || 0;
    \\    this.name = DOM_NAMES[raw] || raw;
    \\    // 调用方直接写规范名时把 code 也补上
    \\    if (this.code === 0) {
    \\      for (var k in DOM_NAMES) if (DOM_NAMES[k] === raw) { this.code = DOM_CODES[k]; break; }
    \\    }
    \\  }
    \\  DOMException.prototype = Object.create(Error.prototype);
    \\  DOMException.prototype.constructor = DOMException;
    \\  g.DOMException = DOMException;
    \\  function domError(msg, name){ throw new DOMException(msg, name); }
    \\  // nodeType: 1 元素 / 3 文本 / 8 注释 / 11 片段
    \\  function Node(tag, isText, text, kind){
    \\    var t = kind || (isText ? 3 : 1);
    \\    this.nodeType = t;
    \\    // Q14：tagName 改成按「命名空间 + 文档是否 HTML」现算的 getter，这里只留原始名
    \\    this._tn = String(tag);
    \\    if (t === 3) this._tn = '#text';
    \\    else if (t === 8) this._tn = '#comment';
    \\    else if (t === 11) this._tn = '#document-fragment';
    \\    this.nodeName = this._tn;
    \\    this.children = [];
    \\    this.parentNode = null;
    \\    // 文本 / CDATA / ProcessingInstruction / Comment 都带数据（PI 的 data 就是 _text）
    \\    this._text = (t === 3 || t === 4 || t === 7 || t === 8) ? String(text === undefined ? '' : text) : '';
    \\    this._attrs = {};
    \\    this._styleStore = {};
    \\    this._styleProxy = null;
    \\    this._doc = null;
    \\    this.__p = 0;
    \\    // WPT 跑测模式下把自己挂的成员名登记出去：判「缺 API」时这些算已知，
    \\    // 否则 parentNode / children 这类实例自有属性会被误记成「实现里没有」。
    \\    if (g.__noteOwn) g.__noteOwn(this);
    \\  }
    \\  Node.prototype.__cssName = function(k){
    \\    return String(k).replace(/[A-Z]/g, function(ch){ return '-' + ch.toLowerCase(); });
    \\  };
    \\  Node.prototype.__flushStyle = function(){
    \\    var s = '';
    \\    for (var k in this._styleStore) s += this.__cssName(k) + ':' + this._styleStore[k] + ';';
    \\    this._attrs['style'] = s;
    \\    if (this.__p) __zf_setattr(this.__p, 'style', s); else this.__syncUp();
    \\  };
    \\  // style 属性 -> 声明表（键是 camelCase，值原样）。每次取 .style 都重解析一遍：
    \\  // 属性可能被 setAttribute / 解析器改过，不重解析就会出现「属性里有 color: green，
    \\  // style.color 却是 undefined」——namespaced-attribute-mutations 的 16 条就卡在这。
    \\  function __cssKey(k){ return String(k).replace(/-([a-zA-Z])/g, function(m, c){ return c.toUpperCase(); }); }
    \\  function __cssParseInto(store, text){
    \\    for (var k in store) delete store[k];
    \\    var sp = String(text === undefined || text === null ? '' : text).split(';');
    \\    for (var i = 0; i < sp.length; i++) {
    \\      var p = sp[i], c = p.indexOf(':');
    \\      if (c < 0) continue;
    \\      var n = p.slice(0, c).replace(/^\s+|\s+$/g, '');
    \\      var v = p.slice(c + 1).replace(/^\s+|\s+$/g, '');
    \\      if (n === '') continue;
    \\      store[__cssKey(n)] = v;
    \\    }
    \\  }
    \\  Node.prototype.__serialize = function(){
    \\    if (this.nodeType === 3) return esc(this._text);
    \\    if (this.nodeType === 8) return '<!--' + this._text + '-->';
    \\    if (this.nodeType === 4) return '<![CDATA[' + this._text + ']]>';
    \\    if (this.nodeType === 7) return '<?' + this.target + ' ' + this._text + '?>';
    \\    if (this.nodeType === 10) return '<!DOCTYPE ' + (this.name || 'html') + '>';
    \\    if (this.nodeType === 9) {
    \\      var ds = '';
    \\      if (this.doctype) ds += this.doctype.__serialize();
    \\      for (var di = 0; di < this.children.length; di++) ds += this.children[di].__serialize();
    \\      return ds;
    \\    }
    \\    if (this.nodeType === 11) {
    \\      var f = '';
    \\      for (var j = 0; j < this.children.length; j++) f += this.children[j].__serialize();
    \\      return f;
    \\    }
    \\    var name = this.tagName.toLowerCase();
    \\    var s = '<' + name;
    \\    for (var k in this._attrs) {
    \\      if (__isNSKey(k)) continue;   // 名字空间属性不参与 HTML 序列化
    \\      s += ' ' + k + '="' + esc(this._attrs[k]) + '"';
    \\    }
    \\    s += '>';
    \\    if (this._text) s += esc(this._text);
    \\    for (var i = 0; i < this.children.length; i++) s += this.children[i].__serialize();
    \\    return s + '</' + name + '>';
    \\  };
    \\  // 只能挂在元素/片段/文档下面（3 = HIERARCHY_REQUEST_ERR）
    \\  Node.prototype.__canHost = function(){
    \\    return this.nodeType === 1 || this.nodeType === 9 || this.nodeType === 11;
    \\  };
    \\  // ---- MutationObserver ----
    \\  // 为什么它排在 createEvent 之前做：站点脚本里 observe 用得比 createEvent 广
    \\  // （懒加载、折叠面板、虚拟列表都在读它），而它需要的是「真微任务投递」这条基础设施，
    \\  // 跑测器的 drainJobs 已经能把 QuickJS 的 job queue 排空，所以这里直接用 Promise.then
    \\  // 当微任务，不另造队列。
    \\  //
    \\  // 投递模型照规范：变更发生时同步入账（records 立刻可被 takeRecords 取走），
    \\  // 回调扔进微任务；同一轮里多个 observer、多条记录合并成一次回调。
    \\  g.__moSubs = [];
    \\  g.__moSched = false;
    \\  function moNormOpts(o){
    \\    o = o || {};
    \\    var r = {
    \\      childList: !!o.childList,
    \\      attributes: o.attributes === undefined ? false : !!o.attributes,
    \\      characterData: !!o.characterData,
    \\      subtree: !!o.subtree,
    \\      attributeOldValue: !!o.attributeOldValue,
    \\      characterDataOldValue: !!o.characterDataOldValue,
    \\      attributeFilter: null
    \\    };
    \\    // 规范：带 attributeOldValue / attributeFilter 就意味着开了 attributes
    \\    if (o.attributeOldValue) r.attributes = true;
    \\    if (o.characterDataOldValue) r.characterData = true;
    \\    if (o.attributeFilter) {
    \\      r.attributes = true;
    \\      r.attributeFilter = [];
    \\      for (var i = 0; i < o.attributeFilter.length; i++) r.attributeFilter.push(String(o.attributeFilter[i]));
    \\    }
    \\    if (!r.childList && !r.attributes && !r.characterData) {
    \\      throw new TypeError("One of 'childList', 'attributes' or 'characterData' must be true");
    \\    }
    \\    return r;
    \\  }
    \\  function moMatches(sub, target){
    \\    if (sub.target === target) return true;
    \\    if (!sub.opts.subtree) return false;
    \\    var p = target.parentNode;
    \\    while (p) { if (p === sub.target) return true; p = p.parentNode; }
    \\    return false;
    \\  }
    \\  // 片段（DocumentFragment）整段搬进树时，规范只排一条记录（addedNodes 是那批孩子），
    \\  // 我们是逐个 append 的，所以给内层调用套静音闸，外层只发一条合成记录。
    \\  g.__moNotify = function(target, kind, d){
    \\    if (g.__moMute) return;
    \\    var subs = g.__moSubs;
    \\    if (!subs.length) return;
    \\    for (var i = 0; i < subs.length; i++) {
    \\      var sub = subs[i], op = sub.opts;
    \\      if (kind === 'attributes') {
    \\        if (!op.attributes) continue;
    \\        if (op.attributeFilter && op.attributeFilter.indexOf(d.name) < 0) continue;
    \\      } else if (kind === 'characterData') {
    \\        if (!op.characterData) continue;
    \\      } else if (!op.childList) continue;
    \\      if (!moMatches(sub, target)) continue;
    \\      // attributes 记录要按规范报 localName + namespaceURI：调用点只传 key（可能是 qname），
    \\      // 这里就地查 __attrNodes 拿真名与命名空间，避免改六个写入出口。
    \\      var recName = kind === 'attributes' ? d.name : null;
    \\      var recNs = null;
    \\      if (kind === 'attributes') {
    \\        if (d.ns !== undefined) recNs = d.ns;
    \\        var anAttr = target._attrNodes && target._attrNodes[recName];
    \\        if (anAttr) {
    \\          if (anAttr.localName) recName = anAttr.localName;
    \\          if (d.ns === undefined) recNs = anAttr.namespaceURI ? anAttr.namespaceURI : null;
    \\        }
    \\      }
    \\      sub.records.push({
    \\        type: kind,
    \\        target: target,
    \\        addedNodes: d.added ? d.added.slice() : [],
    \\        removedNodes: d.removed ? d.removed.slice() : [],
    \\        previousSibling: d.prev || null,
    \\        nextSibling: d.next || null,
    \\        attributeName: recName,
    \\        attributeNamespace: recNs,
    \\        // 没被要求留旧值时必须给 null（WPT 直接拿它比 null）
    \\        oldValue: kind === 'attributes'
    \\          ? (op.attributeOldValue ? (d.oldValue === undefined ? null : d.oldValue) : null)
    \\          : kind === 'characterData'
    \\            ? (op.characterDataOldValue ? (d.oldValue === undefined ? null : d.oldValue) : null)
    \\            : null
    \\      });
    \\      if (!g.__moSched) {
    \\        g.__moSched = true;
    \\        Promise.resolve().then(g.__moFlush);
    \\      }
    \\    }
    \\  };
    \\  g.__moFlush = function(){
    \\    g.__moSched = false;
    \\    var subs = g.__moSubs.slice();
    \\    for (var i = 0; i < subs.length; i++) {
    \\      var sub = subs[i];
    \\      if (!sub.records.length) continue;
    \\      var recs = sub.records;
    \\      sub.records = [];
    \\      try { sub.obs._callback.call(sub.obs, recs, sub.obs); } catch (e) { if (!g.__moErr) g.__moErr = e; }
    \\    }
    \\  };
    \\  function MutationObserver(cb){
    \\    if (typeof cb !== 'function') throw new TypeError('MutationObserver: callback is not a function');
    \\    this._callback = cb;
    \\    this._subs = [];
    \\  }
    \\  g.MutationObserver = MutationObserver;
    \\  MutationObserver.prototype.observe = function(target, options){
    \\    if (!target || target.nodeType === undefined) throw new TypeError('observe: target is not a Node');
    \\    var opts = moNormOpts(options);
    \\    for (var i = 0; i < this._subs.length; i++) {
    \\      if (this._subs[i].target === target) { this._subs[i].opts = opts; return; }
    \\    }
    \\    var sub = { obs: this, target: target, opts: opts, records: [] };
    \\    this._subs.push(sub);
    \\    g.__moSubs.push(sub);
    \\  };
    \\  MutationObserver.prototype.disconnect = function(){
    \\    for (var i = 0; i < this._subs.length; i++) {
    \\      var sub = this._subs[i], k = g.__moSubs.indexOf(sub);
    \\      if (k >= 0) g.__moSubs.splice(k, 1);
    \\    }
    \\    this._subs = [];
    \\  };
    \\  MutationObserver.prototype.takeRecords = function(){
    \\    var out = [];
    \\    for (var i = 0; i < this._subs.length; i++) {
    \\      var sub = this._subs[i];
    \\      for (var j = 0; j < sub.records.length; j++) out.push(sub.records[j]);
    \\      sub.records = [];
    \\    }
    \\    return out;
    \\  };
    \\  // ---- 插入前校验（DOM 标准 ensure pre-insertion validity）----
    \\  // 这一层的意义不只是「WPT 要它抛错」：React / Vue 的 reconciliation 靠这类抛错
    \\  // 判断「这个节点不能放这儿」，框架自己的开发期断言也读 e.name。
    \\  // 早先 appendChild 只挡了「叶子当父节点」，所以插入 document、把节点插进自己、
    \\  // 引用节点不在父节点下这些情况全被静默接受了（实测 48 条 HierarchyRequestError 空过）。
    \\  function isInclusiveAncestor(maybeAnc, n){
    \\    while (n) { if (n === maybeAnc) return true; n = n.parentNode; }
    \\    return false;
    \\  }
    \\  function checkOneInsertable(parent, node, child, replacing){
    \\    var t = node.nodeType;
    \\    // 能进树的节点类型：Element / Text / CDATA / ProcessingInstruction / Comment / DocumentType
    \\    if (t !== 1 && t !== 3 && t !== 4 && t !== 7 && t !== 8 && t !== 10) {
    \\      domError('the node type cannot be inserted', 'HIERARCHY_REQUEST_ERR');
    \\    }
    \\    // 文档不能直接挂文本
    \\    if ((t === 3 || t === 4) && parent.nodeType === 9) {
    \\      domError('text is not allowed as a child of a document', 'HIERARCHY_REQUEST_ERR');
    \\    }
    \\    // 文档类型只能是文档的孩子
    \\    if (t === 10 && parent.nodeType !== 9) {
    \\      domError('a doctype can only be a child of a document', 'HIERARCHY_REQUEST_ERR');
    \\    }
    \\    if (parent.nodeType !== 9) return;
    \\    var kids = parent.children, i, k;
    \\    if (t === 1) {
    \\      for (i = 0; i < kids.length; i++) {
    \\        k = kids[i];
    \\        if (k.nodeType === 1 && k !== node && !(replacing && k === child)) domError('document already has a document element', 'HIERARCHY_REQUEST_ERR');
    \\      }
    \\      if (child && child.nodeType === 10) domError('an element cannot precede a doctype', 'HIERARCHY_REQUEST_ERR');
    \\    }
    \\    if (t === 10) {
    \\      for (i = 0; i < kids.length; i++) {
    \\        k = kids[i];
    \\        if (k.nodeType === 10 && k !== node && !(replacing && k === child)) domError('document already has a doctype', 'HIERARCHY_REQUEST_ERR');
    \\      }
    \\      if (child && child.nodeType !== 10) domError('a doctype must precede other children', 'HIERARCHY_REQUEST_ERR');
    \\    }
    \\  }
    \\  function ensurePreInsertionValidity(parent, node, child, replacing){
    \\    if (node === null || node === undefined) throw new TypeError('node is required');
    \\    if (typeof node !== 'object' || node.nodeType === undefined) throw new TypeError('node is not a Node');
    \\    // 顺序照规范走，WPT 专门有用例测这个顺序（Node-insertBefore 里三条以
    \\    // "Should check … before checking …" 命名的断言）：父类型 → 祖先 → 引用孩子 → 节点类型
    \\    if (!parent.__canHost()) domError('parent is not an Element, Document or DocumentFragment', 'HIERARCHY_REQUEST_ERR');
    \\    if (isInclusiveAncestor(node, parent)) domError('the node is an ancestor of the parent', 'HIERARCHY_REQUEST_ERR');
    \\    if (child !== null && child !== undefined && child.parentNode !== parent) {
    \\      domError('the reference child is not a child of this node', 'NOT_FOUND_ERR');
    \\    }
    \\    if (node.nodeType === 11) {
    \\      // 片段：按它的孩子逐个校验（片段自己永远不进树）
    \\      for (var i = 0; i < node.children.length; i++) checkOneInsertable(parent, node.children[i], child, replacing);
    \\    } else {
    \\      checkOneInsertable(parent, node, child, replacing);
    \\    }
    \\  }
    \\  Node.prototype.appendChild = function(n){
    \\    ensurePreInsertionValidity(this, n, null);
    \\    // 片段：把它的孩子搬过来，片段自己永远不进树；记录也按规范只发两条
    \\    // （片段上一条 removedNodes、父节点上一条 addedNodes），不是每个孩子一条。
    \\    if (n.nodeType === 11) {
    \\      var kids = n.children.slice();
    \\      if (g.__moNotify && kids.length) g.__moNotify(n, 'childList', { removed: kids, prev: null, next: null });
    \\      g.__moMute = (g.__moMute || 0) + 1;
    \\      try {
    \\        n.children.length = 0;
    \\        for (var fi = 0; fi < kids.length; fi++) this.appendChild(kids[fi]);
    \\      } finally { g.__moMute--; }
    \\      if (g.__moNotify && kids.length) g.__moNotify(this, 'childList', {
    \\        added: kids,
    \\        prev: this.children.length > kids.length ? this.children[this.children.length - kids.length - 1] : null,
    \\        next: null
    \\      });
    \\      return n;
    \\    }
    \\    if (n.parentNode) n.parentNode.removeChild(n);
    \\    n.parentNode = this;
    \\    __adoptOnInsert(n, this);
    \\    this.children.push(n);
    \\    __rangeNodeAdded(this, this.children.length - 1);
    \\    __frameAfterInsert(n);
    \\    __nmTreeRefresh(n);
    \\    if (g.__moNotify) g.__moNotify(this, 'childList', { added: [n], prev: this.children.length > 1 ? this.children[this.children.length - 2] : null, next: null });
    \\    if (this.__p) {
    \\      n.__p = __zf_append_child(this.__p, n.__serialize());
    \\      if (n.__p) {
    \\        g.__byPtr[n.__p] = n;
    \\        // 片段里带来的后代也已经在 litehtml 树里了，顺手把指针贴下去：
    \\        // 不贴的话它们后面每次改字都要沿 parent 往上找祖先整段重写（React 的挂载顺序正好这样）。
    \\        relinkChildren(n);
    \\      }
    \\    }
    \\    return n;
    \\  };
    \\  // ParentNode / ChildNode 混入里最常用的几个
    \\  // 参数不是节点就按 WebIDL 的 (Node or DOMString) 规则转字符串：
    \\  // after(null) 应该插入文本 "null"，不是抛 TypeError（实测 36 条踩在这上面）。
    \\  Node.prototype.__toNode = function(x){
    \\    if (x && typeof x === 'object' && x.nodeType !== undefined) return x;
    \\    var t = new Node('#text', true, String(x));
    \\    t._doc = this._doc;
    \\    return t;
    \\  };
    \\  Node.prototype.append = function(){
    \\    for (var i = 0; i < arguments.length; i++) this.appendChild(this.__toNode(arguments[i]));
    \\  };
    \\  Node.prototype.prepend = function(){
    \\    var first = this.children.length ? this.children[0] : null;
    \\    for (var i = 0; i < arguments.length; i++) this.insertBefore(this.__toNode(arguments[i]), first);
    \\  };
    \\  Node.prototype.replaceChildren = function(){
    \\    // replace all 只有一条记录：removedNodes 是全部旧孩子，addedNodes 是新参数。
    \\    // 参数里本来就是这个父节点的孩子，也要同时出现在 removed 与 added 里（不许拆成多条）。
    \\    var old = this.children.slice();
    \\    var nextNodes = [];
    \\    for (var i = 0; i < arguments.length; i++) {
    \\      var a = this.__toNode(arguments[i]);
    \\      if (a.nodeType === 11) { for (var q = 0; q < a.children.length; q++) nextNodes.push(a.children[q]); }
    \\      else nextNodes.push(a);
    \\    }
    \\    g.__moMute = (g.__moMute || 0) + 1;
    \\    try {
    \\      while (this.children.length) this.removeChild(this.children[0]);
    \\      for (var j = 0; j < nextNodes.length; j++) this.appendChild(nextNodes[j]);
    \\    } finally { g.__moMute--; }
    \\    if (g.__moNotify && (old.length || nextNodes.length)) {
    \\      g.__moNotify(this, 'childList', { removed: old, added: nextNodes, prev: null, next: null });
    \\    }
    \\  };
    \\  Node.prototype.remove = function(){
    \\    if (this.parentNode) this.parentNode.removeChild(this);
    \\  };
    \\  // Q4：规范算法 —— 先定 viable 兄弟（跳参与数里的节点），再把参数整体收进一个
    \\  // 片段（收的过程就把它们从原父节点摘掉），最后一次插回去。
    \\  // 直接逐个 insertBefore 会把「参数本身就含 this 或它的兄弟」的用例排错序（12 条）。
    \\  function __argHasNode(list, n){
    \\    for (var i = 0; i < list.length; i++) {
    \\      var a = list[i];
    \\      if (a && typeof a === 'object' && a.nodeType !== undefined && a === n) return true;
    \\    }
    \\    return false;
    \\  }
    \\  function __convertNodes(list, ctx){
    \\    var items = [];
    \\    for (var i = 0; i < list.length; i++) items.push(ctx.__toNode(list[i]));
    \\    if (items.length === 1) return items[0];
    \\    var d = ctx._doc || doc;
    \\    var frag = d.createDocumentFragment();
    \\    for (var j = 0; j < items.length; j++) frag.appendChild(items[j]);
    \\    return frag;
    \\  }
    \\  Node.prototype.before = function(){
    \\    var p = this.parentNode; if (!p) return;
    \\    var prev = this.previousSibling;
    \\    while (prev && __argHasNode(arguments, prev)) prev = prev.previousSibling;
    \\    var node = __convertNodes(arguments, this);
    \\    p.insertBefore(node, prev ? prev.nextSibling : p.firstChild);
    \\  };
    \\  Node.prototype.after = function(){
    \\    var p = this.parentNode; if (!p) return;
    \\    var next = this.nextSibling;
    \\    while (next && __argHasNode(arguments, next)) next = next.nextSibling;
    \\    var node = __convertNodes(arguments, this);
    \\    p.insertBefore(node, next);
    \\  };
    \\  Node.prototype.replaceWith = function(){
    \\    var p = this.parentNode; if (!p) return;
    \\    var next = this.nextSibling;
    \\    while (next && __argHasNode(arguments, next)) next = next.nextSibling;
    \\    var node = __convertNodes(arguments, this);
    \\    if (this.parentNode === p) p.replaceChild(node, this);
    \\    else p.insertBefore(node, next);
    \\  };
    \\  // ---- Element 结构遍历（T7-W-D 批 1）----
    \\  // children 是「子节点」数组（appendChild 不看 nodeType 就 push，文本/注释也在里面），
    \\  // 所以 firstElementChild 这一族必须过 nodeType === 1 的过滤，不能直接拿 children 下标。
    \\  // 2026-12-20：这六个 API 全缺，记录器各记 4~14 次，语料 31 个文件命中（其中 28 个失败）。
    \\  Node.prototype.__elementKids = function(){
    \\    var a = this.children, out = [];
    \\    if (!a) return out;
    \\    for (var i = 0; i < a.length; i++) if (a[i] && a[i].nodeType === 1) out.push(a[i]);
    \\    return out;
    \\  };
    \\  // 兄弟方向遍历：parentNode 为空（文档、游离节点）或父节点没有 children 一律 null
    \\  function __elementSibling(node, dir){
    \\    var p = node.parentNode;
    \\    if (!p || !p.children) return null;
    \\    var a = p.children, pos = -1;
    \\    for (var i = 0; i < a.length; i++) if (a[i] === node) { pos = i; break; }
    \\    if (pos < 0) return null;
    \\    for (var j = pos + dir; j >= 0 && j < a.length; j += dir) {
    \\      if (a[j] && a[j].nodeType === 1) return a[j];
    \\    }
    \\    return null;
    \\  }
    \\  Object.defineProperty(Node.prototype, 'firstElementChild', {
    \\    configurable: true,
    \\    get: function(){ var k = this.__elementKids(); return k.length ? k[0] : null; }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'lastElementChild', {
    \\    configurable: true,
    \\    get: function(){ var k = this.__elementKids(); return k.length ? k[k.length - 1] : null; }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'childElementCount', {
    \\    configurable: true,
    \\    get: function(){ return this.__elementKids().length; }
    \\  });
    \\  // parentElement：只有父节点本身是元素才算；父节点是文档 / 文档片段一律 null（规范如此）
    \\  Object.defineProperty(Node.prototype, 'parentElement', {
    \\    configurable: true,
    \\    get: function(){ var p = this.parentNode; return (p && p.nodeType === 1) ? p : null; }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'previousElementSibling', {
    \\    configurable: true,
    \\    get: function(){ return __elementSibling(this, -1); }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'nextElementSibling', {
    \\    configurable: true,
    \\    get: function(){ return __elementSibling(this, 1); }
    \\  });
    \\  // ---- 批 2：节点比较 / hasAttributes / defaultView（T7-W-D 批 2）----
    \\  // isEqualNode 按规范逐层比：类型 → 元素三元组（命名空间/前缀/本地名）→ 属性集合 → 字符数据 → 子节点。
    \\  // isSameNode 就是同一个对象（规范注里明说它和 === 等价）。
    \\  Node.prototype.hasAttributes = function(){
    \\    for (var k in this._attrs) return true;
    \\    return false;
    \\  };
    \\  Node.prototype.isSameNode = function(o){ return this === o; };
    \\  Node.prototype.isEqualNode = function(o){
    \\    if (!o || typeof o !== 'object') return false;
    \\    if (this === o) return true;
    \\    if (this.nodeType !== o.nodeType) return false;
    \\    var t = this.nodeType;
    \\    if (t === 1) {
    \\      if (this.namespaceURI !== o.namespaceURI) return false;
    \\      if (this.prefix !== o.prefix) return false;
    \\      if (this.localName !== o.localName) return false;
    \\    } else if (t === 2) {
    \\      if (this.namespaceURI !== o.namespaceURI) return false;
    \\      if (this.localName !== o.localName) return false;
    \\      if (String(this.value) !== String(o.value)) return false;
    \\    } else if (t === 3 || t === 4 || t === 7 || t === 8) {
    \\      if (String(this._text) !== String(o._text)) return false;
    \\      if (t === 7 && this.target !== o.target) return false;
    \\    } else if (t === 10) {
    \\      if (this.name !== o.name) return false;
    \\      if (this.publicId !== o.publicId) return false;
    \\      if (this.systemId !== o.systemId) return false;
    \\    }
    \\    if (t === 1 || t === 2) {
    \\      // 属性集合：先比数量，再逐个按名字取值（同名同值即算相等，顺序不影响结果）
    \\      var an = this.getAttributeNames ? this.getAttributeNames() : [];
    \\      var bn = o.getAttributeNames ? o.getAttributeNames() : [];
    \\      if (an.length !== bn.length) return false;
    \\      for (var i = 0; i < an.length; i++) {
    \\        var w = o.getAttribute ? o.getAttribute(an[i]) : null;
    \\        if (w === null || String(this.getAttribute(an[i])) !== String(w)) return false;
    \\      }
    \\    }
    \\    var ca = this.children || [], cb = o.children || [];
    \\    if (ca.length !== cb.length) return false;
    \\    for (var j = 0; j < ca.length; j++) {
    \\      if (!ca[j].isEqualNode(cb[j])) return false;
    \\    }
    \\    return true;
    \\  };
    \\  // defaultView 只在 Document 上有意义：主文档是 window 自己，iframe 子文档是它的最小 window，
    \\  // 其它（含 createHTMLDocument 造出来的、没挂浏览上下文的）一律 null。
    \\  Object.defineProperty(Node.prototype, 'defaultView', {
    \\    configurable: true,
    \\    get: function(){
    \\      if (this.nodeType !== 9) return null;
    \\      if (this.__frameWin) return this.__frameWin;
    \\      if (g.document && this === g.document) return g;
    \\      return null;
    \\    }
    \\  });
    \\  // ---- CharacterData（Text / Comment 共用）----
    \\  Node.prototype.__isChar = function(){ return this.nodeType === 3 || this.nodeType === 8 || this.nodeType === 4; };
    \\  // CharacterData 混入的真实成员范围：新规范把 ProcessingInstruction 也算进来，
    \\  // 所以 appendData / insertData / deleteData / replaceData / substringData / length
    \\  // 必须连 nodeType 7 一起处理（否则 PI 上一个字节都改不动）。
    \\  Node.prototype.__isCD = function(){
    \\    var t = this.nodeType;
    \\    return t === 3 || t === 4 || t === 7 || t === 8;
    \\  };
    \\  Node.prototype.__touch = function(){
    \\    var p = this.parentNode;
    \\    if (p) p.__syncUp();
    \\  };
    \\  // 文本/注释改字的统一出口：先给 MutationObserver 记一笔旧值，再往 litehtml 同步
    \\  Node.prototype.__charNotify = function(oldText){
    \\    if (g.__moNotify && g.__moSubs.length) g.__moNotify(this, 'characterData', { oldValue: oldText });
    \\  };
    \\  // ---- 活体 Range 的维护（规范 4.2.3 / 4.2.4）----
    \\  // 所有边界点变化都要回灌到活着的 Range 上，否则「改字之后 range 还停在老偏移」。
    \\  // 只存三样：容器、偏移、属于哪个文档。没有正交化，因为我们的树没有 shadow 边界。
    \\  var __ranges = [];
    \\  function __rangeAdj(off, container, node, offset, count, newLen){
    \\    if (container !== node) return off;
    \\    // 落在被替换区间右侧：整体左移 count、右补 newLen
    \\    if (off > offset + count) return off - count + newLen;
    \\    // 落在被替换区间内部（不含左端）：收到左端
    \\    if (off > offset) return offset;
    \\    return off;
    \\  }
    \\  function __rangeChar(node, offset, count, newLen){
    \\    if (!__ranges.length) return;
    \\    for (var i = 0; i < __ranges.length; i++) {
    \\      var r = __ranges[i];
    \\      r._sO = __rangeAdj(r._sO, r._sN, node, offset, count, newLen);
    \\      r._eO = __rangeAdj(r._eO, r._eN, node, offset, count, newLen);
    \\    }
    \\  }
    \\  function __rangeNodeGone(parent, node, index){
    \\    if (!__ranges.length) return;
    \\    for (var i = 0; i < __ranges.length; i++) {
    \\      var r = __ranges[i];
    \\      if (r._sN === node || __containsNode(node, r._sN)) { r._sN = parent; r._sO = index; }
    \\      if (r._eN === node || __containsNode(node, r._eN)) { r._eN = parent; r._eO = index; }
    \\    }
    \\  }
    \\  function __rangeNodeAdded(parent, index){
    \\    if (!__ranges.length) return;
    \\    for (var i = 0; i < __ranges.length; i++) {
    \\      var r = __ranges[i];
    \\      if (r._sN === parent && r._sO > index) r._sO++;
    \\      if (r._eN === parent && r._eO > index) r._eO++;
    \\    }
    \\  }
    \\  Node.prototype.appendData = function(s){ if (!this.__isCD()) return; var o = this._text; this._text += String(s); this.__charNotify(o); this.__touch(); };
    \\  Node.prototype.insertData = function(off, s){
    \\    if (!this.__isCD()) return;
    \\    off = off >>> 0; s = String(s);
    \\    if (off > this._text.length) domError('insertData offset out of range', 'INDEX_SIZE_ERR');
    \\    var o = this._text;
    \\    this._text = this._text.slice(0, off) + s + this._text.slice(off);
    \\    __rangeChar(this, off, 0, s.length);
    \\    this.__charNotify(o);
    \\    this.__touch();
    \\  };
    \\  Node.prototype.deleteData = function(off, cnt){
    \\    if (!this.__isCD()) return;
    \\    off = off >>> 0; cnt = cnt >>> 0;
    \\    if (off > this._text.length) domError('deleteData offset out of range', 'INDEX_SIZE_ERR');
    \\    var o = this._text;
    \\    this._text = this._text.slice(0, off) + this._text.slice(off + cnt);
    \\    __rangeChar(this, off, cnt, 0);
    \\    this.__charNotify(o);
    \\    this.__touch();
    \\  };
    \\  Node.prototype.replaceData = function(off, cnt, s){
    \\    if (!this.__isCD()) return;
    \\    off = off >>> 0; cnt = cnt >>> 0; s = String(s);
    \\    if (off > this._text.length) domError('replaceData offset out of range', 'INDEX_SIZE_ERR');
    \\    var o = this._text;
    \\    this._text = this._text.slice(0, off) + s + this._text.slice(off + cnt);
    \\    __rangeChar(this, off, cnt, s.length);
    \\    this.__charNotify(o);
    \\    this.__touch();
    \\  };
    \\  Node.prototype.substringData = function(off, cnt){
    \\    if (!this.__isCD()) return '';
    \\    off = off >>> 0; cnt = cnt >>> 0;
    \\    if (off > this._text.length) domError('substringData offset out of range', 'INDEX_SIZE_ERR');
    \\    return this._text.substr(off, cnt);
    \\  };
    \\  Object.defineProperty(Node.prototype, 'length', {
    \\    get: function(){ return this.__isCD() ? this._text.length : 0; }
    \\  });
    \\  // 命名空间相关只读属性（WPT 的 namespace 用例几乎全靠它们判断）
    \\  Object.defineProperty(Node.prototype, 'localName', {
    \\    get: function(){
    \\      if (this.nodeType !== 1) return null;
    \\      // 兜底读 _tn（不是 tagName）：tagName 自己要用 localName 算 qualified name，直接读会递归
    \\      return this._ln !== undefined ? this._ln : String(this._tn === undefined ? '' : this._tn).toLowerCase();
    \\    }
    \\  });
    \\  // Q14：tagName / nodeName 是「HTML 文档里的 HTML 元素才大写」。判据是**两个条件同时成立**：
    \\  // 元素在 XHTML 命名空间 + 所属文档 contentType 是 text/html。SVG 的 `textPath`、XML 文档里的
    \\  // `div` 都必须原样返回，adoptNode / importNode 换了文档以后还要跟着变 —— 所以只能现算。
    \\  Object.defineProperty(Node.prototype, 'tagName', {
    \\    configurable: true,
    \\    get: function(){
    \\      var t = this.nodeType;
    \\      if (t === 1) {
    \\        var q = qualName(this);
    \\        return (isHTMLNSNode(this) && docIsHTMLNode(this)) ? q.toUpperCase() : q;
    \\      }
    \\      if (t === 3) return '#text';
    \\      if (t === 8) return '#comment';
    \\      if (t === 9) return '#document';
    \\      if (t === 11) return '#document-fragment';
    \\      return this._tn === undefined ? '' : String(this._tn);
    \\    },
    \\    set: function(v){ this._tn = String(v); }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'nodeName', {
    \\    configurable: true,
    \\    get: function(){
    \\      if (this.nodeType === 1) return this.tagName;
    \\      return this._nn === undefined ? '' : this._nn;
    \\    },
    \\    set: function(v){ this._nn = String(v); }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'prefix', {
    \\    get: function(){ return this._prefix === undefined ? null : this._prefix; }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'namespaceURI', {
    \\    get: function(){
    \\      if (this._ns !== undefined) return this._ns;
    \\      return this.nodeType === 1 ? 'http://www.w3.org/1999/xhtml' : null;
    \\    }
    \\  });
    \\  // ---- 关系属性 ----
    \\  Object.defineProperty(Node.prototype, 'firstChild', { get: function(){ return this.children.length ? this.children[0] : null; } });
    \\  Object.defineProperty(Node.prototype, 'lastChild', { get: function(){ return this.children.length ? this.children[this.children.length - 1] : null; } });
    \\  Object.defineProperty(Node.prototype, 'hasChildNodes', { value: function(){ return this.children.length > 0; } });
    \\  Object.defineProperty(Node.prototype, 'nextSibling', {
    \\    get: function(){
    \\      var p = this.parentNode; if (!p) return null;
    \\      var i = p.children.indexOf(this);
    \\      return (i >= 0 && i + 1 < p.children.length) ? p.children[i + 1] : null;
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'previousSibling', {
    \\    get: function(){
    \\      var p = this.parentNode; if (!p) return null;
    \\      var i = p.children.indexOf(this);
    \\      return i > 0 ? p.children[i - 1] : null;
    \\    }
    \\  });
    \\  // childNodes 要「活着」：每次读都从 this.children 现算
    \\  function listProxy(getArr, kind){
    \\    return new Proxy({}, {
    \\      get: function(t, k){
    \\        var a = getArr();
    \\        if (k === '__coll') return kind || 'node';
    \\        if (k === 'length') return a.length;
    \\        if (k === 'item') return function(i){ return a[i] || null; };
    \\        // Q14：form.elements 要能 Array.from / for...of（namespaced-id 那 4 条就卡在这）
    \\        if (k === Symbol.iterator) return function(){
    \\          var idx = 0;
    \\          return { next: function(){ var arr = getArr(); return idx < arr.length ? { value: arr[idx++], done: false } : { value: undefined, done: true }; } };
    \\        };
    \\        if (typeof k === 'string' && k !== '' && /^[0-9]+$/.test(k)) return a[+k];
    \\        return t[k];
    \\      },
    \\      set: function(t, k, v){
    \\        // Q1b：索引与 length 只读 —— 严格模式赋值抛 TypeError，非严格模式静默丢弃
    \\        if (typeof k === 'string' && (k === 'length' || /^[0-9]+$/.test(k))) return false;
    \\        t[k] = v;
    \\        return true;
    \\      },
    \\      has: function(t, k){
    \\        var a = getArr();
    \\        if (k === 'length') return true;
    \\        if (typeof k === 'string' && /^[0-9]+$/.test(k)) return +k < a.length;
    \\        return k in t;
    \\      }
    \\    });
    \\  }
    \\  Object.defineProperty(Node.prototype, 'childNodes', { get: function(){ var self = this; return listProxy(function(){ return self.children; }); } });
    \\  // ---- 按名字/类名/标签收集（live）----
    \\  function collectBy(root, pred){
    \\    var out = [];
    \\    (function walk(n){
    \\      for (var i = 0; i < n.children.length; i++) {
    \\        var c = n.children[i];
    \\        if (c.nodeType === 1 && pred(c)) out.push(c);
    \\        walk(c);
    \\      }
    \\    })(root);
    \\    return out;
    \\  }
    \\  function liveList(root, pred, kind){
    \\    return listProxy(function(){ return collectBy(root, pred); }, kind || 'node');
    \\  }
    \\  // Q1：标签名匹配按规范收口（HTML 文档：HTML 命名空间按 ASCII 小写比 localName；
    \\  // 非 HTML 命名空间按 qualifiedName 精确比；XML 文档一律精确比）
    \\  function asciiLower(s){ return String(s).replace(/[A-Z]/g, function(ch){ return ch.toLowerCase(); }); }
    \\  function asciiSplit(s){ var a = String(s).split(/[\t\n\f\r ]+/); var r = []; for (var i = 0; i < a.length; i++) if (a[i].length) r.push(a[i]); return r; }
    \\  function isHTMLNSNode(n){ return n.namespaceURI === 'http://www.w3.org/1999/xhtml'; }
    \\  function docIsHTMLNode(root){
    \\    var d = root.nodeType === 9 ? root : (root.ownerDocument || null);
    \\    if (!d) return true;
    \\    // contentType 是最可靠的判据（createDocument 出来的就是 application/xml）；
    \\    // 没有 contentType 的实现再退回 _isXML 标记
    \\    if (d.contentType !== undefined && d.contentType !== null) return String(d.contentType) === 'text/html';
    \\    return d._isXML !== true;
    \\  }
    \\  function qualName(n){ return (n.prefix ? n.prefix + ':' : '') + String(n.localName); }
    \\  Node.prototype.getElementsByTagName = function(name){
    \\    var q = String(name);
    \\    var hd = docIsHTMLNode(this);
    \\    return liveList(this, function(n){
    \\      if (n.nodeType !== 1) return false;
    \\      if (q === '*') return true;
    \\      if (!hd) return n.tagName === q;
    \\      if (isHTMLNSNode(n)) return qualName(n) === asciiLower(q);
    \\      return qualName(n) === q;
    \\    }, 'html');
    \\  };
    \\  Node.prototype.getElementsByClassName = function(name){
    \\    // Q1：只按 ASCII 空白切词（NBSP / OGHAM SPACE 等不算分隔符）
    \\    var want = asciiSplit(name);
    \\    if (!want.length) return liveList(this, function(){ return false; }, 'html');
    \\    return liveList(this, function(n){
    \\      if (n.nodeType !== 1) return false;
    \\      var cls = asciiSplit(n._attrs['class'] || '');
    \\      for (var i = 0; i < want.length; i++) if (cls.indexOf(want[i]) < 0) return false;
    \\      return true;
    \\    }, 'html');
    \\  };
    \\  Node.prototype.getElementById = function(id){
    \\    // 规范：空字符串不是任何元素的 id（WPT：Even if there is an element with an
    \\    // empty-string ID attribute, it must not be returned）。
    \\    if (String(id) === '') return null;
    \\    var hits = collectBy(this, function(n){ return n._attrs['id'] === String(id); });
    \\    return hits.length ? hits[0] : null;
    \\  };
    \\  Node.prototype.removeChild = function(n){
    \\    if (n === null || n === undefined) throw new TypeError('removeChild: node is required');
    \\    if (n.parentNode !== this) domError('the node is not a child of this node', 'NOT_FOUND_ERR');
    \\    var i = this.children.indexOf(n);
    \\    if (i >= 0) {
    \\      if (g.__moNotify) g.__moNotify(this, 'childList', {
    \\        removed: [n],
    \\        prev: i > 0 ? this.children[i - 1] : null,
    \\        next: i + 1 < this.children.length ? this.children[i + 1] : null
    \\      });
    \\      __rangeNodeGone(this, n, i);
    \\      this.children.splice(i, 1);
    \\    }
    \\    n.parentNode = null;
    \\    // 焦点修复：普通移除让焦点丢失，同步结算（见 __dropFocusIfInside）。
    \\    // 注意 moveBefore 不走这里（原子移动保焦点），所以「重挂不该发焦点事件」的用例不受影响。
    \\    __dropFocusIfInside(n);
    \\    __nmTreeDrop(n);
    \\    // 摘下来的节点不再留在 this.children 里，__rewrite 的 forgetTree 扫不到它，
    \\    // 它的 __p 会变成指向已释放元素的野指针（WPT moveBefore 用例就是这么崩的）。
    \\    // 规范里摘下的节点仍然活着，只是「暂无原生位置」，所以指针清 0，等重新插入时 relink 再贴。
    \\    forgetTree(n);
    \\    this.__syncUp();
    \\    return n;
    \\  };
    \\  Node.prototype.insertBefore = function(n, ref){
    \\    if (ref === undefined) ref = null;
    \\    if (ref !== null && (typeof ref !== 'object' || ref.nodeType === undefined)) {
    \\      throw new TypeError('insertBefore: second argument is not a Node');
    \\    }
    \\    ensurePreInsertionValidity(this, n, ref);
    \\    if (ref === null) return this.appendChild(n);
    \\    if (n.nodeType === 11) {
    \\      var fk = n.children.slice();
    \\      if (g.__moNotify && fk.length) g.__moNotify(n, 'childList', { removed: fk, prev: null, next: null });
    \\      g.__moMute = (g.__moMute || 0) + 1;
    \\      try {
    \\        n.children.length = 0;
    \\        for (var fi = 0; fi < fk.length; fi++) { fk[fi].parentNode = null; this.insertBefore(fk[fi], ref); }
    \\      } finally { g.__moMute--; }
    \\      if (g.__moNotify && fk.length) {
    \\        var fj = this.children.indexOf(fk[0]);
    \\        g.__moNotify(this, 'childList', {
    \\          added: fk,
    \\          prev: fj > 0 ? this.children[fj - 1] : null,
    \\          next: fj + fk.length < this.children.length ? this.children[fj + fk.length] : null
    \\        });
    \\      }
    \\      return n;
    \\    }
    \\    if (n === ref) return n;
    \\    if (n.parentNode) n.parentNode.removeChild(n);
    \\    var i = this.children.indexOf(ref);
    \\    if (i < 0) i = this.children.length;
    \\    n.parentNode = this;
    \\    __adoptOnInsert(n, this);
    \\    this.children.splice(i, 0, n);
    \\    __rangeNodeAdded(this, i);
    \\    __frameAfterInsert(n);
    \\    __nmTreeRefresh(n);
    \\    if (g.__moNotify) g.__moNotify(this, 'childList', {
    \\      added: [n],
    \\      prev: i > 0 ? this.children[i - 1] : null,
    \\      next: i + 1 < this.children.length ? this.children[i + 1] : null
    \\    });
    \\    this.__syncUp();
    \\    return n;
    \\  };
    \\  Node.prototype.__innerHTML = function(){
    \\    var s = this._text ? esc(this._text) : '';
    \\    for (var i = 0; i < this.children.length; i++) s += this.children[i].__serialize();
    \\    return s;
    \\  };
    \\  // 重写之后 litehtml 的元素全是新的：旧指针必须作废，新指针按元素顺序贴回来。
    \\  // 文本在 litehtml 里是匿名文本段（el_text），不占元素序位，所以只重连 nodeType === 1。
    \\  function forgetTree(n){
    \\    if (n.__p && g.__byPtr[n.__p] === n) delete g.__byPtr[n.__p];
    \\    n.__p = 0;
    \\    for (var i = 0; i < n.children.length; i++) forgetTree(n.children[i]);
    \\  }
    \\  function relinkChildren(jsNode){
    \\    if (!jsNode.__p) return;
    \\    var idx = 0;
    \\    for (var i = 0; i < jsNode.children.length; i++) {
    \\      var ch = jsNode.children[i];
    \\      // 口径必须和 __zf_child_at 完全一致：那边只跳过 is_text()，注释节点是被算进去的。
    \\      // 所以这里也必须把 nodeType 8 算上——Vue 的 v-if 占位就是 <!--v-if-->，
    \\      // 少算一个会让后面所有兄弟指针整体错位一格（v-if 一出现就整棵子树画旧内容）。
    \\      if (ch.nodeType !== 1 && ch.nodeType !== 8) continue;
    \\      var cp = __zf_child_at(jsNode.__p, idx++);
    \\      ch.__p = cp;
    \\      if (cp) g.__byPtr[cp] = ch;
    \\      relinkChildren(ch);
    \\    }
    \\  }
    \\  Node.prototype.__rewrite = function(){
    \\    if (!this.__p) return false;
    \\    // 维护性计数：每次重写记一笔「重写的根 + 带下去的节点数」，
    \\    // 用来证伪「一个小改动把整棵树重建了」这类猜测（探针直接读 __stats）。
    \\    if (g.__stats) {
    \\      g.__stats.replace++;
    \\      var cnt = 0;
    \\      (function walk(n){ cnt++; for (var i = 0; i < n.children.length; i++) walk(n.children[i]); })(this);
    \\      g.__stats.replaced += cnt;
    \\      if (cnt > g.__stats.maxNodes) { g.__stats.maxNodes = cnt; g.__stats.maxTag = this.tagName; }
    \\    }
    \\    for (var i = 0; i < this.children.length; i++) forgetTree(this.children[i]);
    \\    __zf_replace(this.__p, this.__innerHTML());
    \\    relinkChildren(this);
    \\    return true;
    \\  };
    \\  // 结构/属性改动的统一出口：
    \\  //   自己有指针 -> 就地重写自己的内容；
    \\  //   没指针（React 先建子树、最后才把根挂上树，所以子节点常常拿不到指针）
    \\  //   -> 找最近的有指针的祖先，重写它，再把新指针贴回子树。
    \\  Node.prototype.__syncUp = function(){
    \\    var n = this;
    \\    while (n && !n.__p) n = n.parentNode;
    \\    if (!n) return false;
    \\    if (g.__stats) g.__stats.syncUp++;
    \\    return n.__rewrite();
    \\  };
    \\  Node.prototype.setAttribute = function(k, v){
    \\    k = String(k);
    \\    if (!isValidName(k)) domError('setAttribute: invalid qualified name ' + k, 'INVALID_CHARACTER_ERR');
    \\    k = this.__attrKey(k);
    \\    v = String(v);
    \\    var moOld = Object.prototype.hasOwnProperty.call(this._attrs, k) ? this._attrs[k] : null;
    \\    this._attrs[k] = v;
    \\    if (k === 'selected' && !this.__optDirty && asciiLower(this.tagName || '') === 'option') this.__optSel = true;
    \\    if (k === 'id' || k === 'name') __nmRefresh(this);
    \\    if (g.__moNotify) g.__moNotify(this, 'attributes', { name: k, oldValue: moOld });
    \\    if (k === 'style') { this._styleStore = {}; }
    \\    if (this.__p) __zf_setattr(this.__p, k, v); else this.__syncUp();
    \\  };
    \\  Node.prototype.getAttribute = function(k){
    \\    var key = this.__keyByQName(k);
    \\    return key === null ? null : this._attrs[key];
    \\  };
    \\  Node.prototype.hasAttribute = function(k){
    \\    return this.__keyByQName(k) !== null;
    \\  };
    \\  Node.prototype.removeAttribute = function(k){
    \\    // 对外收 qualified name，对内（removeAttributeNS / toggleAttribute）直接传键
    \\    if (!Object.prototype.hasOwnProperty.call(this._attrs, k)) {
    \\      var qk = this.__keyByQName(k);
    \\      if (qk === null) return;
    \\      k = qk;
    \\    }
    \\    var moHad = Object.prototype.hasOwnProperty.call(this._attrs, k);
    \\    var moOld = moHad ? this._attrs[k] : null;
    \\    delete this._attrs[k];
    \\    if (k === 'selected' && !this.__optDirty && asciiLower(this.tagName || '') === 'option') this.__optSel = false;
    \\    if (k === 'id' || k === 'name') __nmRefresh(this);
    \\    if (moHad && g.__moNotify) g.__moNotify(this, 'attributes', { name: k, oldValue: moOld });
    \\    if (this._attrNodes) {
    \\      // 属性被移除后必须和元素脱钩（WPT：`Attribute loses its owner when removed`）
    \\      if (this._attrNodes[k]) this._attrNodes[k].ownerElement = null;
    \\      delete this._attrNodes[k];
    \\    }
    \\    if (__isNSKey(k)) this.__syncUp();
    \\    else if (this.__p) __zf_setattr(this.__p, k, ''); else this.__syncUp();
    \\  };
    \\  // ---- 属性：命名空间版 + Attr 节点 + attributes(NamedNodeMap) ----
    \\  // HTML 文档里的元素属性名一律小写（attributes.html 一大半断言就在测这个）
    \\  Node.prototype.__htmlCase = function(){
    \\    // 两条都要：元素在 HTML 命名空间 + 文档是 HTML 文档。
    \\    // 只判前者的话，XML 文档里的 HTML 元素会把 setAttributeNS("foo","A:B") 折成小写（WPT 有专测）
    \\    return this.namespaceURI === 'http://www.w3.org/1999/xhtml' && docIsHTMLNode(this);
    \\  };
    \\  // XML Name 生产的校验。用这份 WPT 快照的口径（productions.js 只把空串列为非法，
    \\  // 其余 `invalid^Name` / `~` / `x:y:x` 都要求放过），拦空串、空白、控制字符和
    \\  // 尖括号、斜杠、等号这些真正会把属性名写坏的东西。
    \\  function isValidName(s){
    \\    if (!s || !s.length) return false;
    \\    // Q14 实测修正：name-validation.html 把 0x01~0x08 / 0x0B / 0x0E~0x1F / 0x7F 全算合法属性名，
    \\    // 只有 NUL、HTML 空白、'/'、'>'、'=' 必须抛。旧口径 c <= 0x20 把控制字符也拦了，多抛一轮。
    \\    for (var i = 0; i < s.length; i++) {
    \\      var c = s.charCodeAt(i);
    \\      if (c === 0 || c === 0x20 || c === 0x09 || c === 0x0A || c === 0x0C || c === 0x0D) return false;
    \\      if (c === 0x2F || c === 0x3E || c === 0x3D) return false;
    \\    }
    \\    return true;
    \\  }
    \\  // XML 1.0 第 5 版的 Name 生产式。PI 的 target 用的是这一条，
    \\  // 跟属性名那张宽表（isValidName）不是一回事：'-A' / '0A' / 'u00AA' / 'u037E' / 'u2000'
    \\  // 在宽表里合法、在 Name 里非法，Document-createProcessingInstruction 逐点位卡这条。
    \\  var __NAME_START = ':A-Z_a-z\u00C0-\u00D6\u00D8-\u00F6\u00F8-\u02FF\u0370-\u037D\u037F-\u1FFF\u200C-\u200D\u2070-\u218F\u2C00-\u2FEF\u3001-\uD7FF\uF900-\uFDCF\uFDF0-\uFFFD\u{10000}-\u{EFFFF}';
    \\  var __NAME_CHAR = __NAME_START + '\\-.0-9\u00B7\u0300-\u036F\u203F-\u2040';
    \\  var __RE_XML_NAME = new RegExp('^[' + __NAME_START + '][' + __NAME_CHAR + ']*$', 'u');
    \\  function __isXMLName(s){ return __RE_XML_NAME.test(String(s)); }
    \\  // Q14：元素局部名的生产式（与 name-validation.html 里的 validNameRegex 逐字一致）
    \\  function __validElemLocal(s){
    \\return /^(?:[A-Za-z][^\0\t\n\f\r\u0020/>]*|[:_\u0080-\u{10FFFF}][A-Za-z0-9-.:_\u0080-\u{10FFFF}]*)$/u.test(String(s));
    \\  }
    \\  // Q14：命名空间前缀。实测口径 = 非空 + 不含 NUL/空白/'/'/'>'；'=' 反而是合法前缀。
    \\  function __validNSPrefix(s){
    \\    var t = String(s);
    \\    if (!t.length) return false;
    \\    for (var i = 0; i < t.length; i++) {
    \\      var c = t.charCodeAt(i);
    \\      if (c === 0 || c === 0x20 || c === 0x09 || c === 0x0A || c === 0x0C || c === 0x0D) return false;
    \\      if (c === 0x2F || c === 0x3E) return false;
    \\    }
    \\    return true;
    \\  }
    \\  // Q14：DOCTYPE 名只禁 NUL / 空白 / '>'（'/' 和 '=' 在 doctype 名里合法）
    \\  function __validDoctypeName(s){
    \\    var t = String(s);
    \\    for (var i = 0; i < t.length; i++) {
    \\      var c = t.charCodeAt(i);
    \\      if (c === 0 || c === 0x20 || c === 0x09 || c === 0x0A || c === 0x0C || c === 0x0D || c === 0x3E) return false;
    \\    }
    \\    return true;
    \\  }
    \\  // Q14：:disabled 的「真·禁用」。光看自己的 disabled 属性不够 ——
    \\  // 禁用 fieldset 里的 button/input/select/textarea 也是 :disabled（其首个 legend 子树里的除外）。
    \\  function __actuallyDisabled(el){
    \\    if (__hasAttr(el, 'disabled')) return true;
    \\    var t = asciiLower(el.tagName || '');
    \\    if (t !== 'button' && t !== 'input' && t !== 'select' && t !== 'textarea') return false;
    \\    var p = el.parentNode;
    \\    while (p && p.nodeType === 1) {
    \\      if (asciiLower(p.tagName || '') === 'fieldset' && __hasAttr(p, 'disabled')) {
    \\        var kids = p.children || [], lg = null;
    \\        for (var i = 0; i < kids.length; i++) {
    \\          if (kids[i].nodeType === 1 && asciiLower(kids[i].tagName || '') === 'legend') { lg = kids[i]; break; }
    \\        }
    \\        if (lg) {
    \\          var q = el;
    \\          while (q && q !== p) { if (q === lg) return false; q = q.parentNode; }
    \\        }
    \\        return true;
    \\      }
    \\      p = p.parentNode;
    \\    }
    \\    return false;
    \\  }
    \\  // Q14：:invalid / :valid 的最小实现。只做「required 且值为空」这一条真正的约束，
    \\  // fieldset 按浏览器实测行为聚合（子树里有无效控件，自己也 :invalid）。
    \\  // option 的文本口径：规范是「strip and collapse ASCII whitespace」。
    \\  // 用例直接比字符串（"child node"），所以不能把缩进和换行原样吐出去。
    \\  var __CT_REPLACED = { img: 1, input: 1, video: 1, audio: 1, canvas: 1, iframe: 1, object: 1, embed: 1 };
    \\  var __CT_SCRIPTY = { script: 1, style: 1 };
    \\  function __ctIsSVG(n){ return n && n.namespaceURI === 'http://www.w3.org/2000/svg'; }
    \\  function __ctOptionText(el){
    \\    var parts = [];
    \\    (function walk(n){
    \\      var ch = n.children;
    \\      if (!ch) return;
    \\      for (var i = 0; i < ch.length; i++) {
    \\        var c = ch[i], nt = c.nodeType;
    \\        if (nt === 3 || nt === 4) {
    \\          var d = c._text;
    \\          parts.push((d === undefined || d === null) ? '' : String(d));
    \\          continue;
    \\        }
    \\        if (nt !== 1) continue;
    \\        var tg = asciiLower(c.tagName || '');
    \\        // 只有 HTML 命名空间的 replaced element 才「占位不产文本」：
    \\        // SVG/MathML 里同名的 img / script 是普通元素，文本要照常递归进去（用例口径）。
    \\        if (isHTMLNSNode(c) && __CT_REPLACED[tg]) continue;
    \\        if (__CT_SCRIPTY[tg] && (isHTMLNSNode(c) || __ctIsSVG(c))) continue;
    \\        walk(c);
    \\      }
    \\    })(el);
    \\    return parts.join('').replace(/[ \t\n\r\f]+/g, ' ').replace(/^ /, '').replace(/ $/, '');
    \\  }
    \\  function __optValue(o){
    \\    var A = o._attrs || {};
    \\    var v = A[o.__attrKey('value')];
    \\    if (v !== undefined) return String(v);
    \\    return __ctOptionText(o);
    \\  }
    \\  function __selectValue(s){
    \\    var opts = [];
    \\    (function w(n){
    \\      for (var i = 0; i < n.children.length; i++) {
    \\        var c = n.children[i];
    \\        if (c.nodeType === 1 && asciiLower(c.tagName || '') === 'option') opts.push(c);
    \\        w(c);
    \\      }
    \\    })(s);
    \\    var sel = null;
    \\    for (var i = 0; i < opts.length; i++) {
    \\      if (__optSelOf(opts[i])) { sel = opts[i]; break; }
    \\    }
    \\    if (!sel && opts.length) sel = opts[0];
    \\    return sel ? __optValue(sel) : '';
    \\  }
    \\  function __ctrlInvalid(el){
    \\    var t = asciiLower(el.tagName || '');
    \\    if (t === 'fieldset') {
    \\      var found = false;
    \\      (function w(n){
    \\        for (var i = 0; i < n.children.length; i++) {
    \\          var c = n.children[i];
    \\          if (c.nodeType !== 1) continue;
    \\          var ct = asciiLower(c.tagName || '');
    \\          if (ct === 'input' || ct === 'select' || ct === 'textarea' || ct === 'button') { if (__ctrlInvalid(c)) { found = true; return; } }
    \\          w(c);
    \\          if (found) return;
    \\        }
    \\      })(el);
    \\      return found;
    \\    }
    \\    // Q16：:invalid 直接问约束校验模型（barred 的控件一律不算 :invalid，也不管 customError 以外的事）
    \\    return __ctInvalid(el);
    \\  }
    \\  // ---- ProcessingInstruction 的属性表 ----
    \\  // 新 DOM 规范（whatwg/dom#1511）把 PI 的 data 当属性串：`a="b" x="yy"`。
    \\  // 这里不另存一份属性：读的时候解析 data，写的时候把属性表序列化回 data。
    \\  // 这样 cloneNode 只要拷了 data 就自动带上属性，Range 截出的子串也自动带对属性。
    \\  function __piUnent(x){
    \\    return String(x).replace(/&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);/g, function(m, b){
    \\      if (b.charAt(0) === '#') {
    \\        var code = b.charAt(1) === 'x' || b.charAt(1) === 'X'
    \\          ? parseInt(b.slice(2), 16) : parseInt(b.slice(1), 10);
    \\        if (!isFinite(code)) return m;
    \\        return String.fromCharCode(code);
    \\      }
    \\      var t = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0' };
    \\      return Object.prototype.hasOwnProperty.call(t, b) ? t[b] : m;
    \\    });
    \\  }
    \\  var __PI_WS = ' \t\r\n\f';
    \\  function __piIsWs(c){ return __PI_WS.indexOf(c) >= 0; }
    \\  // 严格按 `name = "value"` 顺序扫；中间任何不认识的东西 -> 整个属性表为空
    \\  // （WPT：data = `a=b` 这种不可解析的必须一个属性都没有）。
    \\  function __piParse(data){
    \\    var s = String(data === undefined || data === null ? '' : data);
    \\    var n = s.length, i = 0, out = [];
    \\    while (true) {
    \\      while (i < n && __piIsWs(s.charAt(i))) i++;
    \\      if (i >= n) break;
    \\      var st = i;
    \\      while (i < n) {
    \\        var c = s.charAt(i);
    \\        if (__piIsWs(c) || c === '=' || c === '"' || c === "'" || c === '<' || c === '>') break;
    \\        i++;
    \\      }
    \\      var name = s.slice(st, i);
    \\      if (!name.length) return [];
    \\      while (i < n && __piIsWs(s.charAt(i))) i++;
    \\      if (s.charAt(i) !== '=') return [];
    \\      i++;
    \\      while (i < n && __piIsWs(s.charAt(i))) i++;
    \\      var q = s.charAt(i);
    \\      if (q !== '"' && q !== "'") return [];
    \\      i++;
    \\      var vs = i;
    \\      while (i < n && s.charAt(i) !== q) i++;
    \\      if (i >= n) return [];
    \\      out.push([name, __piUnent(s.slice(vs, i))]);
    \\      i++;
    \\    }
    \\    return out;
    \\  }
    \\  function __piEsc(v){
    \\    return String(v).replace(/&/g, '&amp;').replace(/"/g, '&quot;')
    \\      .replace(/'/g, '&#39;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
    \\  }
    \\  function __piSer(list){
    \\    var parts = [];
    \\    for (var i = 0; i < list.length; i++) parts.push(list[i][0] + '="' + __piEsc(list[i][1]) + '"');
    \\    return parts.join(' ');
    \\  }
    \\  // PI 的 data 整体换掉：等于规范里的「替换 0..len」，活体 Range 必须收拢到 0。
    \\  function __piSetData(n, s){
    \\    var o = n._text || '';
    \\    n._text = s;
    \\    __rangeChar(n, 0, o.length, s.length);
    \\    if (n.__charNotify) n.__charNotify(o);
    \\    if (n.__p && n.parentNode) n.parentNode.__syncUp();
    \\  }
    \\  function installPIAttrs(n){
    \\    n.getAttributeNames = function(){ return __piParse(this._text).map(function(p){ return p[0]; }); };
    \\    n.hasAttributes = function(){ return __piParse(this._text).length > 0; };
    \\    n.hasAttribute = function(name){
    \\      var nm = String(name), l = __piParse(this._text);
    \\      for (var i = 0; i < l.length; i++) if (l[i][0] === nm) return true;
    \\      return false;
    \\    };
    \\    n.getAttribute = function(name){
    \\      var nm = String(name), l = __piParse(this._text);
    \\      for (var i = 0; i < l.length; i++) if (l[i][0] === nm) return l[i][1];
    \\      return null;
    \\    };
    \\    n.setAttribute = function(name, value){
    \\      var nm = String(name), l = __piParse(this._text);
    \\      for (var i = 0; i < l.length; i++) {
    \\        if (l[i][0] === nm) { l[i][1] = String(value); __piSetData(this, __piSer(l)); return; }
    \\      }
    \\      l.push([nm, String(value)]);
    \\      __piSetData(this, __piSer(l));
    \\    };
    \\    n.removeAttribute = function(name){
    \\      var nm = String(name), l = __piParse(this._text), out = [];
    \\      for (var i = 0; i < l.length; i++) if (l[i][0] !== nm) out.push(l[i]);
    \\      __piSetData(this, __piSer(out));
    \\    };
    \\    // toggleAttribute 也要按 PI 的属性表算：Node.prototype 那个版本读写 _attrs，
    \\    // PI 的 _attrs 恒为空，会算错「有没有」并因此漏掉 data 重写。
    \\    n.toggleAttribute = function(name, force){
    \\      var nm = String(name), l = __piParse(this._text), has = false;
    \\      for (var i = 0; i < l.length; i++) if (l[i][0] === nm) { has = true; break; }
    \\      if (has) {
    \\        if (force === true) return true;
    \\        this.removeAttribute(nm);
    \\        return false;
    \\      }
    \\      if (force === false) return false;
    \\      this.setAttribute(nm, '');
    \\      return true;
    \\    };
    \\    return n;
    \\  }
    \\  function __setDocDeep(n, d){
    \\    n._doc = d;
    \\    // 属性节点是有自己 ownerDocument 的独立节点，收养必须连它们一起（WPT adoptNode 有 4 条专测）
    \\    if (n._attrNodes) {
    \\      for (var ak in n._attrNodes) {
    \\        var an = n._attrNodes[ak];
    \\        if (an) { an._doc = d; an.ownerElement = n; }
    \\      }
    \\    }
    \\    for (var i = 0; i < n.children.length; i++) __setDocDeep(n.children[i], d);
    \\    return n;
    \\  }
    \\  // 插入到另一个文档时要收养整棵子树（含属性节点），只改顶层 _doc 是不够的。
    \\  function __adoptOnInsert(n, parent){
    \\    var tdoc = parent._doc || (parent.nodeType === 9 ? parent : null);
    \\    if (!tdoc) return;
    \\    if (n._doc === tdoc) return;
    \\    __setDocDeep(n, tdoc);
    \\  }
    \\  Object.defineProperty(Node.prototype, 'baseURI', {
    \\    get: function(){
    \\      var dd = this._doc;
    \\      if (this.nodeType === 9) dd = this;
    \\      return (dd && dd.URL) || 'about:blank';
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'isConnected', {
    \\    get: function(){
    \\      var n = this, guard = 0;
    \\      while (n && guard++ < 100000) {
    \\        // 影子根的 parentNode 是 null，连接性必须经 host 往上问
    \\        if (n.nodeType === 9) return true;
    \\        if (n.nodeType === 11 && n.host) { n = n.host; continue; }
    \\        n = n.parentNode;
    \\      }
    \\      return false;
    \\    }
    \\  });
    \\  // Q6：带名字空间的属性必须有独立键位（合成键），否则同名会顶掉 HTML 属性。
    \\  function __nsKey(ns, local){ return String.fromCharCode(1) + 'ns|' + String(ns) + '|' + String(local); }
    \\  function __isNSKey(k){ return typeof k === 'string' && k.length > 3 && k.charCodeAt(0) === 1; }
    \\  Node.prototype.__attrKeys = function(){ var out = []; for (var k in this._attrs) out.push(k); return out; };
    \\  // 按 qualified name 找第一个属性（**不分命名空间**）：规范里 getAttribute / hasAttribute /
    \\  // removeAttribute / toggleAttribute 都是这个口径，只有 *NS 系列才按命名空间比。
    \\  // HTML 元素把入参折成小写，但和存储的名字**精确**比（setAttributeNS("","ALIGN") 必须查不到）
    \\  Node.prototype.__keyByQName = function(name){
    \\    var want = this.__htmlCase() ? asciiLower(String(name)) : String(name);
    \\    for (var k in this._attrs) {
    \\      var a = this._attrNodes && this._attrNodes[k];
    \\      var nm = a && a.name ? String(a.name) : k;
    \\      if (nm === want) return k;
    \\    }
    \\    return null;
    \\  };
    \\  Node.prototype.__attrKey = function(name){
    \\    var s = String(name);
    \\    return this.__htmlCase() ? s.toLowerCase() : s;
    \\  };
    \\  Node.prototype.__attrNode = function(key){
    \\    if (!this._attrNodes) this._attrNodes = {};
    \\    if (!this._attrNodes[key]) {
    \\      var a = makeAttr(this._doc, null, key, '');
    \\      a.ownerElement = this;
    \\      this._attrNodes[key] = a;
    \\    }
    \\    // 直接写 _value：走 Attr.value 访问器会当成一次写入，读一次就发一条假记录
    \\    this._attrNodes[key]._value = this._attrs[key];
    \\    return this._attrNodes[key];
    \\  };
    \\  Node.prototype.__findNS = function(ns, local){
    \\    // 规范里 namespace 传 null 和传 "" 是一回事（WPT 全用 ""）。
    \\    // localName 必须**精确**比对：setAttribute 已经把小写写进去了，
    \\    // 这里再小写一次的话 getAttributeNS("", "ALIGN") 会错命中（WPT 明着测这条）。
    \\    var want = (ns === undefined || ns === null || ns === '') ? null : String(ns);
    \\    var wantLocal = String(local);
    \\    for (var k in this._attrs) {
    \\      var a = this._attrNodes && this._attrNodes[k];
    \\      var an = a && a.namespaceURI !== undefined ? a.namespaceURI : null;
    \\      if (an === '') an = null;
    \\      var al = a && a.localName !== undefined ? a.localName : k;
    \\      if (al === wantLocal && an === want) return k;
    \\    }
    \\    return null;
    \\  };
    \\  var XML_NS = 'http://www.w3.org/XML/1998/namespace';
    \\  var XMLNS_NS = 'http://www.w3.org/2000/xmlns/';
    \\  // qualifiedName 只按**第一个**冒号切开：'f:o:o' → ['f', 'o:o']。
    \\  // 返回 [prefix, localName]，没有前缀时 prefix 是 null（不是空串：调用方靠它区分）。
    \\  function __splitQName(s){
    \\    var i = String(s).indexOf(':');
    \\    if (i > 0) return [String(s).slice(0, i), String(s).slice(i + 1)];
    \\    return [null, String(s)];
    \\  }
    \\  // DOM 的 validate and extract：字符校验先于命名空间约束（顺序照规范，用例按顺序铺点位）。
    \\  // 四条 NAMESPACE_ERR 规则和 setAttributeNS 完全一致，抽出来一处维护。
    \\  // pr 是 __splitQName 的结果（[prefix|null, localName]）。
    \\  function __nsValidate(kind, ns, qname, pr){
    \\    var norm = (ns === undefined || ns === null || ns === '') ? null : String(ns);
    \\    var prefix = pr[0];
    \\    if (prefix !== null && norm === null) domError(kind + ': a namespace is required to use a prefix', 'NAMESPACE_ERR');
    \\    if (prefix === 'xml' && norm !== XML_NS) domError(kind + ': the xml prefix requires the XML namespace', 'NAMESPACE_ERR');
    \\    if ((qname === 'xmlns' || prefix === 'xmlns') && norm !== XMLNS_NS) {
    \\      domError(kind + ': the xmlns prefix requires the XMLNS namespace', 'NAMESPACE_ERR');
    \\    }
    \\    if (norm === XMLNS_NS && qname !== 'xmlns' && prefix !== 'xmlns') {
    \\      domError(kind + ': the XMLNS namespace requires the xmlns prefix', 'NAMESPACE_ERR');
    \\    }
    \\    return norm;
    \\  }

    \\  Node.prototype.setAttributeNS = function(ns, qname, value){
    \\    qname = String(qname);
    \\    var qparts = qname.split(':');
    \\    var prefix = qparts.length > 1 ? qparts[0] : null;
    \\    var local = qparts.length > 1 ? qparts[1] : qparts[0];
    \\    var norm = (ns === undefined || ns === null || ns === '') ? null : String(ns);
    \\    // Q14：qualified name 必须**前缀与局部名分开校验** —— 实测前缀允许 '='（"=":attr 是合法的），
    \\    // 整串过 isValidName 会把 '=' 拦掉、反过来多抛一轮。
    \\    if (qparts.length > 2 || !isValidName(local) || (prefix !== null && !__validNSPrefix(prefix))) {
    \\      domError('setAttributeNS: invalid qualified name ' + qname, 'INVALID_CHARACTER_ERR');
    \\    }
    \\    // 命名空间约束（WPT attributes.html 有 5 条专测这个）
    \\    if (prefix !== null && norm === null) domError('a namespace is required to use a prefix', 'NAMESPACE_ERR');
    \\    if (prefix === 'xml' && norm !== XML_NS) domError('the xml prefix requires the XML namespace', 'NAMESPACE_ERR');
    \\    if ((qname === 'xmlns' || prefix === 'xmlns') && norm !== XMLNS_NS) {
    \\      domError('the xmlns prefix requires the XMLNS namespace', 'NAMESPACE_ERR');
    \\    }
    \\    if (norm === XMLNS_NS && qname !== 'xmlns' && prefix !== 'xmlns') {
    \\      domError('the XMLNS namespace requires the xmlns prefix', 'NAMESPACE_ERR');
    \\    }
    \\    // 同 (namespace, localName) 已存在就原地改，名字/前缀都不动（WPT：换前缀不该新增一条）
    \\    var prevKey = this.__findNS(norm, local);
    \\    // 带名字空间的属性走合成键：否则 setAttributeNS('test','style',...) 会把 HTML 的 style 顶掉
    \\    // 无命名空间时键就是 qualified name 原样（不折小写）：setAttributeNS("", "FOO")
    \\    // 必须能和 "foo" 并存（getAttributeNames 用例要 4 条）
    \\    var key = prevKey !== null ? prevKey : (norm !== null ? __nsKey(norm, local) : qname);
    \\    var moOld = Object.prototype.hasOwnProperty.call(this._attrs, key) ? this._attrs[key] : null;
    \\    this._attrs[key] = String(value);
    \\    if (!this._attrNodes) this._attrNodes = {};
    \\    var a = this._attrNodes[key];
    \\    if (!a) {
    \\      // name 必须是 qualified name（不是合成键），否则 Attr.localName 拿不到真名
    \\      a = makeAttr(this._doc, norm, qname, String(value));
    \\      this._attrNodes[key] = a;
    \\    }
    \\    // 直接写 _value（写 .value 会再发一条重复记录）；先建节点再发记录，
    \\    // 这样 __moNotify 查 _attrNodes 能拿到真 namespaceURI（setAttributeNS 那条一直报 null 就是这个顺序问题）
    \\    a._value = String(value);
    \\    a.ownerElement = this;
    \\    if (g.__moNotify) g.__moNotify(this, 'attributes', { name: key, oldValue: moOld, ns: norm });
    \\    if (norm === null) {
    \\      if (key === 'style') this._styleStore = {};
    \\      if (this.__p) __zf_setattr(this.__p, key, String(value)); else this.__syncUp();
    \\    } else {
    \\      // 名字空间属性不该动原生 HTML 属性（xml:lang 之类），JS 层同步即可
    \\      this.__syncUp();
    \\    }
    \\  };
    \\  Node.prototype.getAttributeNS = function(ns, local){
    \\    var k = this.__findNS(ns, local);
    \\    return k === null ? null : this._attrs[k];
    \\  };
    \\  Node.prototype.hasAttributeNS = function(ns, local){
    \\    return this.__findNS(ns, local) !== null;
    \\  };
    \\  Node.prototype.removeAttributeNS = function(ns, local){
    \\    var k = this.__findNS(ns, local);
    \\    if (k !== null) this.removeAttribute(k);
    \\  };
    \\  Node.prototype.getAttributeNode = function(name){
    \\    var k = this.__keyByQName(name);
    \\    return k === null ? null : this.__attrNode(k);
    \\  };
    \\  Node.prototype.getAttributeNodeNS = function(ns, local){
    \\    var k = this.__findNS(ns, local);
    \\    return k === null ? null : this.__attrNode(k);
    \\  };
    \\  Node.prototype.setAttributeNode = function(attr){
    \\    if (!attr || attr.nodeType !== 2) throw new TypeError('setAttributeNode: attr is required');
    \\    if (attr.ownerElement && attr.ownerElement !== this) {
    \\      domError('the attribute is in use by another element', 'INUSE_ATTRIBUTE_ERR');
    \\    }
    \\    var ok = this.__findNS(attr.namespaceURI, attr.localName);
    \\    var old = ok === null ? null : this.__attrNode(ok);
    \\    this.setAttributeNS(attr.namespaceURI, attr.name, attr.value);
    \\    var key = this.__findNS(attr.namespaceURI, attr.localName);
    \\    if (key !== null) {
    \\      // 规范要求元素上留下的就是**传进来的那个 Attr 对象**（getAttributeNode 得回它），
    \\      // 而且它必须带上 ownerElement——否则 Attr.lookupNamespaceURI 借不到元素的 xmlns。
    \\      attr.ownerElement = this;
    \\      attr._doc = this._doc;
    \\      // 被换下来的旧 Attr 必须脱钩（WPT：`setAttributeNode doesn't have case-insensitivity 2`）
    \\      if (old && old !== attr) old.ownerElement = null;
    \\      this._attrNodes[key] = attr;
    \\    }
    \\    return old;
    \\  };
    \\  Node.prototype.setAttributeNodeNS = function(attr){ return this.setAttributeNode(attr); };
    \\  Node.prototype.removeAttributeNode = function(attr){
    \\    if (!attr || attr.ownerElement !== this) domError('attribute not owned by element', 'NOT_FOUND_ERR');
    \\    // Q6：带名字空间的属性必须用 NS 路径删，否则会误删同名的 HTML 属性
    \\    if (attr.namespaceURI) this.removeAttributeNS(attr.namespaceURI, attr.localName);
    \\    else this.removeAttribute(attr.name);
    \\    attr.ownerElement = null;
    \\    return attr;
    \\  };
    \\  // 分词器内部用：不校验名字。HTML 解析器遇到 `<Home-Schooling</b>` 这种垃圾属性名
    \\  // 只该把 `<` 当普通字符吞掉，绝不能抛 InvalidCharacterError（抛了整个 body 都建不起来）。
    \\  Node.prototype.__setAttrRaw = function(k, v){
    \\    k = this.__attrKey(String(k));
    \\    this._attrs[k] = String(v);
    \\    if (!this._attrNodes) this._attrNodes = {};
    \\    var a = this._attrNodes[k];
    \\    if (!a) { a = makeAttr(this._doc, null, k, String(v)); this._attrNodes[k] = a; }
    \\    a.value = String(v);
    \\    a.ownerElement = this;
    \\    return this;
    \\  };
    \\  Node.prototype.getAttributeNames = function(){
    \\    // 顺序 = 插入序（对象键序天然如此）；合成键要翻译回 qualified name，
    \\    // 所以同一个名字可能出现两次（HTML 的 style + test 命名空间的 style），规范就是这样
    \\    var out = [], keys = this.__attrKeys();
    \\    for (var i = 0; i < keys.length; i++) {
    \\      var a = this._attrNodes && this._attrNodes[keys[i]];
    \\      out.push(a && a.name ? String(a.name) : keys[i]);
    \\    }
    \\    return out;
    \\  };
    \\  Node.prototype.toggleAttribute = function(name, force){
    \\    name = String(name);
    \\    if (!isValidName(name)) domError('toggleAttribute: invalid qualified name ' + name, 'INVALID_CHARACTER_ERR');
    \\    var key = this.__keyByQName(name);
    \\    // 按 qualified name 找、**不看命名空间**（WPT：两个不同命名空间的 "attr" 里要 toggle 掉第一个）
    \\    var exists = key !== null;
    \\    if (exists && force !== true) { this.removeAttribute(key); return false; }
    \\    if (!exists && force !== false) { this.setAttribute(name, ''); return true; }
    \\    return exists;
    \\  };
    \\  Object.defineProperty(Node.prototype, 'attributes', {
    \\    get: function(){
    \\      var self = this;
    \\      return new Proxy({}, {
    \\        get: function(t, k){
    \\          var keys = self.__attrKeys();
    \\          if (k === 'length') return keys.length;
    \\          if (k === 'item') return function(i){ return keys[i] === undefined ? null : self.__attrNode(keys[i]); };
    \\          if (k === 'getNamedItem') return function(n){ return self.getAttributeNode(n); };
    \\          if (k === 'getNamedItemNS') return function(ns, l){ return self.getAttributeNodeNS(ns, l); };
    \\          if (k === 'setNamedItem') return function(a){ return self.setAttributeNode(a); };
    \\          if (k === 'removeNamedItem') return function(n){
    \\            var a = self.getAttributeNode(n);
    \\            if (!a) domError('no such attribute', 'NOT_FOUND_ERR');
    \\            return self.removeAttributeNode(a);
    \\          };
    \\          if (k === 'removeNamedItemNS') return function(ns, l){
    \\            var a = self.getAttributeNodeNS(ns, l);
    \\            if (!a) domError('no such attribute', 'NOT_FOUND_ERR');
    \\            return self.removeAttributeNode(a);
    \\          };
    \\          if (typeof k === 'string' && /^[0-9]+$/.test(k)) return keys[+k] === undefined ? undefined : self.__attrNode(keys[+k]);
    \\          if (typeof k === 'string') { var nk = self.__keyByQName(k); if (nk !== null) return self.__attrNode(nk); }
    \\          return t[k];
    \\        },
    \\        has: function(t, k){
    \\          var keys = self.__attrKeys();
    \\          if (k === 'length') return true;
    \\          if (typeof k === 'string' && /^[0-9]+$/.test(k)) return +k < keys.length;
    \\          if (typeof k === 'string' && self.__keyByQName(k) !== null) return true;
    \\          return k in t;
    \\        },
    \\        // Q3：NamedNodeMap 的自有属性 = 索引（可枚举）+ 名字（不可枚举），
    \\        // Object.getOwnPropertyNames / hasOwnProperty 才看得见（attributes.html 有 6 条专测）
    \\        ownKeys: function(t){
    \\          var keys = self.__attrKeys(), out = [], i;
    \\          for (i = 0; i < keys.length; i++) out.push(String(i));
    \\          var names = self.getAttributeNames();
    \\          var lc = self.__htmlCase();
    \\          for (i = 0; i < names.length; i++) {
    \\            var nm = names[i];
    \\            // HTML 元素在 HTML 文档里只暴露全小写的 qualified name；名字去重（同名不同命名空间只露一次）
    \\            if (lc && nm !== asciiLower(nm)) continue;
    \\            if (out.indexOf(nm) < 0) out.push(nm);
    \\          }
    \\          return out;
    \\        },
    \\        getOwnPropertyDescriptor: function(t, k){
    \\          var keys = self.__attrKeys();
    \\          if (typeof k === 'string' && /^[0-9]+$/.test(k)) {
    \\            if (+k >= keys.length) return undefined;
    \\            return { value: self.__attrNode(keys[+k]), writable: false, enumerable: true, configurable: true };
    \\          }
    \\          if (typeof k === 'string') {
    \\            var nk = self.__keyByQName(k);
    \\            if (nk !== null) return { value: self.__attrNode(nk), writable: false, enumerable: false, configurable: true };
    \\          }
    \\          return Object.getOwnPropertyDescriptor(t, k);
    \\        }
    \\      });
    \\    }
    \\  });
    \\  // ---- innerHTML / outerHTML（自带一个够用的 HTML 分词器）----
    \\  // 真实站点的 HTML 是 litehtml 在 C++ 侧解析的；这里只服务 JS 自己写字符串的场景
    \\  // （React 的 dangerouslySetInnerHTML、WPT 的 innerHTML 用例）。
    \\  var VOID_TAGS = { area:1, base:1, br:1, col:1, embed:1, hr:1, img:1, input:1, link:1, meta:1, param:1, source:1, track:1, wbr:1 };
    \\  function parseHTML(d, str){
    \\    var s = String(str), i = 0, out = [], stack = [], cur = out, owner = null;
    \\    // 字符引用：数字引用 &#x00A0; / &#160; 和常见的几个命名实体。
    \\    // 站点上 &amp; 满页都是，WPT 的 whitespace-class-names 更是整篇用 &#x00A0; 当 class，
    \\    // 不解码的话 class 名长度对不上、classList 也认不出来。
    \\    var ENT = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0' };
    \\    function unent(x){
    \\      if (!x || x.indexOf('&') < 0) return x;
    \\      return x.replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]*);/g, function(m, body){
    \\        if (body.charAt(0) === '#') {
    \\          var cp = body.charAt(1) === 'x' || body.charAt(1) === 'X'
    \\            ? parseInt(body.slice(2), 16) : parseInt(body.slice(1), 10);
    \\          if (!isFinite(cp) || cp <= 0 || cp > 0x10FFFF) return m;
    \\          try { return String.fromCodePoint(cp); } catch (e) { return m; }
    \\        }
    \\        var k = body.toLowerCase();
    \\        return ENT[k] === undefined ? m : ENT[k];
    \\      });
    \\    }
    \\    // 文本/注释也要挂 parentNode：不挂的话 previousSibling / textContent / 事件冒泡
    \\    // 走到文本节点就断链（实测 `form + form`、`:last-child` 全栽在这上面）。
    \\    function put(n){ if (owner) n.parentNode = owner; cur.push(n); }
    \\    while (i < s.length) {
    \\      var lt = s.indexOf('<', i);
    \\      if (lt < 0) { if (i < s.length) put(d.createTextNode(unent(s.slice(i)))); break; }
    \\      if (lt > i) { put(d.createTextNode(unent(s.slice(i, lt)))); i = lt; }
    \\      if (s.substr(i, 4) === '<!--') {
    \\        var ce = s.indexOf('-->', i + 4);
    \\        if (ce < 0) ce = s.length;
    \\        put(d.createComment(s.slice(i + 4, ce)));
    \\        i = ce + 3; continue;
    \\      }
    \\      // <?target data?> —— litehtml 那边当垃圾丢掉，但 PI 的属性表就是从 data 解析的，
    \\      // WPT 有 `div.innerHTML = '<?t a="b"?>'` 直接取 firstChild 的用例。
    \\      if (s.substr(i, 2) === '<?') {
    \\        var pe = s.indexOf('?>', i + 2);
    \\        if (pe < 0) pe = s.length;
    \\        var body = s.slice(i + 2, pe);
    \\        var sp = body.search(/[\s]/);
    \\        var tgt = sp < 0 ? body : body.slice(0, sp);
    \\        var pdata = sp < 0 ? '' : body.slice(sp + 1).replace(/^\s+/, '');
    \\        put(d.createProcessingInstruction(tgt, pdata));
    \\        i = pe + 2; continue;
    \\      }
    \\      if (s.charAt(i + 1) === '/') {
    \\        var ge = s.indexOf('>', i);
    \\        if (ge < 0) break;
    \\        var nm = s.slice(i + 2, ge).trim().toLowerCase();
    \\        for (var k = stack.length - 1; k >= 0; k--) {
    \\          if (stack[k].tagName.toLowerCase() === nm) { stack.length = k; break; }
    \\        }
    \\        if (stack.length) { cur = stack[stack.length - 1].children; owner = stack[stack.length - 1]; }
    \\        else { cur = out; owner = null; }
    \\        i = ge + 1; continue;
    \\      }
    \\      if (s.charAt(i + 1) === '!') { var de = s.indexOf('>', i); i = de < 0 ? s.length : de + 1; continue; }
    \\      // 开始标签：先按引号配对找到真正的 '>'
    \\      var j = i + 1, quote = 0, gt = -1;
    \\      for (; j < s.length; j++) {
    \\        var ch = s.charAt(j);
    \\        if (quote) { if (ch === quote) quote = 0; }
    \\        else if (ch === '"' || ch === "'") quote = ch;
    \\        else if (ch === '>') { gt = j; break; }
    \\      }
    \\      if (gt < 0) { put(d.createTextNode(unent(s.slice(i)))); break; }
    \\      var body = s.slice(i + 1, gt);
    \\      var selfClose = body.charAt(body.length - 1) === '/';
    \\      if (selfClose) body = body.slice(0, -1);
    \\      var tm = /^([a-zA-Z0-9:_-]+)/.exec(body);
    \\      if (!tm) { i = gt + 1; continue; }
    \\      var tag = tm[1].toLowerCase();
    \\      var el = d.createElement(tag);
    \\      var re = /([^\s=\/]+)(?:\s*=\s*("([^"]*)"|'([^']*)'|([^\s"'>]+)))?/g, am;
    \\      var attrStr = body.slice(tm[1].length);
    \\      while ((am = re.exec(attrStr))) {
    \\        var val = am[3] !== undefined ? am[3] : am[4] !== undefined ? am[4] : am[5] !== undefined ? am[5] : '';
    \\        el.__setAttrRaw(am[1].toLowerCase(), unent(val));
    \\      }
    \\      put(el);
    \\      if (!VOID_TAGS[tag] && !selfClose) { stack.push(el); cur = el.children; owner = el; }
    \\      i = gt + 1;
    \\    }
    \\    return out;
    \\  }
    \\  Object.defineProperty(Node.prototype, 'innerHTML', {
    \\    get: function(){ return this.__innerHTML(); },
    \\    set: function(v){
    \\      for (var hi = 0; hi < this.children.length; hi++) __nmTreeDrop(this.children[hi]);
    \\      this.children.length = 0;
    \\      this._text = '';
    \\      var nodes = parseHTML(this._doc || doc, v);
    \\      for (var i = 0; i < nodes.length; i++) {
    \\        var n = nodes[i];
    \\        n.parentNode = null;
    \\        this.appendChild(n);
    \\      }
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'outerHTML', {
    \\    get: function(){ return this.__serialize(); },
    \\    set: function(v){
    \\      var p = this.parentNode;
    \\      if (!p) return;
    \\      var nodes = parseHTML(this._doc || doc, v);
    \\      var frag = (this._doc || doc).createDocumentFragment();
    \\      for (var i = 0; i < nodes.length; i++) frag.appendChild(nodes[i]);
    \\      p.replaceChild(frag, this);
    \\    }
    \\  });
    \\  // ---- insertAdjacentElement / insertAdjacentHTML / insertAdjacentText ----
    \\  // 位置串大小写不敏感，四种之外一律 SyntaxError。beforebegin / afterend 要往父节点里插，
    \\  // 父节点是 Document 时不特判、交给 pre-insert 校验抛 HierarchyRequestError ——
    \\  // WPT 的 Element-insertAdjacentElement / Element-insertAdjacentText 两个文件都断言这个异常。
    \\  var __ADJ_POS = { beforebegin: 1, afterbegin: 1, beforeend: 1, afterend: 1 };
    \\  function __adjPos(pos){
    \\    var p = String(pos).toLowerCase();
    \\    if (!__ADJ_POS[p]) domError('insertAdjacent: invalid position ' + pos, 'SYNTAX_ERR');
    \\    return p;
    \\  }
    \\  function __adjTarget(ctx, pos){
    \\    // 返回 {parent, ref}；beforebegin / afterend 且没有父节点时返回 null（安静什么都不做）
    \\    if (pos === 'beforebegin' || pos === 'afterend') {
    \\      var p = ctx.parentNode;
    \\      if (!p) return null;
    \\      return { parent: p, ref: pos === 'beforebegin' ? ctx : ctx.nextSibling };
    \\    }
    \\    if (pos === 'afterbegin') return { parent: ctx, ref: ctx.firstChild };
    \\    return { parent: ctx, ref: null };
    \\  }
    \\  Node.prototype.insertAdjacentElement = function(pos, el){
    \\    if (!el || el.nodeType !== 1) throw new TypeError('insertAdjacentElement: parameter 2 is not an Element');
    \\    var p = __adjPos(pos), t = __adjTarget(this, p);
    \\    if (!t) return null;
    \\    t.parent.insertBefore(el, t.ref);
    \\    return el;
    \\  };
    \\  Node.prototype.insertAdjacentText = function(pos, data){
    \\    var p = __adjPos(pos), t = __adjTarget(this, p);
    \\    if (!t) return;
    \\    var n = (this._doc || doc).createTextNode(data === undefined ? '' : String(data));
    \\    t.parent.insertBefore(n, t.ref);
    \\  };
    \\  Node.prototype.insertAdjacentHTML = function(pos, text){
    \\    var p = __adjPos(pos);
    \\    if (p === 'beforebegin' || p === 'afterend') {
    \\      var pn = this.parentNode;
    \\      if (!pn || pn.nodeType === 9) domError('insertAdjacentHTML: no parent element', 'NO_MODIFICATION_ALLOWED_ERR');
    \\    }
    \\    var nodes = parseHTML(this._doc || doc, String(text));
    \\    var frag = (this._doc || doc).createDocumentFragment();
    \\    for (var i = 0; i < nodes.length; i++) frag.appendChild(nodes[i]);
    \\    var t = __adjTarget(this, p);
    \\    if (!t) return;
    \\    t.parent.insertBefore(frag, t.ref);
    \\  };
    \\  // ---- 树的复制/替换/移动 ----
    \\  Node.prototype.cloneNode = function(deep){
    \\    var n = new Node(this.tagName, this.nodeType === 3, this._text, this.nodeType);
    \\    for (var k in this._attrs) n._attrs[k] = this._attrs[k];
    \\    n._doc = this._doc;
    \\    if (this._ns !== undefined) n._ns = this._ns;
    \\    if (this._prefix !== undefined) n._prefix = this._prefix;
    \\    if (this._ln !== undefined) {
    \\      n._ln = this._ln;
    \\      // Node 构造会把 tagName 大写化；带命名空间/前缀的元素必须照抄原名，
    \\      // 否则 clone 的 nodeName 会变成 FOO:DIV（WPT Node-cloneNode 比这个）
    \\      if (this.nodeType === 1) { n.tagName = this.tagName; n.nodeName = this.nodeName; }
    \\    }
    \\    if (this.nodeType === 10) { n.name = this.name; n.publicId = this.publicId; n.systemId = this.systemId; n.nodeName = this.name; }
    \\    if (this.nodeType === 7) { n.target = this.target; n.nodeName = this.target; installPIAttrs(n); }
    \\    if (deep) {
    \\      for (var i = 0; i < this.children.length; i++) {
    \\        var c = this.children[i].cloneNode(true);
    \\        c.parentNode = n;
    \\        n.children.push(c);
    \\      }
    \\    }
    \\    // 文档：tagName 在 Node 构造里会被大写化成 #DOCUMENT，必须掰回来（WPT 比 nodeName）
    \\    if (this.nodeType === 9) {
    \\      // 文档clone要跟源文档同一个原型：new Node() 给的是 Node.prototype，
    \\      // 于是 XMLDocument 的副本 `instanceof Document` 会假（Node-cloneNode 2 条，
    \\      // 都是 Document.prototype 从 Node.prototype 挪到 DOC_PROTO 之后才暴露的）
    \\      try { Object.setPrototypeOf(n, Object.getPrototypeOf(this)); } catch (e) {}
    \\      n.tagName = '#document';
    \\      n.nodeName = '#document';
    \\      n.doctype = null;
    \\      n.documentElement = null;
    \\      n.body = null;
    \\      n.head = null;
    \\      for (var di = 0; di < n.children.length; di++) {
    \\        var dc = n.children[di];
    \\        if (dc.nodeType === 1) { n.documentElement = dc; if (dc.tagName === 'BODY') n.body = dc; if (dc.tagName === 'HEAD') n.head = dc; }
    \\        if (dc.nodeType === 10) n.doctype = dc;
    \\      }
    \\      n.implementation = this.implementation;
    \\      __defDocTitle(n);
    \\      n.charset = this.charset;
    \\      n.characterSet = this.characterSet;
    \\      n.inputEncoding = this.inputEncoding;
    \\      n.contentType = this.contentType;
    \\      n.compatMode = this.compatMode;
    \\      n.URL = this.URL;
    \\      n.documentURI = this.documentURI;
    \\      n.readyState = this.readyState;
    \\    }
    \\    return n;
    \\  };
    \\  Node.prototype.replaceChild = function(n, old){
    \\    if (n === null || n === undefined || old === null || old === undefined) throw new TypeError('replaceChild: node is required');
    \\    // Q2b：顺序照规范 —— parent 类型 → node 是 parent 祖先 → child 是不是 parent 的孩子。
    \\    // 这条检查已经在 ensurePreInsertionValidity 里，这里不能再自己先查一遍
    \\    // （WPT 有 5 条就以 "Should check … before checking …" 命名）。
    \\    ensurePreInsertionValidity(this, n, old, true);
    \\    // 自己换自己：规范上仍然是「摘掉再插回」，两条记录，不能什么都不发。
    \\    if (n === old) {
    \\      var si = this.children.indexOf(old);
    \\      if (g.__moNotify) {
    \\        g.__moNotify(this, 'childList', { removed: [old], prev: si > 0 ? this.children[si - 1] : null, next: si + 1 < this.children.length ? this.children[si + 1] : null });
    \\        g.__moNotify(this, 'childList', { added: [old], prev: si > 0 ? this.children[si - 1] : null, next: si + 1 < this.children.length ? this.children[si + 1] : null });
    \\      }
    \\      return old;
    \\    }
    \\    if (n.nodeType === 11) {
    \\      var kids = n.children.slice();
    \\      if (g.__moNotify && kids.length) g.__moNotify(n, 'childList', { removed: kids, prev: null, next: null });
    \\      g.__moMute = (g.__moMute || 0) + 1;
    \\      try {
    \\        n.children.length = 0;
    \\        for (var fi = 0; fi < kids.length; fi++) { kids[fi].parentNode = null; this.insertBefore(kids[fi], old); }
    \\      } finally { g.__moMute--; }
    \\      if (g.__moNotify && kids.length) {
    \\        var oi = this.children.indexOf(old);
    \\        var st = (oi >= kids.length) ? oi - kids.length : 0;
    \\        g.__moNotify(this, 'childList', {
    \\          added: kids,
    \\          prev: st > 0 ? this.children[st - 1] : null,
    \\          next: st + kids.length < this.children.length ? this.children[st + kids.length] : null
    \\        });
    \\      }
    \\      this.removeChild(old);
    \\      return old;
    \\    }
    \\    if (n.parentNode) n.parentNode.removeChild(n);
    \\    var idx = this.children.indexOf(old);
    \\    if (idx < 0) domError('replaceChild: old child lost', 'NOT_FOUND_ERR');
    \\    this.children[idx] = n;
    \\    n.parentNode = this;
    \\    old.parentNode = null;
    \\    __nmTreeDrop(old);
    \\    __nmTreeRefresh(n);
    \\    if (g.__moNotify) g.__moNotify(this, 'childList', {
    \\      added: [n], removed: [old],
    \\      prev: idx > 0 ? this.children[idx - 1] : null,
    \\      next: idx + 1 < this.children.length ? this.children[idx + 1] : null
    \\    });
    \\    this.__syncUp();
    \\    return old;
    \\  };
    \\  // moveBefore：原子移动（不经过 remove），语义上等价于「先摘再插」
    \\  Node.prototype.moveBefore = function(n, ref){
    \\    if (n === ref || n === this) return;
    \\    var p = n.parentNode;
    \\    if (p) {
    \\      var i = p.children.indexOf(n);
    \\      if (i >= 0) p.children.splice(i, 1);
    \\      n.parentNode = null;
    \\    }
    \\    this.insertBefore(n, ref || null);
    \\  };
    \\  // ---- 窗口具名属性访问（Q15 P1+P2）----
    \\  // 规范口径（HTML §7.2.3 supported property names）：
    \\  //   ① 任何元素的 id；② name 属性且局部名属于 {embed, form, img, object}，
    \\  //   以及带嵌套上下文的 {iframe, frame}。a / area / frameset / div / input /
    \\  //   select / textarea 这类一律不认（WPT 的负例就照这个名单列的）。
    \\  // 一条命中给元素本体，多条给「活」HTMLCollection，且 id 命中优先于 name 命中。
    \\  // 只认 window 的关联文档：createHTMLDocument() 造的和 adoptNode 出去的都不算。
    \\  var __NM_NAME_TAGS = { embed: 1, form: 1, img: 1, object: 1, iframe: 1, frame: 1 };
    \\  var __nmCount = {};   // name -> 当前贡献该名字的「已连接」元素数
    \\  var __nmDef = {};     // name -> 1：我们装的是访问器
    \\  var __nmShadow = {};  // name -> 1：内置属性或脚本自己接管了，不再抢
    \\  // 关联文档：WPT 模式下 g.document 是被包过一层的代理，元素 parentNode 摸到的是裸文档，
    \\  // 拿两者做 === 永远不等 —— 必须比 __rawDoc（宿主在包之前存下的那份）。
    \\  function __nmDoc(){ return g.__rawDoc || g.document; }
    \\  function __nmConnected(el){
    \\    var d = __nmDoc();
    \\    if (!d || !el) return false;
    \\    var n = el, guard = 0;
    \\    while (n && guard++ < 100000) {
    \\      if (n.nodeType === 9) return n === d;
    \\      if (n.nodeType === 11 && n.host) { n = n.host; continue; }
    \\      n = n.parentNode;
    \\    }
    \\    return false;
    \\  }
    \\  function __nmNameOk(el){
    \\    var ln = String(el.localName || el.tagName || '').toLowerCase();
    \\    if (!__NM_NAME_TAGS[ln]) return false;
    \\    // 只认 HTML 命名空间：createElementNS(null, 'img') 造的 <img> 不算（WPT 专门测这个）
    \\    return el.namespaceURI === 'http://www.w3.org/1999/xhtml';
    \\  }
    \\  function __nmNamesOf(el){
    \\    var out = [];
    \\    if (!el || el.nodeType !== 1) return out;
    \\    var A = el._attrs || {};
    \\    var idv = A[el.__attrKey('id')];
    \\    if (idv !== undefined && idv !== null && idv !== '') out.push(String(idv));
    \\    var nmv = A[el.__attrKey('name')];
    \\    if (nmv !== undefined && nmv !== null && nmv !== '' && __nmNameOk(el)) {
    \\      var s = String(nmv);
    \\      if (out.indexOf(s) < 0) out.push(s);
    \\    }
    \\    return out;
    \\  }
    \\  // 具名属性挂在「窗口原型」这一层，而不是 window 自己身上：
    \\  //   window(自有：页面的 var / 赋值) → __nmProto(具名属性) → Object.prototype
    \\  // 这样 `var n00 = document.getElementById('n00')` 只在自己身上建一个数据属性，
    \\  // 我们删除具名属性时不会连带把页面的变量一起删掉（MutationObserver 三个文件就是这么被删崩的：42→38、2→0、3→0）。
    \\  var __nmProto = Object.create(Object.getPrototypeOf(g));
    \\  try { Object.setPrototypeOf(g, __nmProto); } catch (e) {}
    \\  var __nmGet = {};
    \\  function __nmInstall(name){
    \\    if (__nmDef[name] || __nmShadow[name]) return;
    \\    // 内置属性（document / location / onload …）或页面已经定义的全局：让位
    \\    if (name in g) { __nmShadow[name] = 1; return; }
    \\    var gfn = function(){ return __nmLookup(name); };
    \\    try {
    \\      Object.defineProperty(__nmProto, name, {
    \\        configurable: true,
    \\        enumerable: false,
    \\        get: gfn,
    \\        set: function(v){
    \\          // 赋值即自我遮蔽：脚本一旦 window.foo = x，就按普通数据属性存到 window 自己身上
    \\          try { Object.defineProperty(g, name, { value: v, writable: true, enumerable: true, configurable: true }); } catch (e) {}
    \\          __nmShadow[name] = 1;
    \\        }
    \\      });
    \\      __nmGet[name] = gfn;
    \\      __nmDef[name] = 1;
    \\    } catch (e) { __nmShadow[name] = 1; }
    \\  }
    \\  function __nmUninstall(name){
    \\    if (!__nmDef[name]) return;
    \\    delete __nmDef[name];
    \\    var gfn = __nmGet[name];
    \\    delete __nmGet[name];
    \\    // 只删「还是我们装的那个 getter」的属性，绝不误删别的东西
    \\    try {
    \\      var d = Object.getOwnPropertyDescriptor(__nmProto, name);
    \\      if (d && d.get === gfn) delete __nmProto[name];
    \\    } catch (e) {}
    \\  }
    \\  function __nmDrop(el){
    \\    var ns = el && el.__nmNames;
    \\    if (!ns) return;
    \\    for (var i = 0; i < ns.length; i++) {
    \\      var n = ns[i];
    \\      if (!__nmCount[n]) continue;
    \\      __nmCount[n]--;
    \\      if (__nmCount[n] <= 0) { delete __nmCount[n]; __nmUninstall(n); }
    \\    }
    \\    el.__nmNames = null;
    \\  }
    \\  function __nmRefresh(el){
    \\    if (!el || el.nodeType !== 1) return;
    \\    __nmDrop(el);
    \\    if (!__nmConnected(el)) return;
    \\    var ns = __nmNamesOf(el);
    \\    if (!ns.length) return;
    \\    el.__nmNames = ns;
    \\    for (var i = 0; i < ns.length; i++) {
    \\      var n = ns[i];
    \\      __nmCount[n] = (__nmCount[n] || 0) + 1;
    \\      if (__nmCount[n] === 1) __nmInstall(n);
    \\    }
    \\  }
    \\  function __nmTreeRefresh(root){
    \\    if (!root) return;
    \\    if (root.nodeType === 1) __nmRefresh(root);
    \\    var ks = root.children || [];
    \\    for (var i = 0; i < ks.length; i++) __nmTreeRefresh(ks[i]);
    \\  }
    \\  function __nmTreeDrop(root){
    \\    if (!root) return;
    \\    if (root.nodeType === 1) __nmDrop(root);
    \\    var ks = root.children || [];
    \\    for (var i = 0; i < ks.length; i++) __nmTreeDrop(ks[i]);
    \\  }
    \\  // 只把 iframe / frame 当成「可导航上下文」优先项。
    \\  // object / embed 虽然在 name 白名单里，但按浏览器实测它们不该抢走整个集合
    \\  // （name-attribute-elements 的 positive 组就含 <object name>，抢了就不是集合了）。
    \\  function __nmNavigableEl(el){
    \\    if (!el || el.nodeType !== 1) return false;
    \\    var ln = String(el.localName || el.tagName || '').toLowerCase();
    \\    return ln === 'iframe' || ln === 'frame';
    \\  }
    \\  // 先序扫一遍关联文档，树序天然成立（栈里倒着压孩子）。
    \\  // 一次扫描同时数 id 命中、name 命中，并记下第一个「可导航上下文」——规范第一步先给它。
    \\  function __nmScan(name){
    \\    var all = [], ids = 0, names = 0, nav = null;
    \\    var d = __nmDoc();
    \\    var root = d && d.documentElement;
    \\    if (!root) return { all: all, ids: ids, names: names, nav: nav };
    \\    var st = [root];
    \\    while (st.length) {
    \\      var n = st.pop();
    \\      if (!n || n.nodeType !== 1) continue;
    \\      var A = n._attrs, hit = false;
    \\      if (A) {
    \\        if (A[n.__attrKey('id')] === name) { ids++; hit = true; }
    \\        if (A[n.__attrKey('name')] === name && __nmNameOk(n)) {
    \\          names++; hit = true;
    \\          if (!nav && __nmNavigableEl(n)) nav = n;
    \\        }
    \\      }
    \\      if (hit) all.push(n);
    \\      var ks = n.children;
    \\      if (ks) for (var i = ks.length - 1; i >= 0; i--) st.push(ks[i]);
    \\    }
    \\    return { all: all, ids: ids, names: names, nav: nav };
    \\  }
    \\  // 口径（照 named-objects / multi-match / nested-context 三个用例反推出来的）：
    \\  //   ① 有「目标名 == name」的可导航上下文 → 直接返回它的 contentWindow（第一个，树序）；
    \\  //   ② 命中总数 0 → undefined；③ 命中总数 1 → 元素本体；④ 其余 → 活 HTMLCollection。
    \\  //   id 与 name 混着命中时也是同一个集合（multi-match 的 div#foo + 两个 img[name=foo] 要 3 条）。
    \\  function __nmLookup(name){
    \\    var r = __nmScan(name);
    \\    if (r.nav) return r.nav.contentWindow;
    \\    if (r.all.length === 0) return undefined;
    \\    if (r.all.length === 1) return r.all[0];
    \\    return listProxy(function(){ return __nmScan(name).all; }, 'html');
    \\  }
    \\  // 解析收尾（宿主调 g.__namedRescan(doc)）与 innerHTML 之类大改后的全量重建
    \\  function __namedRescan(root){
    \\    var d = root || __nmDoc();
    \\    if (!d || !d.documentElement) return;
    \\    var keys = [];
    \\    for (var k0 in __nmDef) keys.push(k0);
    \\    for (var k1 = 0; k1 < keys.length; k1++) __nmUninstall(keys[k1]);
    \\    __nmCount = {};
    \\    // 两趟：先把每个元素身上的旧账清掉，再重新登记。
    \\    // 一趟做不到——__nmRefresh 开头会按 el.__nmNames 递减，而那些名字是「上一轮」的，
    \\    // 在当前这张空账上递减会把刚加上的计数直接抹平（曾经 4 个 name=a 只数出 1 个）。
    \\    var els = [], st = [d.documentElement], guard = 0;
    \\    while (st.length && guard < 200000) {
    \\      guard++;
    \\      var n = st.pop();
    \\      els.push(n);
    \\      var ks = n.children || [];
    \\      for (var i = 0; i < ks.length; i++) st.push(ks[i]);
    \\    }
    \\    for (var j = 0; j < els.length; j++) els[j].__nmNames = null;
    \\    for (var q = 0; q < els.length; q++) __nmRefresh(els[q]);
    \\  }
    \\  // ---- 表单属主：listed form element 的 form 属性（没有表单时是 null，不是 undefined）----
    \\  var __FORM_LISTED = { button:1, input:1, select:1, textarea:1, fieldset:1, output:1, object:1 };
    \\  function __formOwner(el){
    \\    var t = String(el.tagName || '').toLowerCase();
    \\    if (!__FORM_LISTED[t]) return undefined;
    \\    var A = el._attrs || {};
    \\    var fid = A[el.__attrKey('form')];
    \\    if (fid !== undefined && fid !== null && fid !== '') {
    \\      var d = el.ownerDocument || __docOfNode(el);
    \\      if (d && d.getElementById) {
    \\        var f = d.getElementById(String(fid));
    \\        if (f && String(f.tagName).toLowerCase() === 'form') return f;
    \\      }
    \\      return null;
    \\    }
    \\    var p = el.parentNode;
    \\    while (p && p.nodeType === 1) {
    \\      if (String(p.tagName).toLowerCase() === 'form') return p;
    \\      p = p.parentNode;
    \\    }
    \\    return null;
    \\  }
    \\  // 调试钩子（探针用，不进任何 WPT 断言）
    \\  g.__nmRaw = function(){
    \\    var c = {}; for (var k in __nmCount) c[k] = __nmCount[k];
    \\    var d = []; for (var q in __nmDef) d.push(q);
    \\    return JSON.stringify({ count: c, def: d, shadow: __nmShadow });
    \\  };
    \\  g.__nmProbe = function(n){
    \\    var r = __nmScan(String(n));
    \\    var names = [];
    \\    for (var i = 0; i < r.all.length; i++) names.push(String(r.all[i].localName || r.all[i].nodeName));
    \\    return 'all=' + r.all.length + ' ids=' + r.ids + ' names=' + r.names + ' [' + names.join(',') + ']';
    \\  };
    \\  g.__namedRescan = __namedRescan;
    \\  Object.defineProperty(Node.prototype, 'form', {
    \\    get: function(){
    \\      // option 自己不是「可列出元素」，它的 form 取祖先 select 的属主（option-form.html 口径）
    \\      if (asciiLower(this.tagName || '') === 'option') {
    \\        var p = this.parentNode;
    \\        while (p && p.nodeType === 1 && asciiLower(p.tagName || '') !== 'select') p = p.parentNode;
    \\        if (!p || p.nodeType !== 1) return null;
    \\        var sf = __formOwner(p);
    \\        return sf === undefined ? null : sf;
    \\      }
    \\      var f = __formOwner(this); return f === undefined ? null : f;
    \\    },
    \\    configurable: true
    \\  });
    \\  // Q14：HTMLFormElement.elements —— 按「表单属主」收，不只后代（form="" 指过来的兄弟控件也算）
    \\  Object.defineProperty(Node.prototype, 'elements', {
    \\    configurable: true,
    \\    get: function(){
    \\      if (asciiLower(this.tagName || '') !== 'form') return undefined;
    \\      var self = this;
    \\      var d = self.ownerDocument || __docOfNode(self) || self;
    \\      return listProxy(function(){
    \\        return collectBy(d, function(n){
    \\          return n.nodeType === 1 && !!__FORM_LISTED[asciiLower(n.tagName || '')] && __formOwner(n) === self;
    \\        });
    \\      }, 'html');
    \\    }
    \\  });
    \\  Node.prototype.checkValidity = function(){ return __cvaCheck(this, false); };
    \\  Node.prototype.reportValidity = function(){ return __cvaCheck(this, true); };
    \\  // Q14：name / value / required / disabled 的 IDL 反射。StrictMode 下 WPT 直接 el.required = true，
    \\  // 只在 setAttribute 上做事的桩读不回来，namespaced-id 那 4 条就先死在 Array.from(form.elements) 之前。
    \\  Object.defineProperty(Node.prototype, 'name', {
    \\    configurable: true,
    \\    get: function(){
    \\      if (this.nodeType === 10) return this._dn === undefined ? '' : this._dn;
    \\      var A = this._attrs || {}, v = A[this.__attrKey('name')];
    \\      return v === undefined ? '' : String(v);
    \\    },
    \\    set: function(v){ if (this.nodeType === 10) { this._dn = String(v); return; } this.setAttribute('name', v); }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'required', {
    \\    configurable: true,
    \\    get: function(){ return __boolReflect(this, 'required'); },
    \\    set: function(v){ __boolReflectSet(this, 'required', v); }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'disabled', {
    \\    configurable: true,
    \\    get: function(){ return __boolReflect(this, 'disabled'); },
    \\    set: function(v){ __boolReflectSet(this, 'disabled', v); }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'value', {
    \\    configurable: true,
    \\    get: function(){ return __ctValueOf(this); },
    \\    set: function(v){
    \\      // Q16：内容属性存原样（规范口径：value 属性只是默认值，净化发生在 IDL 读取时）。
    \\      // textarea 例外：它的 value 就是文本内容，写 textContent。
    \\      if (asciiLower(this.tagName || '') === 'textarea') { this.textContent = (v === null || v === undefined) ? '' : String(v); return; }
    \\      this.setAttribute('value', v === null ? '' : String(v));
    \\    }
    \\  });
    \\  // Q14：FormData 的最小实现（namespaced-id 用例只要 new FormData(form).has(name)）
    \\  function __formDataPairs(form){
    \\    var out = [];
    \\    if (!form || form.nodeType !== 1) return out;
    \\    var els = form.elements;
    \\    if (!els) return out;
    \\    for (var i = 0; i < els.length; i++) {
    \\      var el = els[i];
    \\      if (__hasAttr(el, 'disabled')) continue;
    \\      if (asciiLower(el.tagName || '') === 'fieldset') continue;
    \\      var nm = el.name;
    \\      if (!nm) continue;
    \\      var A = el._attrs || {}, ty = asciiLower(A[el.__attrKey('type')] || '');
    \\      if ((ty === 'checkbox' || ty === 'radio') && !__hasAttr(el, 'checked')) continue;
    \\      out.push([String(nm), String(el.value === undefined ? '' : el.value)]);
    \\    }
    \\    return out;
    \\  }
    \\  g.FormData = function FormData(form){ this._p = __formDataPairs(form); };
    \\  g.FormData.prototype.has = function(n){ var k = String(n); for (var i = 0; i < this._p.length; i++) if (this._p[i][0] === k) return true; return false; };
    \\  g.FormData.prototype.get = function(n){ var k = String(n); for (var i = 0; i < this._p.length; i++) if (this._p[i][0] === k) return this._p[i][1]; return null; };
    \\  g.FormData.prototype.getAll = function(n){ var k = String(n), o = []; for (var i = 0; i < this._p.length; i++) if (this._p[i][0] === k) o.push(this._p[i][1]); return o; };
    \\  g.FormData.prototype.append = function(n, v){ this._p.push([String(n), String(v)]); };
    \\  g.FormData.prototype.delete = function(n){ var k = String(n), o = []; for (var i = 0; i < this._p.length; i++) if (this._p[i][0] !== k) o.push(this._p[i]); this._p = o; };
    \\  g.FormData.prototype.set = function(n, v){ var k = String(n), o = []; for (var i = 0; i < this._p.length; i++) if (this._p[i][0] !== k) o.push(this._p[i]); o.push([k, String(v)]); this._p = o; };
    \\  g.FormData.prototype.entries = function(){
    \\    var p = this._p, i = 0;
    \\    return { next: function(){ return i < p.length ? { value: [p[i][0], p[i][1]], done: false } : { value: undefined, done: true }; } };
    \\  };
    \\  g.FormData.prototype.forEach = function(cb, thisArg){ for (var i = 0; i < this._p.length; i++) cb.call(thisArg, this._p[i][1], this._p[i][0], this); };
    \\  if (g.Symbol && g.Symbol.iterator) g.FormData.prototype[g.Symbol.iterator] = g.FormData.prototype.entries;
    \\  // ---- Q16：约束校验（ValidityState / willValidate / checkValidity / reportValidity / setCustomValidity）----
    \\  // 三条口径按用例反推（写进文档 §28）：
    \\  // 1) 11 个「suffering from」标志与是否候选无关：disabled / readonly 的控件照样报 patternMismatch、rangeOverflow；
    \\  //    只有 checkValidity()/reportValidity()/:invalid 才看候选资格（barred 一律视为通过、不派 invalid）。
    \\  // 2) 内容属性存原样，IDL 的 value 按 type 净化（日期 / 数字 / 邮件）。用例正是靠这条把 value="2000/01/01" 判成空值。
    \\  // 3) tooLong / tooShort 恒为 false：规范要求「用户真的编辑过」，用例里 focus + 改值伪造的 dirty 不算。
    \\  var __CT_TEXT = { text: 1, search: 1, tel: 1, url: 1, email: 1, password: 1 };
    \\  var __CT_DATEISH = { date: 1, month: 1, week: 1, time: 1, 'datetime-local': 1, number: 1, range: 1 };
    \\  var __CT_FLAGS = ['valueMissing', 'typeMismatch', 'patternMismatch', 'tooLong', 'tooShort',
    \\                    'rangeUnderflow', 'rangeOverflow', 'stepMismatch', 'badInput', 'customError', 'valid'];
    \\  function __ctTrim(s){ return String(s).replace(/^[\s\uFEFF]+/, '').replace(/[\s\uFEFF]+$/, ''); }
    \\  function __ctTag(el){ return asciiLower(el.tagName || ''); }
    \\  function __ctType(el){ return __ctTag(el) === 'input' ? String(el.type === undefined ? 'text' : el.type).toLowerCase() : ''; }
    \\  function __ctAttr(el, n){ var A = el._attrs; if (!A) return null; var v = A[el.__attrKey(n)]; return (v === undefined || v === null) ? null : String(v); }
    \\  function __ctNum(s){
    \\    if (s === null) return null;
    \\    var t = __ctTrim(s);
    \\    if (!/^-?(\d+(\.\d+)?|\.\d+)([eE][-+]?\d+)?$/.test(t)) return null;
    \\    var n = Number(t);
    \\    return isFinite(n) ? n : null;
    \\  }
    \\  // 日期类只认 ISO 写法；返回可比较整数（date=天，month=月序，week=周序，time=秒，datetime-local=秒）
    \\  function __ctDateVal(ty, s){
    \\    if (s === null || s === undefined) return null;
    \\    var t = __ctTrim(s);
    \\    if (t === '') return null;
    \\    if (ty === 'number' || ty === 'range') return __ctNum(t);
    \\    var m;
    \\    if (ty === 'week') {
    \\      m = /^(\d{4,})-W(\d\d)$/.exec(t);
    \\      if (!m) return null;
    \\      var wy = Number(m[1]), wwk = Number(m[2]);
    \\      if (wwk < 1 || wwk > 53) return null;
    \\      return wy * 53 + (wwk - 1);
    \\    }
    \\    if (ty === 'date' || ty === 'month') {
    \\      m = /^(\d{4,})-(\d\d)(?:-(\d\d))?$/.exec(t);
    \\      if (!m) return null;
    \\      var y = Number(m[1]), mo = Number(m[2]);
    \\      if (ty === 'date') {
    \\        if (m[3] === undefined) return null;
    \\        var d = Number(m[3]);
    \\        if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
    \\        var ms = Date.UTC(y, mo - 1, d);
    \\        var dt = new Date(ms);
    \\        if (dt.getUTCFullYear() !== y || dt.getUTCMonth() !== mo - 1 || dt.getUTCDate() !== d) return null;
    \\        return Math.floor(ms / 86400000);
    \\      }
    \\      if (ty === 'month') {
    \\        if (m[3] !== undefined) return null;
    \\        if (mo < 1 || mo > 12) return null;
    \\        return y * 12 + (mo - 1);
    \\      }
    \\      if (m[4] === undefined) return null;
    \\      var wk = Number(m[4]);
    \\      if (wk < 1 || wk > 53) return null;
    \\      return y * 53 + (wk - 1);
    \\    }
    \\    if (ty === 'time') {
    \\      m = /^(\d\d):(\d\d)(?::(\d\d)(?:\.(\d{1,3}))?)?$/.exec(t);
    \\      if (!m) return null;
    \\      var hh = Number(m[1]), mi = Number(m[2]);
    \\      var ss = m[3] === undefined ? 0 : Number(m[3]);
    \\      if (hh > 23 || mi > 59 || ss > 59) return null;
    \\      var msPart = (m[4] === undefined) ? 0 : Number((m[4] + '00').substring(0, 3));
    \\      return hh * 3600 + mi * 60 + ss + msPart / 1000;
    \\    }
    \\    m = /^(\d{4,})-(\d\d)-(\d\d)[T ](\d\d):(\d\d)(?::(\d\d)(?:\.(\d{1,3}))?)?$/.exec(t);
    \\    if (!m) return null;
    \\    var dv = __ctDateVal('date', m[1] + '-' + m[2] + '-' + m[3]);
    \\    if (dv === null) return null;
    \\    var tv = __ctDateVal('time', m[4] + ':' + m[5] + (m[6] === undefined ? '' : ':' + m[6]) + (m[7] === undefined ? '' : '.' + m[7]));
    \\    if (tv === null) return null;
    \\    return dv * 86400 + tv;
    \\  }
    \\  function __ctValueOf(el){
    \\    var t = __ctTag(el);
    \\    if (t === 'textarea') return String(el.textContent === undefined || el.textContent === null ? '' : el.textContent);
    \\    if (t === 'select') return __selectValue(el);
    \\    if (t === 'option') return __optValue(el);
    \\    if (t !== 'input') { var a0 = __ctAttr(el, 'value'); return a0 === null ? '' : a0; }
    \\    var raw = __ctAttr(el, 'value');
    \\    if (raw === null) raw = '';
    \\    var ty = __ctType(el);
    \\    if (ty === 'file') return '';
    \\    if (__CT_DATEISH[ty]) return (raw === '' || __ctDateVal(ty, raw) === null) ? '' : __ctTrim(raw);
    \\    if (ty === 'email' || ty === 'url') return raw.replace(/[\r\n]/g, '');
    \\    return raw;
    \\  }
    \\  function __ctEmailOk(v, multi){
    \\    var one = function(x){
    \\      var s = __ctTrim(x);
    \\      if (s === '' || s.indexOf(',') >= 0) return false;
    \\      if (s.indexOf('@') <= 0) return false;
    \\      return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(s);
    \\    };
    \\    if (multi) {
    \\      var parts = String(v).split(',');
    \\      for (var i = 0; i < parts.length; i++) { if (__ctTrim(parts[i]) === '') continue; if (!one(parts[i])) return false; }
    \\      return true;
    \\    }
    \\    return String(v).indexOf(',') < 0 && one(v);
    \\  }
    \\  function __ctUrlOk(v){
    \\    var s = __ctTrim(v);
    \\    if (s === '') return false;
    \\    if (!/^[a-zA-Z][a-zA-Z0-9+.\-]*:/.test(s)) return false;
    \\    if (/[\s]/.test(s)) return false;
    \\    return true;
    \\  }
    \\  // pattern 合法性：两条都要过，任何一条不过就「整个 pattern 被忽略」（用例口径）
    \\  // 1) pattern 单独编译必须成功 —— `a)(b` 这种拼到 `^(?:)$` 里会变合法，单编才判得出；
    \\  // 2) v 模式里字符类内的 `(`、`)`、`{`、`}`、`|`、`/` 必须转义，u 模式却放行，只能自己查。
    \\  function __ctPatternLegal(p){
    \\    var s = String(p);
    \\    try { new RegExp(s, 'u'); } catch (e) { return false; }
    \\    var inClass = false, i = 0;
    \\    while (i < s.length) {
    \\      var c = s.charAt(i);
    \\      if (c === '\\') { i += 2; continue; }
    \\      if (c === '[' && !inClass) { inClass = true; i++; continue; }
    \\      if (c === ']' && inClass) { inClass = false; i++; continue; }
    \\      if (inClass && '(){}|/'.indexOf(c) >= 0) return false;
    \\      i++;
    \\    }
    \\    return true;
    \\  }
    \\  function __ctCompile(p){
    \\    var body = '^(?:' + String(p) + ')$';
    \\    try { return new RegExp(body, 'u'); } catch (e1) {}
    \\    try { return new RegExp(body, 'v'); } catch (e2) {}
    \\    try { return new RegExp(body); } catch (e3) {}
    \\    return null;
    \\  }
    \\  // radio 的「组」＝同 name（None 时只有自己）+ 同表单属主。缺 name 的 radio 自成一组。
    \\  function __ctRadioGroup(el){
    \\    var nm = __ctAttr(el, 'name');
    \\    if (nm === null) return [el];
    \\    var d = el.ownerDocument || __docOfNode(el);
    \\    if (!d || !d.getElementById) return [el];
    \\    var f = __formOwner(el);
    \\    var self = __ctRadioGroupRaw(d, f, nm, el);
    \\    return self;
    \\  }
    \\  function __ctRadioGroupRaw(d, f, nm, el){
    \\    var out = collectBy(d, function(n){
    \\      if (n.nodeType !== 1 || asciiLower(n.tagName || '') !== 'input') return false;
    \\      if (String(n.type === undefined ? '' : n.type).toLowerCase() !== 'radio') return false;
    \\      if (__ctAttr(n, 'name') !== nm) return false;
    \\      return __formOwner(n) === f;
    \\    });
    \\    // 克隆 / 游离控件不在文档里，收不到自己 —— 至少算「自己一组」
    \\    var has = false;
    \\    for (var i = 0; i < out.length; i++) if (out[i] === el) { has = true; break; }
    \\    if (!has && el) out.push(el);
    \\    return out;
    \\  }
    \\  function __ctRadioChecked(el){
    \\    var all = __ctRadioGroup(el);
    \\    for (var i = 0; i < all.length; i++) if (__hasAttr(all[i], 'checked')) return true;
    \\    return false;
    \\  }
    \\  // step 取值：缺省按类型（time / datetime-local 是 60 秒，其余 1），`any` 表示不校验
    \\  // 把十进制字符串拆成「整数尾数 × 10^exp」，用于精确整除判定（BigInt）。
    \\  function __ctDecParts(s){
    \\    s = __ctTrim(s);
    \\    var m = /^([+-]?)(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?$/.exec(s);
    \\    if (!m) return null;
    \\    var ip = m[2] || '', fp = m[3] || '';
    \\    if (ip === '' && fp === '') return null;
    \\    var big = BigInt((ip + fp) === '' ? '0' : (ip + fp));
    \\    if (m[1] === '-') big = -big;
    \\    var exp = (m[4] ? Number(m[4]) : 0) - fp.length;
    \\    return { n: big, e: exp };
    \\  }
    \\  function __ctPow10(k){
    \\    var r = BigInt(1), ten = BigInt(10);
    \\    for (var i = 0; i < k; i++) r = r * ten;
    \\    return r;
    \\  }
    \\  // 值 / step 是不是整数（不整除就是不匹配）。返回 null 表示解析不出来。
    \\  function __ctExactMultiple(vs, ss){
    \\    var a = __ctDecParts(vs), b = __ctDecParts(ss);
    \\    if (!a || !b) return null;
    \\    if (b.n === BigInt(0)) return null;
    \\    var num = a.n, den = b.n;
    \\    if (den < BigInt(0)) den = -den;
    \\    var e = a.e - b.e;
    \\    if (e >= 0) num = num * __ctPow10(e);
    \\    else den = den * __ctPow10(-e);
    \\    return (num % den) === BigInt(0);
    \\  }
    \\  function __ctStepOf(el, ty){
    \\    var raw = __ctAttr(el, 'step');
    \\    var dflt = (ty === 'time' || ty === 'datetime-local') ? 60 : 1;
    \\    if (raw === null) return dflt;
    \\    var s = __ctTrim(raw).toLowerCase();
    \\    if (s === 'any') return null;
    \\    var n = __ctNum(s);
    \\    return (n === null || !(n > 0)) ? dflt : n;
    \\  }
    \\  function __ctState(el){
    \\    var st = { valueMissing: false, typeMismatch: false, patternMismatch: false, tooLong: false, tooShort: false,
    \\               rangeUnderflow: false, rangeOverflow: false, stepMismatch: false, badInput: false, customError: false,
    \\               valid: true };
    \\    var t = __ctTag(el);
    \\    if (el.__ctMsg) st.customError = true;
    \\    if (t !== 'input' && t !== 'select' && t !== 'textarea') { st.valid = !st.customError; return st; }
    \\    var ty = __ctType(el);
    \\    var v = __ctValueOf(el);
    \\    if (t === 'input' && ty === 'radio') {
    \\      // Q18：radio 的 valueMissing 是组级的 —— 组里任意一个带 required（哪怕它自己 disabled）、
    \\      // 且全组没人 checked，则**组内每个成员**都报 true。
    \\      var rg = __ctRadioGroup(el), rgReq = false, rgChecked = false;
    \\      for (var ri = 0; ri < rg.length; ri++) {
    \\        if (__hasAttr(rg[ri], 'required')) rgReq = true;
    \\        if (__hasAttr(rg[ri], 'checked')) rgChecked = true;
    \\      }
    \\      st.valueMissing = rgReq && !rgChecked;
    \\    } else if (__hasAttr(el, 'required')) {
    \\      if (t === 'input' && ty === 'checkbox') st.valueMissing = !__hasAttr(el, 'checked');
    \\      else if (t === 'input' && ty === 'file') st.valueMissing = !(el.files && el.files.length);
    \\      else st.valueMissing = (v === '');
    \\      // Q16：disabled / readonly 的文本框 valueMissing 报 false（required 只对可变控件生效）；
    \\      // radio 组是例外——组里那个 required 的 radio 自己被 disable 时，也照报 missing。
    \\      if (st.valueMissing && ty !== 'radio' && t !== 'select' && ty !== 'checkbox' && ty !== 'file' &&
    \\          __ctBarred(el)) st.valueMissing = false;
    \\    }
    \\    if (v !== '') {
    \\      if (ty === 'email') st.typeMismatch = !__ctEmailOk(v, __hasAttr(el, 'multiple'));
    \\      else if (ty === 'url') st.typeMismatch = !__ctUrlOk(v);
    \\      if (__CT_TEXT[ty]) {
    \\        var pat = __ctAttr(el, 'pattern');
    \\        if (pat !== null && __ctPatternLegal(pat)) {
    \\          var re = __ctCompile(pat);
    \\          if (re) {
    \\            var vals = (ty === 'email' && __hasAttr(el, 'multiple')) ? String(v).split(',') : [v];
    \\            for (var i = 0; i < vals.length; i++) {
    \\              var one = __ctTrim(vals[i]);
    \\              if (one === '') continue;
    \\              if (!re.test(one)) { st.patternMismatch = true; break; }
    \\            }
    \\          }
    \\        }
    \\      }
    \\      if (__CT_DATEISH[ty]) {
    \\        var pv = __ctDateVal(ty, v);
    \\        if (pv === null) {
    \\          if (ty === 'number' || ty === 'range') st.badInput = true;
    \\        } else {
    \\          var mn = __ctDateVal(ty, __ctAttr(el, 'min'));
    \\          var mx = __ctDateVal(ty, __ctAttr(el, 'max'));
    \\          // Q18：min > max 是「绕回来的区间」[min, ∞) ∪ (-∞, max]，
    \\          // 落在 (max, min) 之间同时算 overflow 与 underflow（两个 time 用例都这么期望）
    \\          if (mn !== null && mx !== null && mn > mx) {
    \\            if (pv > mx && pv < mn) { st.rangeOverflow = true; st.rangeUnderflow = true; }
    \\            mn = null; mx = null;
    \\            if (st.rangeOverflow) { /* 已判完，下面不再覆盖 */ }
    \\          }
    \\          if (mn !== null && pv < mn) st.rangeUnderflow = true;
    \\          if (mx !== null && pv > mx) st.rangeOverflow = true;
    \\          var stp = __ctStepOf(el, ty);
    \\          if (stp) {
    \\            if (mn === null) {
    \\              // 没有 min：基准就是该类型的整数原点（我们的 __ctDateVal 已经以它为 0）。
    \\              var ex = __ctExactMultiple(String(pv), String(stp));
    \\              if (ex === null) {
    \\                var q0 = pv / stp;
    \\                if (Math.abs(q0 - Math.round(q0)) > 1e-9) st.stepMismatch = true;
    \\              } else if (!ex) st.stepMismatch = true;
    \\            } else {
    \\              // 有 min：基准偏移，先按浮点判（§28-7 里留着的记账项）。
    \\              var q = (pv - mn) / stp;
    \\              if (Math.abs(q - Math.round(q)) > 1e-9) st.stepMismatch = true;
    \\            }
    \\          }
    \\        }
    \\      }
    \\    }
    \\    st.valid = !(st.valueMissing || st.typeMismatch || st.patternMismatch || st.tooLong || st.tooShort ||
    \\                 st.rangeUnderflow || st.rangeOverflow || st.stepMismatch || st.badInput || st.customError);
    \\    return st;
    \\  }
    \\  function __ctCandidate(el){
    \\    var t = __ctTag(el);
    \\    if (t === 'input') {
    \\      var ty = __ctType(el);
    \\      return !(ty === 'hidden' || ty === 'button' || ty === 'reset');
    \\    }
    \\    if (t === 'button') {
    \\      var braw = __ctAttr(el, 'type');
    \\      var bt = asciiLower(braw === null ? '' : braw);
    \\      return !(bt === 'button' || bt === 'reset');
    \\    }
    \\    return t === 'select' || t === 'textarea';
    \\  }
    \\  function __ctBarred(el){
    \\    if (!__ctCandidate(el)) return true;
    \\    if (__hasAttr(el, 'disabled')) return true;
    \\    if (__hasAttr(el, 'readonly')) return true;
    \\    var p = el.parentNode, firstLegend = null;
    \\    while (p && p.nodeType === 1) {
    \\      var pt = asciiLower(p.tagName || '');
    \\      if (pt === 'datalist') return true;
    \\      // Q18：disabled 的 fieldset 会禁用它所有后代控件；第一个 legend 里的除外。
    \\      if (pt === 'fieldset' && __hasAttr(p, 'disabled')) {
    \\        firstLegend = null;
    \\        for (var i = 0; i < p.children.length; i++) {
    \\          var c = p.children[i];
    \\          if (c.nodeType === 1 && asciiLower(c.tagName || '') === 'legend') { firstLegend = c; break; }
    \\        }
    \\        var inFirst = false, q = el;
    \\        while (q && q.nodeType === 1) { if (q === firstLegend) { inFirst = true; break; } q = q.parentNode; }
    \\        if (!inFirst) return true;
    \\      }
    \\      p = p.parentNode;
    \\    }
    \\    return false;
    \\  }
    \\  function __ctInvalid(el){ return !__ctBarred(el) && !__ctState(el).valid; }
    \\  function __ctFireInvalid(el){
    \\    try { el.dispatchEvent(new g.Event('invalid', { bubbles: false, cancelable: true })); } catch (e) {}
    \\  }
    \\  function __cvaCollect(root){
    \\    var out = [];
    \\    (function w(n){
    \\      for (var i = 0; i < n.children.length; i++) {
    \\        var c = n.children[i];
    \\        if (c.nodeType !== 1) continue;
    \\        if (__ctCandidate(c)) out.push(c);
    \\        w(c);
    \\      }
    \\    })(root);
    \\    return out;
    \\  }
    \\  function __cvaCheck(root, report){
    \\    var t = __ctTag(root);
    \\    if (t === 'form') {
    \\      var ok = true, els = root.elements;
    \\      if (els) for (var i = 0; i < els.length; i++) {
    \\        if (__ctInvalid(els[i])) { ok = false; __ctFireInvalid(els[i]); }
    \\      }
    \\      return ok;
    \\    }
    \\    if (t === 'fieldset') {
    \\      var ok2 = true, els2 = __cvaCollect(root);
    \\      for (var j = 0; j < els2.length; j++) if (__ctInvalid(els2[j])) { ok2 = false; __ctFireInvalid(els2[j]); }
    \\      return ok2;
    \\    }
    \\    if (__ctBarred(root)) return true;
    \\    if (__ctState(root).valid) return true;
    \\    __ctFireInvalid(root);
    \\    return false;
    \\  }
    \\  g.ValidityState = function ValidityState(){};
    \\  Object.defineProperty(Node.prototype, 'validity', {
    \\    configurable: true,
    \\    get: function(){
    \\      if (!this || this.nodeType !== 1) return undefined;
    \\      var el = this;
    \\      if (!el.__ctVal) {
    \\        var o = {};
    \\        for (var i = 0; i < __CT_FLAGS.length; i++) {
    \\          (function(f){
    \\            Object.defineProperty(o, f, { enumerable: true, configurable: true, get: function(){ return __ctState(el)[f]; } });
    \\          })(__CT_FLAGS[i]);
    \\        }
    \\        try { if (g.ValidityState && g.ValidityState.prototype) Object.setPrototypeOf(o, g.ValidityState.prototype); } catch (e) {}
    \\        el.__ctVal = o;
    \\      }
    \\      return el.__ctVal;
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'willValidate', {
    \\    configurable: true,
    \\    get: function(){ return (this && this.nodeType === 1) ? !__ctBarred(this) : false; }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'validationMessage', {
    \\    configurable: true,
    \\    get: function(){
    \\      if (!this || this.nodeType !== 1) return '';
    \\      if (__ctBarred(this)) return '';
    \\      return this.__ctMsg ? String(this.__ctMsg) : '';
    \\    }
    \\  });
    \\  Node.prototype.setCustomValidity = function(m){ this.__ctMsg = (m === undefined || m === null) ? '' : String(m); };
    \\  // 约束相关属性反射：pattern / min / max / step（字符串）、maxLength / minLength（数字，缺省 -1）、
    \\  // readOnly / multiple / checked（布尔）。用例直接写 el.maxLength = "4" 这种 IDL 赋值，只认 setAttribute 会漏。
    \\  function __strAttrGet(el, n){ var v = __ctAttr(el, n); return v === null ? '' : v; }
    \\  function __strAttrSet(el, n, v){
    \\    if (v === null || v === undefined) { if (el.removeAttribute) el.removeAttribute(n); return; }
    \\    el.setAttribute(n, String(v));
    \\  }
    \\  function __ctLongReflect(name, attr){
    \\    Object.defineProperty(Node.prototype, name, {
    \\      configurable: true,
    \\      get: function(){ var v = __ctAttr(this, attr); if (v === null) return -1; var tv = __ctTrim(v); return /^-?\d+$/.test(tv) ? Number(tv) : -1; },
    \\      set: function(v){
    \\        if (v === null || v === undefined || v === '') { if (this.removeAttribute) this.removeAttribute(attr); return; }
    \\        var n = Number(v);
    \\        if (!isFinite(n)) return;
    \\        this.setAttribute(attr, String(Math.trunc(n)));
    \\      }
    \\    });
    \\  }
    \\  __ctLongReflect('maxLength', 'maxlength');
    \\  __ctLongReflect('minLength', 'minlength');
    \\  Object.defineProperty(Node.prototype, 'pattern', { configurable: true, get: function(){ return __strAttrGet(this, 'pattern'); }, set: function(v){ __strAttrSet(this, 'pattern', v); } });
    \\  Object.defineProperty(Node.prototype, 'min', { configurable: true, get: function(){ return __strAttrGet(this, 'min'); }, set: function(v){ __strAttrSet(this, 'min', v); } });
    \\  Object.defineProperty(Node.prototype, 'max', { configurable: true, get: function(){ return __strAttrGet(this, 'max'); }, set: function(v){ __strAttrSet(this, 'max', v); } });
    \\  Object.defineProperty(Node.prototype, 'step', { configurable: true, get: function(){ return __strAttrGet(this, 'step'); }, set: function(v){ __strAttrSet(this, 'step', v); } });
    \\  Object.defineProperty(Node.prototype, 'readOnly', { configurable: true, get: function(){ return __boolReflect(this, 'readonly'); }, set: function(v){ __boolReflectSet(this, 'readonly', v); } });
    \\  Object.defineProperty(Node.prototype, 'multiple', { configurable: true, get: function(){ return __boolReflect(this, 'multiple'); }, set: function(v){ __boolReflectSet(this, 'multiple', v); } });
    \\  Object.defineProperty(Node.prototype, 'checked', { configurable: true, get: function(){ return __boolReflect(this, 'checked'); }, set: function(v){ __boolReflectSet(this, 'checked', v); } });
    \\  try {
    \\    Object.defineProperty(g.ValidityState.prototype, Symbol.toStringTag, { value: 'ValidityState', configurable: true });
    \\  } catch (e) {}
    \\  // ---- Q16 附带：option / select 的最小 IDL（the-option-element 那 19 个文件要的就是这些）----
    \\  function __optionsOf(sel){
    \\    var out = [];
    \\    (function w(n){
    \\      for (var i = 0; i < n.children.length; i++) {
    \\        var c = n.children[i];
    \\        if (c.nodeType !== 1) continue;
    \\        if (asciiLower(c.tagName || '') === 'option') out.push(c);
    \\        w(c);
    \\      }
    \\    })(sel);
    \\    return out;
    \\  }
    \\  // Q18：option 的 selectedness 与 defaultSelected 分开。
    \\  //   - 内容属性 selected 变化时，只要没脏，就把 selectedness 同步成属性值；
    \\  //   - `selected` 的 IDL 写一次就置脏，此后属性怎么变都不再影响它。
    \\  function __optSelOf(o){
    \\    if (o.__optDirty) return !!o.__optSel;
    \\    if (o.__optSel === undefined) return __hasAttr(o, 'selected');
    \\    return !!o.__optSel;
    \\  }
    \\  function __optSetSel(o, v){
    \\    v = !!v;
    \\    o.__optSel = v;
    \\    o.__optDirty = true;
    \\    if (!v) return;
    \\    // 单选 select：设一个就把同组的其它收掉
    \\    var s = o.parentNode;
    \\    while (s && s.nodeType === 1 && asciiLower(s.tagName || '') !== 'select') s = s.parentNode;
    \\    if (s && s.nodeType === 1 && !__hasAttr(s, 'multiple')) {
    \\      var list = __optionsOf(s);
    \\      for (var i = 0; i < list.length; i++) {
    \\        if (list[i] !== o) { list[i].__optSel = false; list[i].__optDirty = true; }
    \\      }
    \\    }
    \\  }
    \\  function __optIndexOf(o){
    \\    var s = o.parentNode;
    \\    while (s && s.nodeType === 1 && asciiLower(s.tagName || '') !== 'select') s = s.parentNode;
    \\    if (!s || s.nodeType !== 1) return 0;
    \\    var list = __optionsOf(s);
    \\    for (var i = 0; i < list.length; i++) if (list[i] === o) return i;
    \\    return 0;
    \\  }
    \\  Object.defineProperty(Node.prototype, 'options', {
    \\    configurable: true,
    \\    get: function(){
    \\      if (asciiLower(this.tagName || '') !== 'select') return undefined;
    \\      var self = this;
    \\      return listProxy(function(){ return __optionsOf(self); }, 'html');
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'text', {
    \\    configurable: true,
    \\    get: function(){
    \\      var t = asciiLower(this.tagName || '');
    \\      if (t !== 'option') return undefined;
    \\      return __ctOptionText(this);
    \\    },
    \\    set: function(v){
    \\      if (asciiLower(this.tagName || '') !== 'option') return;
    \\      // 规范口径：这是「替换全部孩子」，不是改老文本节点的值 —— 用例会拿旧节点判 isConnected
    \\      var s = (v === null || v === undefined) ? '' : String(v);
    \\      var kids = this.children ? this.children.slice() : [];
    \\      for (var i = 0; i < kids.length; i++) this.removeChild(kids[i]);
    \\      if (s !== '') this.appendChild(doc.createTextNode(s));
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'label', {
    \\    configurable: true,
    \\    get: function(){
    \\      var a = __ctAttr(this, 'label');
    \\      if (a !== null) return a;
    \\      return __ctOptionText(this);
    \\    },
    \\    set: function(v){ __strAttrSet(this, 'label', v); }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'defaultSelected', {
    \\    configurable: true,
    \\    get: function(){ return __hasAttr(this, 'selected'); },
    \\    set: function(v){ __boolReflectSet(this, 'selected', v); }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'selected', {
    \\    configurable: true,
    \\    get: function(){ return __optSelOf(this); },
    \\    set: function(v){ __optSetSel(this, v); }
    \\  });
    \\  // Q18：click() 的最小实现 —— 派发 click 事件 + checkbox/radio 的激活行为（打勾/取消）。
    \\  if (!Node.prototype.click) {
    \\    Node.prototype.click = function(){
    \\      var t = asciiLower(this.tagName || ''), ty = __ctType(this);
    \\      try { this.dispatchEvent(new g.MouseEvent('click', { bubbles: true, cancelable: true, view: g })); } catch (e) {}
    \\      if (t === 'input' && (ty === 'checkbox' || ty === 'radio')) {
    \\        if (ty === 'radio') {
    \\          if (!__hasAttr(this, 'checked')) {
    \\            var rg = __ctRadioGroup(this);
    \\            for (var i = 0; i < rg.length; i++) if (rg[i] !== this) rg[i].removeAttribute('checked');
    \\            this.setAttribute('checked', '');
    \\          }
    \\        } else if (__hasAttr(this, 'checked')) this.removeAttribute('checked');
    \\        else this.setAttribute('checked', '');
    \\        try { this.dispatchEvent(new g.Event('input', { bubbles: true })); } catch (e) {}
    \\        try { this.dispatchEvent(new g.Event('change', { bubbles: true })); } catch (e) {}
    \\      }
    \\    };
    \\  }
    \\  Object.defineProperty(Node.prototype, 'index', {
    \\    configurable: true,
    \\    get: function(){ return asciiLower(this.tagName || '') === 'option' ? __optIndexOf(this) : undefined; }
    \\  });
    \\  // select.add(option[, before])：动态追加选项的唯一入口（用例与真实站点都在用）
    \\  var __nodeAdd = Node.prototype.add;
    \\  Node.prototype.add = function(item, before){
    \\    if (asciiLower(this.tagName || '') !== 'select') {
    \\      if (typeof __nodeAdd === 'function') return __nodeAdd.call(this, item, before);
    \\      return undefined;
    \\    }
    \\    if (before === undefined || before === null) { this.appendChild(item); return; }
    \\    this.insertBefore(item, before);
    \\  };
    \\  Object.defineProperty(Node.prototype, 'defaultValue', {
    \\    configurable: true,
    \\    get: function(){
    \\      var t = asciiLower(this.tagName || '');
    \\      if (t === 'textarea') { var v = this.textContent; return (v === undefined || v === null) ? '' : String(v); }
    \\      var a = __ctAttr(this, 'value');
    \\      return a === null ? '' : a;
    \\    },
    \\    set: function(v){
    \\      var t = asciiLower(this.tagName || '');
    \\      if (t === 'textarea') { this.textContent = (v === null || v === undefined) ? '' : String(v); return; }
    \\      this.setAttribute('value', v === null ? '' : String(v));
    \\    }
    \\  });
    \\  g.Option = function Option(text, value, defaultSelected, selected){
    \\    var el = doc.createElement('option');
    \\    if (text !== undefined) el.textContent = String(text);
    \\    if (value !== undefined) el.setAttribute('value', String(value));
    \\    // defaultSelected 落内容属性（会顺手把 selectedness 同步成 true）；
    \\    // 然后 selected 参数覆盖「当前选中态」——false 时连脏位一起清掉，保持「属性还能继续驱动」。
    \\    if (defaultSelected) el.setAttribute('selected', '');
    \\    if (selected) el.__optSel = true;
    \\    else { el.__optSel = false; el.__optDirty = false; }
    \\    return el;
    \\  };
    \\  g.__ctProbe = function(el){ var s = __ctState(el); return JSON.stringify({ type: __ctType(el), value: __ctValueOf(el), barred: __ctBarred(el), state: s }); };
    \\  // ---- 焦点：activeElement / :focus / :focus-within / focus()|blur() 与 focus|blur|focusin|focusout 事件 ----
    \\  function __docOfNode(n){
    \\    var p = n;
    \\    while (p && p.nodeType !== 9) p = p.parentNode;
    \\    return p || null;
    \\  }
    \\  function __hasAttr(el, name){
    \\    var A = el._attrs;
    \\    if (!A) return false;
    \\    return A[el.__attrKey(name)] !== undefined;
    \\  }
    \\  function __hiddenByStyle(el){
    \\    // 内联样式粗判：display:none / visibility:hidden 的元素及其子树不可聚焦。
    \\    // 不去问 litehtml 的计算样式：焦点判定要跟「这一帧的排版结果」对齐，
    \\    // 而 __focusFixup 正好在帧末跑，问一次要跨 C ABI 回跳，成本比这高得多。
    \\    // 先问排版层的真值：`:has(button){display:none}` 这种「靠样式变 inert」只有计算样式知道，
    \\    // 内联 _styleStore 里根本没有这条规则（WPT 的 inert_when_not_empty_parent 就是这么写的）。
    \\    if (el.__p && typeof __zf_computed === 'function') {
    \\      try {
    \\        var cd = String(__zf_computed(el.__p, 'display') || '').toLowerCase();
    \\        if (cd === 'none') return true;
    \\        var cv = String(__zf_computed(el.__p, 'visibility') || '').toLowerCase();
    \\        if (cv === 'hidden' || cv === 'collapse') return true;
    \\      } catch (e) {}
    \\    }
    \\    var sd = el._styleStore;
    \\    if (!sd) return false;
    \\    var dp = String(sd.display === undefined ? '' : sd.display).toLowerCase();
    \\    if (dp === 'none') return true;
    \\    var vz = String(sd.visibility === undefined ? '' : sd.visibility).toLowerCase();
    \\    if (vz === 'hidden' || vz === 'collapse') return true;
    \\    return false;
    \\  }
    \\  function __focusBlocked(el){
    \\    // 不可聚焦：disabled 的表单控件；自身或祖先带 inert；自身或祖先 hidden 属性 / 样式隐藏。
    \\    var t = String(el.tagName).toLowerCase();
    \\    if (__hasAttr(el, 'disabled')) {
    \\      if (t === 'button' || t === 'input' || t === 'select' || t === 'textarea' ||
    \\          t === 'optgroup' || t === 'option' || t === 'fieldset') return true;
    \\    }
    \\    var p = el;
    \\    while (p && p.nodeType === 1) {
    \\      if (__hasAttr(p, 'inert')) return true;
    \\      if (__hasAttr(p, 'hidden')) return true;
    \\      if (__hiddenByStyle(p)) return true;
    \\      p = p.parentNode;
    \\    }
    \\    return false;
    \\  }
    \\  function __isFocused(el){
    \\    var d = el.ownerDocument || __docOfNode(el);
    \\    if (!d || !d.__activeEl) return false;
    \\    // __activeEl 是 body 表示「没有焦点元素」（activeElement 的兜底值），body 本身不算被聚焦。
    \\    if (d.__activeEl === d.body) return false;
    \\    return d.__activeEl === el;
    \\  }
    \\  function __isFocusWithin(el){
    \\    var d = el.ownerDocument || __docOfNode(el);
    \\    if (!d || !d.__activeEl) return false;
    \\    if (d.__activeEl === d.body) return false;
    \\    var p = d.__activeEl;
    \\    while (p) { if (p === el) return true; p = p.parentNode; }
    \\    return false;
    \\  }
    \\  function __fireFocus(target, type, bubbles, related){
    \\    if (!target || typeof target.dispatchEvent !== 'function') return;
    \\    var ev = new g.FocusEvent(type, { bubbles: !!bubbles, cancelable: false });
    \\    ev.relatedTarget = related || null;
    \\    target.dispatchEvent(ev);
    \\  }
    \\  // ---- 焦点修复（focus fixup）----
    \\  // 摘节点时只打 __focusDirty 标记、不发事件：appendChild 式的「移动」也是先摘后插，
    \\  // 立刻发 blur/focusout 会让「原子移动不该发焦点事件」的用例挂（fire-focusin-focusout 第 1 条）。
    \\  // 结算放在「读」的入口：focus() 进来、:focus/:focus-within 求值、harness 每帧。
    \\  function __isConnectedJs(n){
    \\    var guard = 0;
    \\    while (n && guard++ < 100000) {
    \\      if (n.nodeType === 9) return true;
    \\      // 影子根没有 parentNode，连接性要经 host 往上走（批 1 的最小补丁）
    \\      if (n.nodeType === 11 && n.host) { n = n.host; continue; }
    \\      n = n.parentNode;
    \\    }
    \\    return false;
    \\  }
    \\  function __focusFixup(d){
    \\    if (!d) return;
    \\    var a = d.__activeEl;
    \\    if (!a || a === d.body) return;
    \\    // 帧末结算：焦点元素已经不可聚焦（被搬进 inert / hidden 子树、被摘掉、变 disabled）才修。
    \\    // 只管「已不可聚焦」是因为 moveBefore 这种原子移动必须保焦点（focus-preserve 第 1 条）。
    \\    if (!__isConnectedJs(a) || __focusBlocked(a)) {
    \\      d.__activeEl = d.body;
    \\      d.activeElement = d.body;
    \\      __fireFocus(a, 'blur', false, null);
    \\      __fireFocus(a, 'focusout', true, null);
    \\    }
    \\  }
    \\  g.__focusFixup = __focusFixup;
    \\  // 普通移除/移动（remove / append / replace）会让焦点丢失：**在移除那一刻同步发事件**。
    \\  // 拖到下次读再发，blur/focusout 会落进下一条用例的采集窗口（WPT 那种「注册监听→focus→断言」
    \\  // 的写法会看到 length 2 vs 1）。moveBefore 是原子移动、不走 removeChild，所以不受影响。
    \\  function __dropFocusIfInside(root){
    \\    var d = root.ownerDocument || __docOfNode(root);
    \\    if (!d) return;
    \\    var a = d.__activeEl;
    \\    if (!a || a === d.body) return;
    \\    var n = a, g0 = 0;
    \\    while (n && g0++ < 100000) {
    \\      if (n === root) {
    \\        d.__activeEl = d.body;
    \\        d.activeElement = d.body;
    \\        __fireFocus(a, 'blur', false, null);
    \\        __fireFocus(a, 'focusout', true, null);
    \\        return;
    \\      }
    \\      n = n.parentNode;
    \\    }
    \\  }
    \\  Node.prototype.focus = function(){
    \\    if (this.nodeType !== 1) return;
    \\    var d = this.ownerDocument || __docOfNode(this);
    \\    if (!d) return;                       // 不在任何文档里：按规范不产生焦点
    \\    var prev = d.__activeEl;
    \\    if (prev === this) return;
    \\    if (__focusBlocked(this)) return;
    \\    if (prev && prev !== d.body) { __fireFocus(prev, 'blur', false, this); __fireFocus(prev, 'focusout', true, this); }
    \\    d.__activeEl = this;
    \\    d.activeElement = this;
    \\    __fireFocus(this, 'focus', false, prev);
    \\    __fireFocus(this, 'focusin', true, prev);
    \\  };
    \\  Node.prototype.blur = function(){
    \\    if (this.nodeType !== 1) return;
    \\    var d = this.ownerDocument || __docOfNode(this);
    \\    if (!d || d.__activeEl !== this) return;
    \\    d.__activeEl = d.body;
    \\    d.activeElement = d.body;
    \\    __fireFocus(this, 'blur', false, d.body);
    \\    __fireFocus(this, 'focusout', true, d.body);
    \\  };
    \\  // ---- 反射布尔属性：inert / hidden ----
    \\  // 用例写的是 `destinationParent.inert = true`（IDL 属性），不是 setAttribute。
    \\  // 只查 _attrs 会漏掉这种写法（focus-preserve 的三条焦点修复全卡在这）。
    \\  function __boolReflect(el, name){
    \\    if (!el || el.nodeType !== 1) return el[name];
    \\    return __hasAttr(el, name);
    \\  }
    \\  function __boolReflectSet(el, name, v){
    \\    if (!el || el.nodeType !== 1) return;
    \\    if (v) el.setAttribute(name, '');
    \\    else if (el.removeAttribute) el.removeAttribute(name);
    \\  }
    \\  Object.defineProperty(Node.prototype, 'inert', {
    \\    get: function(){ return __boolReflect(this, 'inert'); },
    \\    set: function(v){ __boolReflectSet(this, 'inert', v); },
    \\    configurable: true
    \\  });
    \\  Object.defineProperty(Node.prototype, 'hidden', {
    \\    get: function(){ return __boolReflect(this, 'hidden'); },
    \\    set: function(v){ __boolReflectSet(this, 'hidden', v); },
    \\    configurable: true
    \\  });
    \\  // ---- 文本控件的选区：setSelectionRange / selectionStart / selectionEnd / selectionDirection / select ----
    \\  // 只做「记住并回读」，不接管 litehtml 的编辑状态：用例关心的是
    \\  // 「moveBefore 之后选区还在不在」，不是「光标画在哪」。
    \\  function __isTextField(el){
    \\    var t = String(el.tagName || '').toLowerCase();
    \\    if (t === 'textarea') return true;
    \\    if (t !== 'input') return false;
    \\    var ty = String(el.type || 'text').toLowerCase();
    \\    return !(ty === 'button' || ty === 'checkbox' || ty === 'radio' || ty === 'file' ||
    \\             ty === 'submit' || ty === 'reset' || ty === 'image' || ty === 'hidden');
    \\  }
    \\  function __selOf(el){
    \\    var v = el.value === undefined || el.value === null ? '' : String(el.value);
    \\    if (!el.__sel) el.__sel = { s: v.length, e: v.length, d: 'none' };
    \\    return el.__sel;
    \\  }
    \\  function __selClamp(el, n){
    \\    var v = el.value === undefined || el.value === null ? '' : String(el.value);
    \\    n = Number(n);
    \\    if (!isFinite(n) || n < 0) n = 0;
    \\    if (n > v.length) n = v.length;
    \\    return n;
    \\  }
    \\  Node.prototype.setSelectionRange = function(start, end, dir){
    \\    if (!__isTextField(this)) return;
    \\    var s = __selOf(this);
    \\    var a = __selClamp(this, start);
    \\    var b = __selClamp(this, end === undefined ? start : end);
    \\    s.s = a; s.e = b;
    \\    s.d = (dir === 'backward' || dir === 'forward') ? dir : 'none';
    \\  };
    \\  Node.prototype.select = function(){
    \\    if (!__isTextField(this)) return;
    \\    var v = this.value === undefined || this.value === null ? '' : String(this.value);
    \\    var s = __selOf(this);
    \\    s.s = 0; s.e = v.length; s.d = 'none';
    \\  };
    \\  ['selectionStart', 'selectionEnd', 'selectionDirection'].forEach(function(k){
    \\    var f = { selectionStart: 's', selectionEnd: 'e', selectionDirection: 'd' }[k];
    \\    Object.defineProperty(Node.prototype, k, {
    \\      get: function(){
    \\        if (!__isTextField(this)) return null;
    \\        var s = __selOf(this);
    \\        // 值变短了要跟着收，别回读到越界位置
    \\        var v = this.value === undefined || this.value === null ? '' : String(this.value);
    \\        if (s.s > v.length) s.s = v.length;
    \\        if (s.e > v.length) s.e = v.length;
    \\        return s[f];
    \\      },
    \\      set: function(x){
    \\        if (!__isTextField(this)) return;
    \\        var s = __selOf(this);
    \\        if (k === 'selectionDirection') { s.d = (x === 'backward' || x === 'forward') ? x : 'none'; return; }
    \\        var n = __selClamp(this, x);
    \\        if (k === 'selectionStart') { s.s = n; if (s.e < n) s.e = n; }
    \\        else { s.e = n; if (s.s > n) s.s = n; }
    \\      },
    \\      configurable: true
    \\    });
    \\  });
    \\  Node.prototype.getElementsByTagNameNS = function(ns, local){
    \\    // 命名空间参数：'' 与 null 都是「无命名空间」，'*' 是通配
    \\    var any = ns === '*';
    \\    var wantNs = (ns === undefined || ns === null || ns === '') ? null : String(ns);
    \\    // localName 必须**精确**比对（createElementNS('test','BODY') 的 localName 是 'BODY'，
    \\    // 不许小写化——否则 test 命名空间里的 BODY 会和 html 命名空间里的 body 互串）
    \\    var wantLocal = String(local);
    \\    return liveList(this, function(n){
    \\      if (wantLocal !== '*' && n.localName !== wantLocal) return false;
    \\      if (any) return true;
    \\      var nn = n.namespaceURI;
    \\      return (nn === undefined ? null : nn) === wantNs;
    \\    }, 'html');
    \\  };
    \\  // ---- 选择器引擎（C6）----
    \\  // 只有一条要求：够 WPT 的 querySelector/closest/matches 用例，也够真实站点自己用。
    \\  // 语法子集：tag / * / #id / .class / [attr] / [attr=v|~=|^=|$=|*=] / :not(简单) / :scope
    \\  // 组合符：后代（空格）、子代（>）。从右往左匹配。
    \\  // 码点 -> 字符串：0 / 代理区 / 超出 Unicode 上限一律 U+FFFD（CSS 转义规则）
    \\  function __cpToStr(cp){
    \\    if (cp === 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) return '\uFFFD';
    \\    if (cp <= 0xFFFF) return String.fromCharCode(cp);
    \\    cp -= 0x10000;
    \\    return String.fromCharCode(0xD800 + (cp >> 10), 0xDC00 + (cp & 0x3FF));
    \\  }
    \\  // 一个空白算作转义的终止符；CRLF 按一个空白算（预处理把 CRLF 归一成一个换行）
    \\  function __skipEscTerm(s, i){
    \\    if (s.charAt(i) === '\r' && s.charAt(i + 1) === '\n') return i + 2;
    \\    if (i < s.length && /[ \t\n\r\f]/.test(s.charAt(i))) return i + 1;
    \\    return i;
    \\  }
    \\  function cssUnescape(s){
    \\    var out = '', i = 0;
    \\    while (i < s.length) {
    \\      var c = s.charAt(i);
    \\      if (c === '\u0000') { out += '\uFFFD'; i++; continue; }   // 原始 NUL 按替换字符处理
    \\      if (c !== '\\') { out += c; i++; continue; }
    \\      i++;
    \\      if (i >= s.length) { out += '\uFFFD'; break; }             // 结尾反斜杠 = 替换字符
    \\      var hex = '';
    \\      while (i < s.length && hex.length < 6 && /[0-9a-fA-F]/.test(s.charAt(i))) { hex += s.charAt(i); i++; }
    \\      if (hex) {
    \\        i = __skipEscTerm(s, i);
    \\        out += __cpToStr(parseInt(hex, 16));
    \\      } else { out += s.charAt(i); i++; }
    \\    }
    \\    return out;
    \\  }
    \\  // 读一个标识符（允许 \ 转义），返回 [标识符, 新位置]
    \\  // 读一个标识符（允许 \ 转义），返回 [标识符, 新位置, 是否以转义开头]
    \\  function cssIdent(s, i){
    \\    var raw = '';
    \\    while (i < s.length) {
    \\      var c = s.charAt(i);
    \\      if (c === '\\') {
    \\        // 转义必须整段搬走（含十六进制后面那一个终止空白），否则 "\30 next" 会被切成 "0" + "next"
    \\        var j = i + 1, hex2 = '';
    \\        while (j < s.length && hex2.length < 6 && /[0-9a-fA-F]/.test(s.charAt(j))) { hex2 += s.charAt(j); j++; }
    \\        if (hex2) j = __skipEscTerm(s, j);
    \\        else if (j < s.length) j++;
    \\        raw += s.substring(i, j);
    \\        i = j;
    \\        continue;
    \\      }
    \\      if (/[a-zA-Z0-9_\-\u0000\u00A0-\uFFFF]/.test(c)) { raw += c; i++; continue; }
    \\      break;
    \\    }
    \\    return [cssUnescape(raw), i, raw.charAt(0) === '\\'];
    \\  }
    \\  // 允许的伪类名：能算的 + 规范里合法但暂不求值的（后者一律判不匹配，不报错）。
    \\  // 只有真正拼错/不存在的名字才抛 SyntaxError —— 这条区分很重要：
    \\  // 直接把「不认识」当非法，会让 el.matches(":hover") 这类真实站点用法炸掉。
    \\  // 选择器 API 的参数是 required：一个都没传就是 TypeError（传 null 会转成 "null"，不抛）。
    \\  function __selRequired(argc, api){
    \\    if (argc === 0) throw new TypeError(api + ': 1 argument required, but only 0 present.');
    \\  }
    \\  var __SEL_PSEUDO_EL = { before:1, after:1, 'first-line':1, 'first-letter':1, selection:1,
    \\    marker:1, placeholder:1, backdrop:1, slotted:1, cue:1, 'file-selector-button':1 };
    \\  var __SEL_PSEUDO = {
    \\    scope:1, root:1, 'first-child':1, 'last-child':1, 'only-child':1, empty:1, 'nth-child':1,
    \\    'first-of-type':1, 'last-of-type':1, 'only-of-type':1, 'nth-of-type':1, 'nth-last-child':1,
    \\    'nth-last-of-type':1, not:1, is:1, where:1,
    \\    link:1, anyLink:1, visited:1, hover:1, active:1, focus:1, 'focus-within':1, 'focus-visible':1,
    \\    target:1, checked:1, disabled:1, enabled:1, required:1, optional:1, 'read-only':1, 'read-write':1,
    \\    'placeholder-shown':1, default:1, indeterminate:1, valid:1, invalid:1, 'in-range':1, 'out-of-range':1,
    \\    'defined':1, 'host':1, 'lang':1, 'dir':1, has:1, modal:1
    \\  };
    \\  // CSS 标识符不能以数字开头（`.5cm` 这种必须报错）
    \\  function __selBadIdent(id, esc){
    \\    // 以转义开头的标识符合法：`#\30 x` 解出来是 "0x"，首字符是数字但来源是转义。
    \\    return !id || (!esc && /^[0-9]/.test(id));
    \\  }
    \\  function parseCompound(s, i){
    \\    var c = { tag: null, ns: null, id: null, classes: [], attrs: [], pseudos: [] };
    \\    while (i < s.length) {
    \\      var ch = s.charAt(i);
    \\      if (/[\s>,+~]/.test(ch)) break;
    \\      // 命名空间前缀：*|tag（任意命名空间）/ |tag（无命名空间）/ ns|tag（本引擎没有命名空间表，一律未声明）
    \\      if (ch === '*' && s.charAt(i + 1) === '|') {
    \\        i += 2;
    \\        if (s.charAt(i) === '*') { c.tag = '*'; c.ns = 'any'; i++; continue; }
    \\        var rn = cssIdent(s, i);
    \\        if (__selBadIdent(rn[0], rn[2])) domError('querySelector: bad namespace', 'SYNTAX_ERR');
    \\        c.tag = rn[0].toLowerCase(); c.ns = 'any'; i = rn[1];
    \\        if (s.charAt(i) === '|') domError('querySelector: bad namespace', 'SYNTAX_ERR');
    \\        continue;
    \\      }
    \\      if (ch === '|') {
    \\        i++;
    \\        if (s.charAt(i) === '*') { c.tag = '*'; c.ns = 'none'; i++; continue; }
    \\        var rz = cssIdent(s, i);
    \\        if (__selBadIdent(rz[0], rz[2])) domError('querySelector: bad namespace', 'SYNTAX_ERR');
    \\        c.tag = rz[0].toLowerCase(); c.ns = 'none'; i = rz[1];
    \\        continue;
    \\      }
    \\      if (ch === '*') { c.tag = '*'; i++; continue; }
    \\      if (ch === '#') {
    \\        var r1 = cssIdent(s, i + 1);
    \\        if (__selBadIdent(r1[0], r1[2])) domError('querySelector: bad id', 'SYNTAX_ERR');
    \\        c.id = r1[0]; i = r1[1]; continue;
    \\      }
    \\      if (ch === '.') {
    \\        var r2 = cssIdent(s, i + 1);
    \\        if (__selBadIdent(r2[0], r2[2])) domError('querySelector: bad class', 'SYNTAX_ERR');
    \\        c.classes.push(r2[0]); i = r2[1]; continue;
    \\      }
    \\      if (ch === '[') {
    \\        i++;
    \\        while (i < s.length && s.charAt(i) === ' ') i++;
    \\        var ans = null, aname = null;
    \\        if (s.charAt(i) === '*' && s.charAt(i + 1) === '|') { ans = 'any'; i += 2; }
    \\        else if (s.charAt(i) === '|') { ans = 'none'; i += 1; }
    \\        var r3 = cssIdent(s, i); aname = r3[0]; i = r3[1];
    \\        if (s.charAt(i) === '|' && s.charAt(i + 1) !== '=') domError('querySelector: undeclared namespace', 'SYNTAX_ERR');
    \\        if (__selBadIdent(aname, r3[2])) domError('querySelector: bad attribute selector', 'SYNTAX_ERR');
    \\        while (i < s.length && s.charAt(i) === ' ') i++;
    \\        var op = null, val = null, ci = false;
    \\        if (i < s.length && s.charAt(i) !== ']') {
    \\          var two = s.substr(i, 2);
    \\          if (two === '~=' || two === '^=' || two === '$=' || two === '*=' || two === '|=') { op = two; i += 2; }
    \\          else if (s.charAt(i) === '=') { op = '='; i++; }
    \\          else domError('querySelector: bad attribute selector', 'SYNTAX_ERR');
    \\          while (i < s.length && s.charAt(i) === ' ') i++;
    \\          var q = s.charAt(i);
    \\          if (q === '"' || q === "'") {
    \\            var e = i + 1, buf = '';
    \\            while (e < s.length && s.charAt(e) !== q) {
    \\              if (s.charAt(e) === '\\') { buf += s.charAt(e) + s.charAt(e + 1); e += 2; }
    \\              else { buf += s.charAt(e); e++; }
    \\            }
    \\            if (e >= s.length) domError('querySelector: bad attribute selector', 'SYNTAX_ERR');
    \\            val = cssUnescape(buf); i = e + 1;
    \\          } else {
    \\            var r4 = cssIdent(s, i);
    \\            if (__selBadIdent(r4[0], r4[2])) domError('querySelector: bad attribute selector', 'SYNTAX_ERR');
    \\            val = r4[0]; i = r4[1];
    \\          }
    \\          while (i < s.length && s.charAt(i) === ' ') i++;
    \\          // 大小写标志：[a="v" i] / [a="v" s]
    \\          var fl = s.charAt(i);
    \\          if ((fl === 'i' || fl === 'I' || fl === 's' || fl === 'S') && s.charAt(i + 1) === ']') {
    \\            ci = (fl === 'i' || fl === 'I'); i++;
    \\          }
    \\        }
    \\        // 缺右括号的老行为：跑到串尾就算隐式闭合（Chrome 也这么干，WPT 的
    \\        // "unclosed bracket" 用例就是要求能匹配上），只有中途遇到别的字符才判非法。
    \\        if (i < s.length && s.charAt(i) !== ']') domError('querySelector: bad attribute selector', 'SYNTAX_ERR');
    \\        i++;
    \\        c.attrs.push({ name: aname, ns: ans, op: op, value: val, ci: ci });
    \\        continue;
    \\      }
    \\      if (ch === ':') {
    \\        // 伪元素在 querySelector 里合法但永不匹配（CSSOM 规定），只有名字不认识才抛。
    \\        // 历史写法允许单冒号（:before），所以这里不看冒号个数，只看名字。
    \\        var dbl = (s.charAt(i + 1) === ':');
    \\        i += dbl ? 2 : 1;
    \\        var r5 = cssIdent(s, i); var pname = r5[0].toLowerCase(); i = r5[1];
    \\        var isPE = !!__SEL_PSEUDO_EL[pname];
    \\        if (!pname || (!isPE && !__SEL_PSEUDO[pname])) domError('querySelector: unknown pseudo-class', 'SYNTAX_ERR');
    \\        if (isPE) {
    \\          // 参数括号容错：`::slotted(foo` 这种缺右括号的写法，规范也只判不匹配
    \\          if (s.charAt(i) === '(') {
    \\            var dpe = 1, epe = i + 1;
    \\            while (epe < s.length && dpe > 0) {
    \\              if (s.charAt(epe) === '(') dpe++;
    \\              else if (s.charAt(epe) === ')') dpe--;
    \\              epe++;
    \\            }
    \\            i = epe;
    \\          }
    \\          c.pseudos.push({ name: pname, arg: null, pe: true });
    \\          continue;
    \\        }
    \\        var arg = null;
    \\        if (s.charAt(i) === '(') {
    \\          var depth = 1, e2 = i + 1;
    \\          while (e2 < s.length && depth > 0) {
    \\            if (s.charAt(e2) === '(') depth++;
    \\            else if (s.charAt(e2) === ')') depth--;
    \\            e2++;
    \\          }
    \\          if (depth !== 0) domError('querySelector: unclosed paren', 'SYNTAX_ERR');
    \\          arg = s.slice(i + 1, e2 - 1).trim();
    \\          i = e2;
    \\          if (!arg) domError('querySelector: empty pseudo argument', 'SYNTAX_ERR');
    \\          // 参数里的选择器必须现在就解析一遍：`:not(ns|div)` 这种内层非法的写法，
    \\          // 如果只在匹配时才去解析，元素匹配不到就静默返回，永远不报错。
    \\          if (pname === 'not') parseSelectorList(arg);
    \\          else if (pname === 'is' || pname === 'where') parseSelectorListForgiving(arg);
    \\        } else if (pname === 'not' || pname === 'is' || pname === 'where' || pname === 'nth-child' || pname === 'nth-of-type' || pname === 'nth-last-child' || pname === 'nth-last-of-type' || pname === 'lang' || pname === 'dir') {
    \\          domError('querySelector: pseudo-class needs argument', 'SYNTAX_ERR');
    \\        }
    \\        c.pseudos.push({ name: pname, arg: arg });
    \\        continue;
    \\      }
    \\      // 剩下的只能是标签名；ident 后跟 | 说明是未声明的命名空间前缀
    \\      var r6 = cssIdent(s, i);
    \\      if (!r6[0]) domError('querySelector: unexpected character', 'SYNTAX_ERR');
    \\      if (s.charAt(r6[1]) === '|') domError('querySelector: undeclared namespace', 'SYNTAX_ERR');
    \\      c.tag = r6[0].toLowerCase(); i = r6[1];
    \\    }
    \\    return [c, i];
    \\  }
    \\  // 返回 [[part, part, ...], ...]：外层是逗号分隔的选择器表，内层左→右，part.comb 是它左边的组合符
    \\  // `:is()` / `:where()` 的参数是 forgiving selector list：其中某一项非法只丢那一项，
    \\  // 不许整条抛（WPT：`:is(cp|coreProperties)` 在没声明 cp 命名空间时必须只是不匹配）。
    \\  // `:not()` 不是 forgiving，照旧整条抛。
    \\  function __splitTopComma(str){
    \\    var out = [], depth = 0, cur = '';
    \\    for (var i = 0; i < str.length; i++) {
    \\      var c = str.charAt(i);
    \\      if (c === '(') depth++;
    \\      else if (c === ')') depth--;
    \\      if (c === ',' && depth <= 0) { out.push(cur); cur = ''; continue; }
    \\      cur += c;
    \\    }
    \\    out.push(cur);
    \\    return out;
    \\  }
    \\  function parseSelectorListForgiving(text){
    \\    var raw = __splitTopComma(String(text)), out = [];
    \\    for (var i = 0; i < raw.length; i++) {
    \\      try { out = out.concat(parseSelectorList(raw[i])); } catch (e) { /* 丢弃这一项 */ }
    \\    }
    \\    return out;
    \\  }
    \\  function parseSelectorList(text){
\\    var S = g.__sel;
\\    if (!S || !S.on) return parseSelectorListInner(text);
\\    S.p++;
\\    var t0 = Date.now(), r = parseSelectorListInner(text);
\\    S.pt += Date.now() - t0;
\\    return r;
\\  }
\\  function parseSelectorListInner(text){
    \\
    \\    var s = String(text), i = 0, list = [], parts = [], comb = null, sawComma = false;
    \\    while (i <= s.length) {
    \\      while (i < s.length && /\s/.test(s.charAt(i))) {
    \\        if (comb === null && parts.length) comb = ' ';
    \\        i++;
    \\      }
    \\      if (i >= s.length) break;
    \\      var ch = s.charAt(i);
    \\      if (ch === ',') {
    \\        if (!parts.length) domError('querySelector: empty selector', 'SYNTAX_ERR');
    \\        list.push(parts); parts = []; comb = null; sawComma = true; i++;
    \\        continue;
    \\      }
    \\      sawComma = false;
    \\      if (ch === '>' || ch === '+' || ch === '~') {
    \\        // 连续两个显式组合符（`div ++ p`）与相对选择器（`>*` / `+div`）都非法
    \\        if (comb !== null && comb !== ' ') domError('querySelector: double combinator', 'SYNTAX_ERR');
    \\        if (!parts.length) domError('querySelector: relative selector', 'SYNTAX_ERR');
    \\        comb = ch; i++; continue;
    \\      }
    \\      var pc = parseCompound(s, i);
    \\      if (pc[1] === i) domError('querySelector: unexpected character', 'SYNTAX_ERR');
    \\      var part = pc[0];
    \\      part.comb = parts.length ? (comb || ' ') : null;
    \\      comb = null;
    \\      parts.push(part);
    \\      i = pc[1];
    \\    }
    \\    if (sawComma) domError('querySelector: trailing comma', 'SYNTAX_ERR');
    \\    if (parts.length) list.push(parts);
    \\    if (!list.length) domError('querySelector: empty selector', 'SYNTAX_ERR');
    \\    return list;
    \\  }
    \\  // 选择器里的属性名匹配：HTML 元素在 HTML 文档里**不区分大小写**（`[*|TiTlE]` 要能匹配
    \\  // `setAttributeNS(null, "TiTlE", …)` 存下来的原样大小写名）。hasAttribute 那条路径相反，
    \\  // 只把入参折小写、和存储名精确比 —— 两套口径 WPT 分开测，别混。
    \\  function __matchAttrValue(el, A, name){
    \\    var k0 = el.__attrKey(name);
    \\    if (A[k0] !== undefined) return A[k0];
    \\    // 这里只看命名空间，不看文档类型：cloneNode / 搬运出来的节点 _doc 可能缺失，
    \\    // 用 __htmlCase() 会判成 false，Detached/Fragment 两个上下文的用例就漏匹配
    \\    var ens = el.namespaceURI;
    \\    if (ens !== 'http://www.w3.org/1999/xhtml') return undefined;
    \\    var want = asciiLower(String(name));
    \\    if (g.__sel && g.__sel.on) g.__sel.ain++;
    \\    for (var k in A) {
    \\      if (g.__sel && g.__sel.on) g.__sel.ak++;
    \\      var an = el._attrNodes && el._attrNodes[k] && el._attrNodes[k].name;
    \\      var nm;
    \\      if (an) nm = String(an);
    \\      // 合成键（名字空间属性）在 cloneNode 之后可能丢了 _attrNodes，键本身还留着名字：\1ns|<ns>|<local>
    \\      else if (__isNSKey(k)) nm = String(k).slice(String(k).lastIndexOf('|') + 1);
    \\      else nm = String(k);
    \\      if (asciiLower(nm) === want) return A[k];
    \\    }
    \\    return undefined;
    \\  }
    \\  function matchCompound(el, c, scope){
\\    var S = g.__sel;
\\    if (!S || !S.on) return matchCompoundInner(el, c, scope);
\\    S.q++;
\\var top = (S.dp || 0) === 0; S.dp = (S.dp || 0) + 1;
\\var t0 = top ? Date.now() : 0; var r = matchCompoundInner(el, c, scope);
\\S.dp--; if (top) S.qe += Date.now() - t0;
\\    return r;
\\  }
\\  function matchCompoundInner(el, c, scope){
\\    var S = g.__sel, T = (S && S.on) ? 1 : 0, _t = T ? Date.now() : 0;
    \\    if (c.ns === 'none') {
    \\      var en = el.namespaceURI;
    \\      if ((en === undefined ? null : en) !== null) return false;
    \\    }
    \\    if (c.tag && c.tag !== '*' && String(el.tagName).toLowerCase() !== c.tag) return false;
\\    if (T) { S.tt += Date.now() - _t; _t = Date.now(); }
    \\    // 不是每个元素都有 _attrs：litehtml 解析出来的节点、iframes 内搬运来的节点都可能没有。
    \\    // 这里统一用一个兜底空对象，读不到就当没有该属性（直接读 el._attrs 会 TypeError）。
    \\    var A = el._attrs || {};
    \\    if (c.id !== null && (A['id'] === undefined ? '' : A['id']) !== c.id) return false;
    \\    if (c.classes.length) {
    \\      var cls = (A['class'] || '').split(/\s+/);
    \\      for (var i = 0; i < c.classes.length; i++) if (cls.indexOf(c.classes[i]) < 0) return false;
    \\    }
    \\    for (var a = 0; a < c.attrs.length; a++) {
    \\      var at = c.attrs[a];
    \\      var av = __matchAttrValue(el, A, at.name);
    \\      if (av === undefined) return false;
    \\      if (at.op === null) continue;
    \\      var want = at.value;
    \\      if (at.ci) { av = String(av).toLowerCase(); want = String(want).toLowerCase(); }
    \\      if (at.op === '=') { if (av !== want) return false; }
    \\      else if (at.op === '~=') { if (!want || /\s/.test(want) || (' ' + av + ' ').indexOf(' ' + want + ' ') < 0) return false; }
    \\      else if (at.op === '^=') { if (!want || String(av).indexOf(want) !== 0) return false; }
    \\      else if (at.op === '$=') { if (!want || String(av).slice(-String(want).length) !== want) return false; }
    \\      else if (at.op === '*=') { if (!want || String(av).indexOf(want) < 0) return false; }
    \\      else if (at.op === '|=') { if (av !== want && String(av).indexOf(want + '-') !== 0) return false; }
    \\    }
    \\    if (T) S.at += Date.now() - _t;
\\    for (var p = 0; p < c.pseudos.length; p++) {
    \\      var ps = c.pseudos[p];
    \\      if (ps.pe) return false;   // 伪元素永不匹配元素
    \\      var nm = ps.name;
\\      if (S && S.on) S.pc[nm] = (S.pc[nm] || 0) + 1;
    \\      if (nm === 'scope') { if (el !== scope) return false; }
    \\      else if (nm === 'root') { if (!(el.parentNode && el.parentNode.nodeType === 9)) return false; }
    \\      else if (nm === 'first-child') { if (sibIdx(el, 0, 0) !== 1) return false; }
    \\      else if (nm === 'last-child') { if (sibIdx(el, 0, 1) !== 1) return false; }
    \\      else if (nm === 'only-child') { if (sibIdx(el, 0, 0) !== 1 || sibIdx(el, 0, 1) !== 1) return false; }
    \\      else if (nm === 'first-of-type') { if (sibIdx(el, 1, 0) !== 1) return false; }
    \\      else if (nm === 'last-of-type') { if (sibIdx(el, 1, 1) !== 1) return false; }
    \\      else if (nm === 'only-of-type') { if (sibIdx(el, 1, 0) !== 1 || sibIdx(el, 1, 1) !== 1) return false; }
    \\      else if (nm === 'nth-child') { if (!nthMatch(el, ps.arg, 0, 0)) return false; }
    \\      else if (nm === 'nth-last-child') { if (!nthMatch(el, ps.arg, 0, 1)) return false; }
    \\      else if (nm === 'nth-of-type') { if (!nthMatch(el, ps.arg, 1, 0)) return false; }
    \\      else if (nm === 'nth-last-of-type') { if (!nthMatch(el, ps.arg, 1, 1)) return false; }
    \\      else if (nm === 'empty') {
    \\        // :empty 只看元素子节点与非空文本（注释不算）；空白文本算"有内容"，规范如此
    \\        var ek = el.childNodes, eok = true;
    \\        for (var q = 0; q < ek.length; q++) {
    \\          var kd = ek[q]; var kt = kd ? kd.nodeType : 0;
    \\          if (kt === 1) { eok = false; break; }
    \\          if ((kt === 3 || kt === 4) && String(kd._text).length) { eok = false; break; }
    \\        }
    \\        if (!eok) return false;
    \\      }
    \\      else if (nm === 'not') {
    \\        var inner = parseSelectorList(ps.arg);
    \\        for (var q2 = 0; q2 < inner.length; q2++) if (matchSelectorParts(el, inner[q2], inner[q2].length - 1, scope)) return false;
    \\      }
    \\      else if (nm === 'is' || nm === 'where') {
    \\        var il = parseSelectorListForgiving(ps.arg), ihit = false;
    \\        for (var q3 = 0; q3 < il.length; q3++) if (matchSelectorParts(el, il[q3], il[q3].length - 1, scope)) { ihit = true; break; }
    \\        if (!ihit) return false;
    \\      }
    \\      else if (nm === 'link' || nm === 'any-link') {
    \\        var lt = String(el.tagName).toLowerCase();
    \\        // 只认 a / area 超链接；<link> 是关系链不是超链接，WPT 的 `#head :link` 要求 0 个
    \\        if ((lt !== 'a' && lt !== 'area') || A[el.__attrKey('href')] === undefined) return false;
    \\      }
    \\      else if (nm === 'visited') { return false; }   // 隐私：脚本侧永远看不到已访问状态
    \\      else if (nm === 'target') {
    \\        // 必须真在文档树里：detached 元素、片段里的元素永远不匹配 :target（WPT 两个根专门测这个）
    \\        var tcur = el;
    \\        while (tcur && tcur.nodeType !== 9) tcur = tcur.parentNode;
    \\        if (!tcur) return false;
    \\        // 片段从文档 URL 取：帧文档的 __frameWin.location.hash 一直是空串（子窗口只拷了 8 个自有属性），
    \\        // 但 sub.URL 是带 #fragment 的，规范里 :target 也确实是按文档 URL 算的。
    \\        var tdoc = null;
    \\        if (scope && scope.nodeType === 9) tdoc = scope;
    \\        else if (scope) tdoc = scope.ownerDocument || scope._doc || null;
    \\        if (!tdoc) tdoc = (el.nodeType === 9 ? el : (el.ownerDocument || el._doc || null));
    \\        var tu = tdoc ? String(tdoc.URL || '') : '';
    \\        var ti = tu.indexOf('#');
    \\        if (ti < 0) return false;
    \\        var tfrag = tu.substring(ti + 1);
    \\        if (!tfrag) return false;
    \\        if ((A['id'] === undefined ? '' : A['id']) !== tfrag) return false;
    \\      }
    \\      else if (nm === 'lang') {
    \\        // :lang 按继承算：往上找最近一个带 lang / xml:lang 的祖先，前缀往后匹配 en / en-US
    \\        var lw = String(ps.arg === null ? '' : ps.arg).toLowerCase(), lc = el, lg = null;
    \\        while (lc && lc.nodeType === 1) {
    \\          var lv = lc._attrs ? lc._attrs[lc.__attrKey('lang')] : undefined;
    \\          if (lv === undefined && lc._attrs) lv = lc._attrs[lc.__attrKey('xml:lang')];
    \\          if (lv !== undefined) { lg = String(lv).toLowerCase(); break; }
    \\          lc = lc.parentNode;
    \\        }
    \\        if (lg === null) return false;
    \\        if (lw !== '*' && lg !== lw && lg.indexOf(lw + '-') !== 0) return false;
    \\      }
    \\      else if (nm === 'dir') {
    \\        var dw = String(ps.arg === null ? '' : ps.arg).toLowerCase(), dc = el, dg = null;
    \\        while (dc && dc.nodeType === 1) {
    \\          var dv = dc._attrs ? dc._attrs[dc.__attrKey('dir')] : undefined;
    \\          if (dv !== undefined) { dg = String(dv).toLowerCase(); break; }
    \\          dc = dc.parentNode;
    \\        }
    \\        if (dg === null) dg = 'ltr';
    \\        if (dg !== dw) return false;
    \\      }
    \\      else if (nm === 'enabled' || nm === 'disabled') {
    \\        var ct = asciiLower(el.tagName || '');
    \\        if (ct !== 'button' && ct !== 'input' && ct !== 'select' && ct !== 'textarea' && ct !== 'optgroup' && ct !== 'option' && ct !== 'fieldset') return false;
    \\        // Q14：只看自身 disabled 属性会漏掉「禁用 fieldset 里的控件」这 4 条
    \\        var cdis = __actuallyDisabled(el);
    \\        if (nm === 'disabled' && !cdis) return false;
    \\        if (nm === 'enabled' && cdis) return false;
    \\      }
    \\      else if (nm === 'invalid' || nm === 'valid') {
    \\        var vt = asciiLower(el.tagName || '');
    \\        if (vt !== 'input' && vt !== 'select' && vt !== 'textarea' && vt !== 'fieldset' && vt !== 'button' && vt !== 'form' && vt !== 'output' && vt !== 'object') return false;
    \\        var vinv = __ctrlInvalid(el);
    \\        if (nm === 'invalid' && !vinv) return false;
    \\        if (nm === 'valid' && vinv) return false;
    \\      }
    \\      else if (nm === 'checked') {
    \\        var kt2 = String(el.tagName).toLowerCase();
    \\        var kty = String(A[el.__attrKey('type')] || '').toLowerCase();
    \\        if (kt2 === 'input' && (kty === 'checkbox' || kty === 'radio')) { if (A[el.__attrKey('checked')] === undefined) return false; }
    \\        else if (kt2 === 'option') { if (A[el.__attrKey('selected')] === undefined) return false; }
    \\        else return false;
    \\      }
    \\      else if (nm === 'defined') { /* 本引擎里所有元素都算已定义 */ }
    \\      else if (nm === 'has') {
    \\        // :has(sel)：只看后代（含子）。本引擎不解析 :has(> x) 这种相对组合器，
    \\        // 但「:has(button)」「:has(.a)」这类简单用例够用（WPT moveBefore 那两条就靠它）。
    \\        var hs = String(ps.arg === null ? '' : ps.arg).replace(/^[\s]+/, '');
    \\        if (!hs) return false;
    \\        // Q14：`:has(> :scope)` —— 前导 '>' 只找直接子元素；内层 `:scope` 指外层作用域元素
    \\        // （closest 里就是起点那个元素），所以这里必须把 scope 透传下去，不能塞 el。
    \\        var kidsOnly = false;
    \\        if (hs.charAt(0) === '>') { kidsOnly = true; hs = hs.slice(1).replace(/^[\s]+/, ''); }
    \\        var hl = parseSelectorList(hs);
    \\        if (!hl || !hl.length) return false;
    \\        var hfound = false, hst = [];
    \\        var hk = el.children || [];
    \\        for (var h0 = 0; h0 < hk.length; h0++) hst.push(hk[h0]);
    \\        while (hst.length) {
    \\          var hc = hst.pop();
    \\          for (var hq = 0; hq < hl.length; hq++) {
    \\            var hsc = (scope && scope.nodeType === 1) ? scope : el;
    \\            if (matchSelectorParts(hc, hl[hq], hl[hq].length - 1, hsc)) { hfound = true; break; }
    \\          }
    \\          if (hfound) break;
    \\          if (kidsOnly) continue;
    \\          var hk2 = hc.children || [];
    \\          for (var h1 = 0; h1 < hk2.length; h1++) hst.push(hk2[h1]);
    \\        }
    \\        if (!hfound) return false;
    \\      }
    \\      // 不在选择器求值里结算焦点修复：规范里修复只发生在渲染更新时。
    \\      // 在这里顺手结算，会让「moveBefore 进 inert 子树后的同步断言」当场看到焦点已丢（探针实测 set 从 4 变 2）。
    \\      else if (nm === 'focus') { if (!__isFocused(el)) return false; }
    \\      else if (nm === 'focus-within') { if (!__isFocusWithin(el)) return false; }
    \\      // :modal 只认「showModal() 打开着的 dialog」；show() 的是非模态，不匹配。
    \\      else if (nm === 'modal') { if (!(el.__modal === true && __isTag(el, 'dialog'))) return false; }
    \\      else return false;  // :hover/:active/:focus-visible/:valid/:invalid… 脚本侧一律判不匹配
    \\    }
    \\    return true;
    \\  }
    \\  function prevElementOf(n){
    \\    var p = n.previousSibling;
    \\    while (p && p.nodeType !== 1) p = p.previousSibling;
    \\    return p;
    \\  }
    \\  function nextElementOf(n){
    \\    var p = n.nextSibling;
    \\    while (p && p.nodeType !== 1) p = p.nextSibling;
    \\    return p;
    \\  }
    \\  function sibIdx(el, ofType, fromEnd){
\\    if (g.__sel && g.__sel.on) g.__sel.sn++;
    \\    // 同一父元素下所有元素子节点的 1 基序号；ofType=1 时只数同名标签；fromEnd=1 时从末尾数
    \\    var parent = el.parentNode;
    \\    if (!parent || !parent.children) return -1;
    \\    var kids = parent.children, tag = ofType ? String(el.tagName) : null;
    \\    var total = 0, hit = 0;
    \\    for (var i = 0; i < kids.length; i++) {
    \\      var c = kids[i];
    \\      if (!c || c.nodeType !== 1) continue;
    \\      if (tag !== null && String(c.tagName) !== tag) continue;
    \\      total++;
    \\      if (c === el) hit = total;
    \\    }
    \\    if (!hit) return -1;
    \\    return fromEnd ? (total - hit + 1) : hit;
    \\  }
    \\  function nthParse(arg){
    \\    // An+B：odd / even / n / -n / 2n / 2n+1 / -n+3 / 3 …（空白先全部吃掉）
    \\    var s = String(arg === null || arg === undefined ? '' : arg).toLowerCase().replace(/\s+/g, '');
    \\    if (s === 'odd') return { a: 2, b: 1 };
    \\    if (s === 'even') return { a: 2, b: 0 };
    \\    var m = /^([+-]?\d*)n([+-]\d+)?$/.exec(s);
    \\    if (m) {
    \\      var as = m[1];
    \\      var a = (as === '' || as === '+') ? 1 : (as === '-' ? -1 : parseInt(as, 10));
    \\      return { a: a, b: m[2] ? parseInt(m[2], 10) : 0 };
    \\    }
    \\    if (/^[+-]?\d+$/.test(s)) return { a: 0, b: parseInt(s, 10) };
    \\    return null;
    \\  }
    \\  function nthMatch(el, arg, ofType, fromEnd){
\\    if (g.__sel && g.__sel.on) g.__sel.sn++;
    \\    var r = nthParse(arg);
    \\    if (!r) return false;
    \\    var idx = sibIdx(el, !!ofType, !!fromEnd);
    \\    if (idx < 0) return false;
    \\    if (r.a === 0) return idx === r.b;
    \\    var k = (idx - r.b) / r.a;
    \\    return k >= 0 && k === Math.floor(k);
    \\  }
    \\  function matchSelectorParts(el, parts, i, scope){
    \\    if (!matchCompound(el, parts[i], scope)) return false;
    \\    if (i === 0) return true;
    \\    var comb = parts[i].comb;
    \\    var p = el.parentNode;
    \\    if (comb === '>') return !!(p && p.nodeType === 1 && matchSelectorParts(p, parts, i - 1, scope));
    \\    // 兄弟组合符只能看「元素兄弟」：innerHTML 建出来的兄弟之间有空白文本节点，
    \\    // 之前直接用 previousSibling 遇到文本就 return false，`form + form` 全挂。
    \\    if (comb === '+') {
    \\      var prev = prevElementOf(el);
    \\      return !!(prev && matchSelectorParts(prev, parts, i - 1, scope));
    \\    }
    \\    if (comb === '~') {
    \\      var sib = prevElementOf(el);
    \\      while (sib) {
    \\        if (matchSelectorParts(sib, parts, i - 1, scope)) return true;
    \\        sib = prevElementOf(sib);
    \\      }
    \\      return false;
    \\    }
    \\    while (p && (p.nodeType === 1 || p === scope)) {
    \\      if (matchSelectorParts(p, parts, i - 1, scope)) return true;
    \\      // 不能走到 scope 就停：组合符的祖先侧允许落在 scope 之外（规范就是整棵树匹配），
    \\      // 只有候选元素本身必须落在 scope 子树里。原来自 #root 查 `body *` / `body #x` 全返回 0 就是这个 break。
    \\      p = p.parentNode;
    \\    }
    \\    return false;
    \\  }
    \\  // 静态 NodeList 必须是「真对象 + 自有下标」，不能用 Proxy：
    \\  // WPT 有个性能守卫用例对 NodeList 做 50,000 × 100 次下标读，Proxy 的 get 陷阱直接把它拖成假死。
    \\  function staticList(arr){
    \\    // 必须是真 NodeList 实例：WPT 每个 querySelectorAll 用例都会判 `foundall instanceof NodeList`，
    \\    // 用朴素对象的话这条判据永远 false（4 个根 × 1 条用例）。
    \\    var o = {};
    \\    o.item = function(i){ return arr[i] || null; };
    \\      o.forEach = function(fn, self){ for (var i = 0; i < arr.length; i++) fn.call(self, arr[i], i, o); };
    \\      // NodeList 的 instanceof 走 Symbol.hasInstance，判据就是 __coll === 'node'（见 __makeCollCtor）；
    \\      // 只挂原型没用，必须打这个标记，否则 WPT 的 'querySelectorAll returns NodeList instance' 永远 false。
    \\      o.__coll = 'node';
    \\    for (var i = 0; i < arr.length; i++) o[i] = arr[i];
    \\    Object.defineProperty(o, 'length', { value: arr.length, writable: true, configurable: true, enumerable: false });
    \\    o[Symbol.iterator] = function(){
    \\      var i = 0;
    \\      return { next: function(){ return i < arr.length ? { value: arr[i++], done: false } : { value: undefined, done: true }; } };
    \\    };
    \\    o.keys = function(){ var i = 0; return { next: function(){ return i < arr.length ? { value: i++, done: false } : { value: undefined, done: true }; } }; };
    \\    o.values = function(){ return o[Symbol.iterator](); };
    \\    o.entries = function(){ var i = 0; return { next: function(){ return i < arr.length ? { value: [i, arr[i++]], done: false } : { value: undefined, done: true }; } }; };
    \\    return o;
    \\  }
    \\  Node.prototype.querySelectorAll = function(sel){
    \\    __selRequired(arguments.length, 'querySelectorAll');
    \\    var S = g.__sel, t0 = (S && S.on) ? Date.now() : 0;
    \\    var scope = this, list = parseSelectorList(sel), out = [];
    \\    (function walk(n){
    \\      if (S && S.on) S.n++;
    \\      for (var i = 0; i < n.children.length; i++) {
    \\        var c = n.children[i];
    \\        if (c.nodeType === 1) {
    \\          for (var s = 0; s < list.length; s++) {
    \\            if (S && S.on) S.m++;
    \\            if (matchSelectorParts(c, list[s], list[s].length - 1, scope)) { out.push(c); break; }
    \\          }
    \\        }
    \\        walk(c);
    \\      }
    \\    })(this);
    \\    if (S && S.on) { S.c++; S.t += Date.now() - t0; }
    \\    return staticList(out);
    \\  };
    \\  Node.prototype.querySelector = function(sel){
    \\    __selRequired(arguments.length, 'querySelector');
    \\    var r = this.querySelectorAll(sel);
    \\    return r.length ? r[0] : null;
    \\  };
    \\  Node.prototype.matches = function(sel){
    \\    __selRequired(arguments.length, 'matches');
    \\    var list = parseSelectorList(sel);
    \\    for (var i = 0; i < list.length; i++) if (matchSelectorParts(this, list[i], list[i].length - 1, this)) return true;
    \\    return false;
    \\  };
    \\  Node.prototype.webkitMatchesSelector = Node.prototype.matches;
    \\  Node.prototype.msMatchesSelector = Node.prototype.matches;
    \\  Node.prototype.closest = function(sel){
    \\    __selRequired(arguments.length, 'closest');
    \\    var list = parseSelectorList(sel), n = this;
    \\    while (n && n.nodeType === 1) {
    \\      for (var i = 0; i < list.length; i++) {
    \\        if (matchSelectorParts(n, list[i], list[i].length - 1, this)) return n;
    \\      }
    \\      n = n.parentNode;
    \\    }
    \\    return null;
    \\  };
    \\  Node.prototype.getRootNode = function(opts){
    \\    var composed = !!(opts && opts.composed);
    \\    var n = this;
    \\    while (n.parentNode) n = n.parentNode;
    \\    // 我们的树模型里 document 不在 parentNode 链上（html 的 parentNode 是 null），
    \\    // 所以爬到 html 时按规范补一步回 document；detached 元素必须返回它自己，
    \\    // 用 documentElement === n 区分，不要拿 _doc 乱判。
    \\
    \\    // html.parentNode 就是那个裸 doc 节点，爬到 doc 自然停；但 WPT 比的是 JS 里
    \\    // 被 wrapRec 包过的 document，裸 doc !== document（实测 el.getRootNode()===document 为 false），
    \\    // 所以终局把裸 doc 换回 JS 那层。下面的 composed 循环也走这条收尾。
    \\    while (composed && n && n.host) {
    \\      n = n.host;
    \\      while (n.parentNode) n = n.parentNode;
    \\    }
    \\    if (n && n.nodeType === 9 && n === g.__rawDoc) n = g.document;
    \\    return n;
    \\  };
    \\  // ---- 影子 DOM（T7-W-SHADOW 批 1：最小闭环）----
    \\  // children 是每个节点上的普通数组，影子树挂在 ShadowRoot 自己的 children 上，
    \\  // 所以 childNodes / firstChild / querySelectorAll 天然看不到影子内容，不需要改遍历。
    \\  function ShadowRootCtor(){}
    \\  ShadowRootCtor.prototype = Object.create(Node.prototype);
    \\  ShadowRootCtor.prototype.constructor = ShadowRootCtor;
    \\  g.ShadowRoot = ShadowRootCtor;
    \\  Node.prototype.attachShadow = function(init){
    \\    if (!init || typeof init !== 'object') throw new TypeError('attachShadow: init is required');
    \\    var mode = String(init.mode);
    \\    if (mode !== 'open' && mode !== 'closed') {
    \\      domError('attachShadow: mode must be "open" or "closed"', 'TypeError');
    \\    }
    \\    if (this.__shadow) domError('attachShadow: the element already hosts a shadow root', 'NotSupportedError');
    \\    var sr = new Node('#document-fragment', false, '', 11);
    \\    Object.setPrototypeOf(sr, ShadowRootCtor.prototype);
    \\    sr.host = this;
    \\    sr.mode = mode;
    \\    sr.delegatesFocus = !!init.delegatesFocus;
    \\    sr.slotAssignment = init.slotAssignment ? String(init.slotAssignment) : 'named';
    \\    sr._doc = this._doc || __docOfNode(this);
    \\    this.__shadow = sr;
    \\    return sr;
    \\  };
    \\  Object.defineProperty(Node.prototype, 'shadowRoot', {
    \\    configurable: true,
    \\    get: function(){ return this.__shadow && this.__shadow.mode === 'open' ? this.__shadow : null; }
    \\  });
    \\  // ---- 命名空间查询（DOM 规范的 "locate a namespace"）----
    \\  // 两个坑：
    \\  // ① xml / xmlns 的兜底**只在元素上下文里生效**——DocumentFragment、doctype、detached 注释
    \\  //    查 'xml' 必须回 null（WPT Node-lookupNamespaceURI 专测这四条）。
    \\  // ② xmlns 声明要走**属性节点**（namespace = XMLNS），不能只看 _attrs 里的字符串键，
    \\  //    否则 setAttributeNS(XMLNS, 'xmlns:bar', …) 查不到。
    \\  Node.prototype.__locateNs = function(p){
    \\    var n = this;
    \\    // Attr 的上下文是它的 ownerElement（没挂上就是 null）
    \\    if (n.nodeType === 2) { n = n.ownerElement || null; }
    \\    else if (n.nodeType !== 1 && n.nodeType !== 9) {
    \\      // 注释/文本/Fragment 只看最近的元素祖先；走到 Document 就停——
    \\      // 不能借道 documentElement（WPT：挂在 document 上的注释不该继承根元素的 xmlns）
    \\      while (n && n.nodeType !== 1) {
    \\        if (n.nodeType === 9) return null;
    \\        n = n.parentNode || null;
    \\      }
    \\    }
    \\    if (n && n.nodeType === 9) n = n.documentElement || null;
    \\    if (!n || n.nodeType !== 1) return null;
    \\    while (n && n.nodeType === 1) {
    \\      if (p === 'xml') return XML_NS;
    \\      if (p === 'xmlns') return XMLNS_NS;
    \\      var ownNs = n.namespaceURI;
    \\      var ownP = (n._prefix === undefined || n._prefix === '') ? null : n._prefix;
    \\      if (ownNs && ownP === p) return ownNs;
    \\      var keys = n._attrs || {};
    \\      for (var k in keys) {
    \\        var a = n._attrNodes && n._attrNodes[k];
    \\        if (!a || a.namespaceURI !== XMLNS_NS) continue;
    \\        var ln = a.localName === undefined ? k : a.localName;
    \\        if (p === null ? ln === 'xmlns' : ln === p) return keys[k] || null;
    \\      }
    \\      n = n.parentNode;
    \\    }
    \\    return null;
    \\  };
    \\  Node.prototype.lookupNamespaceURI = function(prefix){
    \\    // null / undefined / '' 都表示「默认命名空间」——注意别把 null 转成字符串 "null"
    \\    var p = (prefix === undefined || prefix === null || prefix === '') ? null : String(prefix);
    \\    return this.__locateNs(p);
    \\  };
    \\  Node.prototype.isDefaultNamespace = function(ns){
    \\    var want = (ns === undefined || ns === null || ns === '') ? null : String(ns);
    \\    return this.lookupNamespaceURI(null) === want;
    \\  };
    \\  Node.prototype.lookupPrefix = function(ns){
    \\    var want = (ns === undefined || ns === null || ns === '') ? null : String(ns);
    \\    var n = this;
    \\    while (n && n.nodeType) {
    \\      if (n.nodeType === 1 && n.namespaceURI === want && n._prefix) return n._prefix;
    \\      if (n.nodeType === 9) { n = n.documentElement || null; continue; }
    \\      n = n.parentNode || null;
    \\    }
    \\    return null;
    \\  };
    \\  // ---- 事件系统（T7-E C2）----
    \\  // React 18 走根委托：只在容器上 addEventListener('click', fn, true/false)，
    \\  // 然后自己按 nativeEvent.target 建合成事件。所以这里要的不是完整 DOM 事件，
    \\  // 而是「能记住监听器 + 能按捕获/冒泡顺序调用 + target/currentTarget 正确」。
    \\  Node.prototype.addEventListener = function(type, fn, opts){
    \\    if (typeof fn !== 'function') return;
    \\    var cap = typeof opts === 'boolean' ? opts : !!(opts && opts.capture);
    \\    if (!this._ls) this._ls = {};
    \\    if (!this._ls[type]) this._ls[type] = [];
    \\    this._ls[type].push({ fn: fn, cap: cap });
    \\  };
    \\  Node.prototype.removeEventListener = function(type, fn, opts){
    \\    var cap = typeof opts === 'boolean' ? opts : !!(opts && opts.capture);
    \\    var arr = this._ls && this._ls[type];
    \\    if (!arr) return;
    \\    for (var i = 0; i < arr.length; i++) {
    \\      if (arr[i].fn === fn && arr[i].cap === cap) { arr.splice(i, 1); return; }
    \\    }
    \\  };

    \\  // ---- on* 事件属性（T7-F 引入）----
    \\  // 只挂事件表里最常见的这些。不做「任意 onxxx」是因为 Node 上没有统一的属性拦截口，
    \\  // 逐个 defineProperty 更可控，也方便以后单独给某个类型加语义（如 load 只触发一次）。
    \\  (function(){
    \\    var types = ["load", "error", "abort", "unload", "beforeunload", "message",
    \\                 "readystatechange", "scroll", "resize", "focus", "blur", "hashchange",
    \\                 "click", "dblclick", "auxclick", "contextmenu", "mousedown", "mouseup",
    \\                 "mousemove", "mouseover", "mouseout", "mouseenter", "mouseleave",
    \\                 "pointerdown", "pointerup", "pointermove", "pointerover", "pointerout",
    \\                 "pointerenter", "pointerleave", "pointercancel",
    \\                 "touchstart", "touchmove", "touchend", "touchcancel",
    \\                 "keydown", "keyup", "keypress", "input", "change", "submit", "reset",
    \\                 "focusin", "focusout", "wheel", "drag", "dragstart", "dragend",
    \\                 "dragenter", "dragleave", "dragover", "drop",
    \\                 "copy", "cut", "paste", "select", "selectstart",
    \\                 "animationend", "animationstart", "animationiteration",
    \\                 "transitionend", "transitionrun", "transitionstart",
    \\                 "toggle", "slotchange", "cancel", "close", "invalid", "search"];
    \\    for (var i = 0; i < types.length; i++) {
    \\      (function(t){
    \\        Object.defineProperty(Node.prototype, "on" + t, {
    \\          configurable: true,
    \\          get: function(){ return (this.__on && this.__on[t]) || null; },
    \\          set: function(v){ if (!this.__on) this.__on = {}; this.__on[t] = v; }
    \\        });
    \\      })(types[i]);
    \\    }
    \\  })();
    \\  function FunEvent(type, init){
    \\    init = init || {};
    \\    this.type = String(type);
    \\    // 规范里 EventInit 的 bubbles / cancelable 默认都是 false。
    \\    // 这里早先是 `init.bubbles !== false`（缺省为真），createEvent 出来的事件
    \\    // 一开始就是冒泡的，WPT 的 "bubbles should be initialized to false" 直接挂。
    \\    this.bubbles = !!init.bubbles;
    \\    this.cancelable = !!init.cancelable;
    \\    this.defaultPrevented = false;
    \\    this.target = null;
    \\    this.currentTarget = null;
    \\    this.eventPhase = 0;
    \\    this.isTrusted = false;
    \\    this.timeStamp = Date.now();
    \\    this.button = 0;
    \\    this.buttons = 1;
    \\    this.detail = 1;
    \\    this.clientX = init.clientX || 0;
    \\    this.clientY = init.clientY || 0;
    \\    this.pageX = this.clientX;
    \\    this.pageY = this.clientY;
    \\    this.screenX = this.clientX;
    \\    this.screenY = this.clientY;
    \\    this.ctrlKey = false; this.shiftKey = false; this.altKey = false; this.metaKey = false;
    \\    this.relatedTarget = null;
    \\    this.view = g;
    \\    this._stop = false;
    \\    this._stopNow = false;
    \\    this._path = [];
    \\  }
    \\  FunEvent.prototype.preventDefault = function(){ if (this.cancelable) this.defaultPrevented = true; };
    \\  FunEvent.prototype.stopPropagation = function(){ this._stop = true; };
    \\  FunEvent.prototype.stopImmediatePropagation = function(){ this._stop = true; this._stopNow = true; };
    \\  FunEvent.prototype.persist = function(){};
    \\  FunEvent.prototype.composedPath = function(){ return this._path; };
    \\  // createEvent + initEvent 的老路径：库里（和 WPT）大量用它，不实现就是 NOT_SUPPORTED
    \\  FunEvent.prototype.initEvent = function(type, bubbles, cancelable){
    \\    this.type = String(type);
    \\    this.bubbles = !!bubbles;
    \\    this.cancelable = !!cancelable;
    \\    this.defaultPrevented = false;
    \\    this._initialized = true;
    \\  };
    \\  FunEvent.prototype.initCustomEvent = function(type, bubbles, cancelable, detail){
    \\    this.initEvent(type, bubbles, cancelable);
    \\    this.detail = detail;
    \\  };
    \\  g.Event = FunEvent;
    \\  // 各事件接口必须是**不同的**构造函数，且各有自己的 prototype：
    \\  // WPT 直接断言 Object.getPrototypeOf(document.createEvent('MouseEvent')) === window.MouseEvent.prototype，
    \\  // 全都指向同一个 FunEvent.prototype 就永远过不去（Document-createEvent 一个文件 252 条）。
    \\  // 继承链照规范：Event ← UIEvent ← MouseEvent ← DragEvent，其余直接继承 Event。
    \\  function defEventIface(name, parent){
    \\    var C = function(type, init){ FunEvent.call(this, type === undefined ? '' : type, init); };
    \\    C.prototype = Object.create((parent || FunEvent).prototype);
    \\    C.prototype.constructor = C;
    \\    g[name] = C;
    \\    return C;
    \\  }
    \\  var EvUI = defEventIface('UIEvent', FunEvent);
    \\  var EvMouse = defEventIface('MouseEvent', EvUI);
    \\  defEventIface('DragEvent', EvMouse);
    \\  defEventIface('KeyboardEvent', EvUI);
    \\  defEventIface('FocusEvent', EvUI);
    \\  defEventIface('CompositionEvent', EvUI);
    \\  defEventIface('TextEvent', EvUI);
    \\  defEventIface('CustomEvent', FunEvent);
    \\  defEventIface('BeforeUnloadEvent', FunEvent);
    \\  defEventIface('HashChangeEvent', FunEvent);
    \\  defEventIface('MessageEvent', FunEvent);
    \\  defEventIface('StorageEvent', FunEvent);
    \\  defEventIface('DeviceMotionEvent', FunEvent);
    \\  defEventIface('DeviceOrientationEvent', FunEvent);
    \\  defEventIface('AnimationEvent', FunEvent);
    \\  defEventIface('TransitionEvent', FunEvent);
    \\  defEventIface('WheelEvent', EvMouse);
    \\  defEventIface('PointerEvent', EvMouse);
    \\  defEventIface('TouchEvent', EvUI);
    \\  function fireAll(target, ev, capture){
    \\    if (!target) return;
    \\    // on* 属性（`el.onload = fn`）：DOM 口径是在 target 上按冒泡相位调用，
    \\    // 且**先于** addEventListener 的监听器（WPT 只要求能收到，顺序细节后补）。
    \\    // 没有这条，iframe 的 onload 永远不响——T7-F 卡在这上面。
    \\    if (!capture && target.__on) {
    \\      var __h = target.__on[ev.type];
    \\      if (typeof __h === "function") {
    \\        ev.currentTarget = target;
    \\        try { __h.call(target, ev); }
    \\        catch (e) { g.__logs.push("on" + ev.type + ": " + e); }
    \\        if (ev._stopNow) return;
    \\      }
    \\    }
    \\    var arr = target && target._ls && target._ls[ev.type];
    \\    if (!arr) return;
    \\    for (var i = 0; i < arr.length; i++) {
    \\      if (ev._stopNow) return;
    \\      var l = arr[i];
    \\      if (l.cap !== capture) continue;
    \\      ev.currentTarget = target;
    \\      try { l.fn.call(target, ev); }
    \\      catch (e) { g.__logs.push('listener ' + ev.type + ': ' + e + ' @ ' + (e && e.stack)); }
    \\    }
    \\  }
    \\  function dispatchTo(target, ev){
    \\    var path = [];
    \\    var n = target;
    \\    while (n) {
    \\      path.push(n);
    \\      // 到文档就停：document 是套在裸文档外面的 Proxy，裸对象与 Proxy 的 nodeType 都是 9、
    \\      // _ls 也是同一份。按对象同一性收尾会把两者都塞进路径，同一个事件投递两次
    \\      // （探针实测：focusin 收到 2 次，ct 分别是 #document 和 doc）。
    \\      if (n.nodeType === 9) { path[path.length - 1] = doc; break; }
    \\      n = n.parentNode || (n === doc.body ? doc : null);
    \\    }
    \\    if (path.length === 0 || path[path.length - 1].nodeType !== 9) path.push(doc);
    \\    ev._path = path;
    \\    ev.target = target;
    \\    // 捕获：文档 -> target 的父
    \\    for (var i = path.length - 1; i >= 1 && !ev._stop; i--) {
    \\      ev.eventPhase = 1;
    \\      fireAll(path[i], ev, true);
    \\    }
    \\    // target：先捕获再冒泡
    \\    if (!ev._stop) {
    \\      ev.eventPhase = 2;
    \\      fireAll(target, ev, true);
    \\      if (!ev._stop) fireAll(target, ev, false);
    \\    }
    \\    // 冒泡：target 的父 -> 文档
    \\    if (ev.bubbles) {
    \\      for (var j = 1; j < path.length && !ev._stop; j++) {
    \\        ev.eventPhase = 3;
    \\        fireAll(path[j], ev, false);
    \\      }
    \\    }
    \\    ev.currentTarget = null;
    \\    ev.eventPhase = 0;
    \\    return !ev.defaultPrevented;
    \\  }
    \\  Node.prototype.dispatchEvent = function(ev){ return dispatchTo(this, ev); };
    \\  Object.defineProperty(Node.prototype, 'className', {
    \\    get: function(){ return this._attrs['class'] || ''; },
    \\    set: function(v){ this.setAttribute('class', v); }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'id', {
    \\    get: function(){ return this._attrs['id'] || ''; },
    \\    set: function(v){ this.setAttribute('id', v); }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'style', {
    \\    get: function(){
    \\      if (!this._styleStore) this._styleStore = {};
    \\      var raw = this._attrs ? this._attrs['style'] : undefined;
    \\      __cssParseInto(this._styleStore, raw === undefined ? '' : raw);
    \\      if (!this._styleProxy) {
    \\        var self = this;
    \\        this._styleProxy = new Proxy(this._styleStore, {
    \\          set: function(t, k, v){
    \\            if (typeof k === 'symbol') { t[k] = v; return true; }
    \\            t[k] = String(v);
    \\            try {
    \\              self.__flushStyle();
    \\            } catch (e) {
    \\              // 别静默吞：样式落不下去必须能在 __logs 里看见
    \\              g.__logs.push('styerr k=' + String(k) + ' v=' + String(v) + ' e=' + e);
    \\              throw e;
    \\            }
    \\            return true;
    \\          },
    \\          // CSSStyleDeclaration 的最小口径：属性名取值 + cssText/length/item/getPropertyValue/
    \\          // setProperty/removeProperty。取不到的一律回空串（规范如此，不是 undefined）
    \\          get: function(t, k){
    \\            if (typeof k === 'symbol') return t[k];
    \\            if (k === 'cssText') {
    \\              var out = '';
    \\              for (var q in t) out += self.__cssName(q) + ': ' + t[q] + '; ';
    \\              return out.replace(/\s+$/, '');
    \\            }
    \\            if (k === 'length') { var n = 0; for (var q1 in t) n++; return n; }
    \\            if (k === 'item') return function(i){ var j = 0; for (var q2 in t) { if (j === +i) return self.__cssName(q2); j++; } return ''; };
    \\            if (k === 'getPropertyValue') return function(p){ var v = t[__cssKey(p)]; return v === undefined ? '' : String(v); };
    \\            if (k === 'getPropertyPriority') return function(p){ return ''; };
    \\            if (k === 'setProperty') return function(p, v){ t[__cssKey(p)] = String(v); self.__flushStyle(); };
    \\            if (k === 'removeProperty') return function(p){ var kk = __cssKey(p), old = t[kk]; delete t[kk]; self.__flushStyle(); return old === undefined ? '' : String(old); };
    \\            var v2 = t[k];
    \\            return v2 === undefined ? '' : v2;
    \\          }
    \\        });
    \\      }
    \\      return this._styleProxy;
    \\    },
    \\    // style = "color:red" 是 [PutForwards=cssText]：必须真的写进 style 属性，
    \\    // 否则 toggleAttribute('style') 看不到它（WPT attributes.html 有这条）。
    \\    set: function(v){
    \\      this.setAttribute('style', String(v));
    \\      if (!this._styleStore) this._styleStore = {};
    \\      __cssParseInto(this._styleStore, String(v));
    \\    }
    \\  });
    \\  // classList 的 token 规则：空串是 SyntaxError、带空白是 InvalidCharacterError，
    \\  // 两者都必须在**写之前**抛，不能留下一条 attributes 记录（WPT 有专测「no mutation」）。
    \\  function __classTokens(args){
    \\    var out = [];
    \\    for (var i = 0; i < args.length; i++) {
    \\      var t = String(args[i]);
    \\      if (t === '') domError('classList: the token must not be empty', 'SyntaxError');
    \\      if (/[\t\n\f\r ]/.test(t)) domError('classList: the token must not contain whitespace', 'INVALID_CHARACTER_ERR');
    \\      out.push(t);
    \\    }
    \\    return out;
    \\  }
    \\  Object.defineProperty(Node.prototype, 'classList', {
    \\    // [PutForwards=value]：el.classList = 'x' 等价于 el.classList.value = 'x'（写 class 属性），
    \\    // 严格模式下没有 setter 会抛 TypeError，WPT 明着测这条。
    \\    set: function(v){ this.setAttribute('class', String(v)); },
    \\    get: function(){
    \\      var self = this;
    \\      // DOMTokenList 是「有序集合」：同一个 token 出现多次只算一个（WPT: 'a a' 的 length 期望 1）
    \\      function cur(){
    \\        var s = self._attrs['class'] || '';
    \\        var parts = s.split(/[\t\n\f\r ]+/), out = [];
    \\        for (var i = 0; i < parts.length; i++) {
    \\          var p = parts[i];
    \\          if (p && out.indexOf(p) < 0) out.push(p);
    \\        }
    \\        return out;
    \\      }
    \\      // add/remove 的 update steps 是「无条件把 token 集合写回 class 属性」：
    \\      // 同一个值再 add 一次、去掉一个不存在的 token，浏览器都会留一条 class 属性记录
    \\      // （WPT: classList.add: same value mutation / remove: missing token removal mutation）
    \\      function write(list){
    \\        var out = [];
    \\        for (var i = 0; i < list.length; i++) if (out.indexOf(list[i]) < 0) out.push(list[i]);
    \\        self.setAttribute('class', out.join(' '));
    \\      }
    \\      // classList[0] 这种下标读是 DOMTokenList 的 legacy indexed getter（WPT 直接下标断言），
    \\      // 对象是缓存的，所以每次取用前把 0..n-1 的数值属性刷成当前 token，旧的删掉。
    \\      function syncIndex(api){
    \\        var l = cur();
    \\        var old = api.__nat || 0;
    \\        for (var i = 0; i < l.length; i++) api[i] = l[i];
    \\        for (var j = l.length; j < old; j++) delete api[j];
    \\        if (!api.__natDef) { Object.defineProperty(api, '__nat', { value: 0, writable: true, enumerable: false }); api.__natDef = true; }
    \\        api.__nat = l.length;
    \\      }
    \\      if (self.__classListObj) { syncIndex(self.__classListObj); return self.__classListObj; }
    \\      // DOMTokenList 迭代器：values / keys / entries 三口径共用
    \\      function __classIter(list, kind){
    \\        var i = 0;
    \\        var it = {
    \\          next: function(){
    \\            if (i >= list.length) return { value: undefined, done: true };
    \\            var idx = i, v = list[i]; i++;
    \\            if (kind === 'entries') return { value: [idx, v], done: false };
    \\            return { value: v, done: false };
    \\          }
    \\        };
    \\        it[Symbol.iterator] = function(){ return it; };
    \\        return it;
    \\      }
    \\
    \\      var api = {
    \\        get length(){ return cur().length; },
    \\        item: function(i){ return cur()[i] || null; },
    \\        contains: function(x){ return cur().indexOf(String(x)) >= 0; },
    \\        // value / toString 给 class 属性**原值**：不去重、不改空白（WPT 比 '   a  a b'）
    \\        get value(){ var s = self._attrs['class']; return s === undefined ? '' : s; },
    \\        set value(v){ self.setAttribute('class', String(v)); },
    \\        toString: function(){ var s = self._attrs['class']; return s === undefined ? '' : s; },
    \\        add: function(){
    \\          var toks = __classTokens(arguments), list = cur();
    \\          for (var i = 0; i < toks.length; i++) if (list.indexOf(toks[i]) < 0) list.push(toks[i]);
    \\          write(list);
    \\        },
    \\        remove: function(){
    \\          var toks = __classTokens(arguments), list = cur();
    \\          for (var i = 0; i < toks.length; i++) {
    \\            var at = list.indexOf(toks[i]);
    \\            if (at >= 0) list.splice(at, 1);
    \\          }
    \\          write(list);
    \\        },
    \\        toggle: function(x, force){
    \\          var tk = __classTokens([x])[0], list = cur(), has = list.indexOf(tk) >= 0;
    \\          var want = (force === undefined) ? !has : !!force;
    \\          if (want === has) return has;
    \\          if (want) list.push(tk); else list.splice(list.indexOf(tk), 1);
    \\          write(list);
    \\          return want;
    \\        },
    \\        // replace：token 不在集合里 → false 且不动属性；在就换成 newToken（同值只返 true）
    \\        replace: function(t, nt){
    \\          var toks = __classTokens([t, nt]), a = toks[0], b = toks[1], list = cur(), at = list.indexOf(a);
    \\          if (at < 0) return false;
    \\          if (a !== b) { list[at] = b; write(list); }
    \\          return true;
    \\        },
    \\        // supports：先过 token 规则（该抛就抛），再恒 true
    \\        // supports 的规则和 add/remove 不同：空串抛 SyntaxError，带空白抛**TypeError**（规范原文），
    \\        // 用 __classTokens 会抛成 InvalidCharacterError，WPT 的 assert_throws_js(TypeError) 就过不去
    \\        supports: function(t){
    \\          var s = String(t);
    \\          if (s === '') domError('supports: the token must not be empty', 'SyntaxError');
    \\          if (/[\t\n\f\r ]/.test(s)) throw new TypeError('supports: the token must not contain whitespace');
    \\          return true;
    \\        },
    \\        forEach: function(fn, thisArg){
    \\          var l = cur();
    \\          for (var i = 0; i < l.length; i++) fn.call(thisArg, l[i], l[i], api);
    \\        },
    \\        entries: function(){ return __classIter(cur(), 'entries'); },
    \\        keys: function(){ return __classIter(cur(), 'keys'); },
    \\        values: function(){ return __classIter(cur(), 'values'); }
    \\      };
    \\      // 迭代器协议单挂，避免 for..in 把它扫进属性表
    \\      api[Symbol.iterator] = function(){ return __classIter(cur(), 'values'); };
    \\      self.__classListObj = api;
    \\      syncIndex(api);
    \\      return api;
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'textContent', {
    \\    get: function(){
    \\      if (this.nodeType === 3) return this._text;
    \\      if (this.nodeType === 8) return this._text;
    \\      var s = this._text;
    \\      for (var i = 0; i < this.children.length; i++) s += this.children[i].textContent;
    \\      return s;
    \\    },
    \\    set: function(v){
    \\      var str = String(v);
    \\      // 文本类节点：等价于改 data（不能把 children 清空那套用到自己身上）
    \\      if (this.nodeType === 3 || this.nodeType === 4 || this.nodeType === 7 || this.nodeType === 8) { this.data = str; return; }
    \\      var old = this.children.slice();
    \\      var o = this._text || '';
    \\      this.children = [];
    \\      var added = [];
    \\      // 规范：清空后要留**一个真 Text 子节点**。早先把文字存在元素自己的 _text 里，
    \\      // 结果 MutationObserver 拿不到 addedNodes，async_test 永远等不到回调（4 条 timeout）。
    \\      // g.__moTextChild === false 可退回老口径（出 DOWN 时的止损开关）。
    \\      if (g.__moTextChild === false) {
    \\        this._text = str;
    \\      } else {
    \\        this._text = '';
    \\        if (str !== '') {
    \\          var tn = new Node('#text', true, str, 3);
    \\          tn._doc = this._doc;
    \\          tn.parentNode = this;
    \\          this.children.push(tn);
    \\          added.push(tn);
    \\        }
    \\      }
    \\      __rangeChar(this, 0, o.length, str.length);
    \\      if (g.__moNotify && (old.length || added.length)) {
    \\        g.__moNotify(this, 'childList', { removed: old, added: added, prev: null, next: null });
    \\      }
    \\      this.__syncUp();
    \\    }
    \\  });
    \\  // React 更新文本走的是 textInstance.nodeValue = newText（不是 textContent），
    \\  // 所以这一条是「点一下数字变一下」的必经之路。litehtml 侧没有按文本节点改字
    \\  // 的 ABI，只能把父节点的内容整体重写一次。
    \\  Object.defineProperty(Node.prototype, 'nodeValue', {
    \\    get: function(){ return (this.nodeType === 3 || this.nodeType === 4 || this.nodeType === 7 || this.nodeType === 8) ? this._text : null; },
    \\    set: function(v){
    \\      if (this.nodeType !== 3 && this.nodeType !== 4 && this.nodeType !== 7 && this.nodeType !== 8) return;
    \\      var o = this._text;
    \\      this._text = String(v);
    \\      __rangeChar(this, 0, o.length, this._text.length);
    \\      this.__charNotify(o);
    \\      var p = this.parentNode;
    \\      if (p) p.__syncUp();
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'data', {
    \\    get: function(){ return (this.nodeType === 3 || this.nodeType === 4 || this.nodeType === 7 || this.nodeType === 8) ? this._text : null; },
    \\    set: function(v){
    \\      if (this.nodeType !== 3 && this.nodeType !== 4 && this.nodeType !== 7 && this.nodeType !== 8) return;
    \\      var o = this._text;
    \\      this._text = String(v);
    \\      __rangeChar(this, 0, o.length, this._text.length);
    \\      this.__charNotify(o);
    \\      if (this.parentNode) this.parentNode.__syncUp();
    \\    }
    \\  });
    \\  // WPT 跑测模式（runner 里先设 __wpt=1）：给原型和 document 套一层记录器，
    \\  // 谁读了不存在的成员就记一笔。QuickJS 的报错只有 "not a function"，没有属性名，
    \\  // 不这么做就只能靠猜缺哪个 API。
    \\  // 注意：必须在创建 doc.body 之前换掉 Node.prototype，否则已建实例的 __proto__
    \\  // 还是旧对象，`document.body instanceof Node` 会变成 false（实测掉了 7 条通过）。
    \\  if (g.__wpt) {
    \\    var miss = g.__missing = {};
    \\    // 判「缺 API」要三层，缺一层就会把「这个对象此刻没有」记成「实现里没有」：
    \\    //   ① 原型链上有没有 —— `k in t`（t 就是 Node.prototype，`in` 本来就沿链）；
    \\    //   ② 实例自有属性有没有 —— parentNode / children / nodeType 这些真实 DOM 里挂实例上，
    \\    //      从不在原型上；构造时用 __noteOwn 把名字登记进 KNOWN；
    \\    //   ③ 内部字段不算缺 API —— _text / _attrNodes / __p 一律 `_` 开头，直接跳过。
    \\    // 2026-12-20 之前的旧判据只有 ①：11,005 次命中里 10,741 次（97.6%）是噪音，
    \\    // 光 Node.parentNode 就 6,298 次 —— 那是「这个节点没有父节点」，不是「没实现 parentNode」。
    \\    var KNOWN = g.__known = {};
    \\    var NON_API = { toJSON: 1, then: 1, toPrimitive: 1, inspect: 1, constructor: 1 };
    \\    g.__noteOwn = function(o){
    \\      var n = Object.getOwnPropertyNames(o);
    \\      for (var i = 0; i < n.length; i++) KNOWN[n[i]] = 1;
    \\    };
    \\    function wrapRec(o, tag){
    \\      return new Proxy(o, {
    \\        get: function(t, k, r){
    \\          // 必须把 receiver 传进去：直接写 t[k] 会让 getter 里的 this 变成裸对象，
    \\          // 少数用例（textContent 之类）的行为会跟着变（实测通过数 36 -> 29）。
    \\          var v = Reflect.get(t, k, r);
    \\          if (v === undefined && typeof k === 'string' && !(k in t) && !KNOWN[k]
    \\              && !NON_API[k] && k.charCodeAt(0) !== 95) {
    \\            var key = tag + '.' + k;
    \\            miss[key] = (miss[key] || 0) + 1;
    \\          }
    \\          return v;
    \\        }
    \\      });
    \\    }
    \\    g.__wrapRec = wrapRec;
    \\    Node.prototype = wrapRec(Node.prototype, 'Node');
    \\  }
    \\  // ---- Attr ----
    \\  // 属性节点（nodeType 2）：WPT 的 attributes / NamedNodeMap 一堆用例要真对象。
    \\  // 原型单独一层：既能 `attr instanceof Attr`，又保留 Object 的 hasOwnProperty 等。
    \\  var ATTR_PROTO = Object.create(Object.prototype);
    \\  ATTR_PROTO.cloneNode = function(deep){
    \\    var c = makeAttr(this._doc, this.namespaceURI, this.name, this.value);
    \\    return c;
    \\  };
    \\  ATTR_PROTO.hasChildNodes = function(){ return false; };
    \\  // Attr 也是 Node：命名空间查询要跟着走（挂上 ownerElement 后能借到元素的 xmlns）
    \\  ATTR_PROTO.__locateNs = Node.prototype.__locateNs;
    \\  ATTR_PROTO.lookupNamespaceURI = Node.prototype.lookupNamespaceURI;
    \\  ATTR_PROTO.isDefaultNamespace = Node.prototype.isDefaultNamespace;
    \\  ATTR_PROTO.lookupPrefix = Node.prototype.lookupPrefix;
    \\  Object.defineProperty(ATTR_PROTO, 'baseURI', {
    \\    get: function(){ return (this._doc && this._doc.URL) || 'about:blank'; }
    \\  });
    \\  Object.defineProperty(ATTR_PROTO, 'isConnected', {
    \\    get: function(){ var e = this.ownerElement; return e ? e.isConnected : false; }
    \\  });
    \\  ATTR_PROTO.getAttributeNames = function(){ return this.ownerElement ? this.ownerElement.getAttributeNames() : []; };
    \\  // Attr.value 必须是访问器：WPT 的 mutationobservers tests 用 attr.value = ... 触发记录，
    \\  // 早先是普通数据属性，赋值既不通知也不上屏（attributes.value 两条用例整条 timeout）。
    \\  Object.defineProperty(ATTR_PROTO, 'value', {
    \\    get: function(){ return this._value === undefined ? '' : this._value; },
    \\    set: function(v){
    \\      var nv = String(v);
    \\      var ov = this._value === undefined ? '' : this._value;
    \\      this._value = nv;
    \\      var el = this.ownerElement;
    \\      if (!el) return;
    \\      el._attrs[this.name] = nv;
    \\      if (g.__moNotify) {
    \\        g.__moNotify(el, 'attributes', { name: this.name, oldValue: ov });
    \\      }
    \\      if (el.__p) __zf_setattr(el.__p, this.name, nv); else el.__syncUp();
    \\    }
    \\  });
    \\  // Attr 的 ownerDocument 必须是**现算**的：收养之后它得跟着变。
    \\  // 早先是创建时写死一个自有属性，adoptNode / 跨文档插入都改不动它（WPT adoptNode 4 条栽在这）。
    \\  Object.defineProperty(ATTR_PROTO, 'ownerDocument', {
    \\    get: function(){
    \\      var dd = this._doc;
    \\      // 主文档在 __wpt 模式下包了一层 Proxy，比的却是裸对象 —— 跟 Node 那条同口径
    \\      if (dd && dd.__mainDoc === true && g.document) return g.document;
    \\      return dd || null;
    \\    }
    \\  });
    \\  function makeAttr(ownerDoc, ns, name, value){
    \\    var fq = String(name);
    \\    var xmlns = (ns === undefined || ns === null || ns === '') ? null : String(ns);
    \\    // 只有带命名空间才拆前缀：setAttribute("pre:fix") 的 localName 规范就是 "pre:fix"
    \\    var parts = xmlns === null ? [fq] : fq.split(':');
    \\    var a = Object.create(ATTR_PROTO);
    \\    a.nodeType = 2;
    \\    a.name = fq;
    \\    a.nodeName = fq;
    \\    a.localName = parts.length > 1 ? parts[1] : fq;
    \\    a.prefix = parts.length > 1 ? parts[0] : null;
    \\    a.namespaceURI = xmlns;
    \\    a.value = value === undefined ? '' : String(value);
    \\    a.specified = true;
    \\    a.ownerElement = null;
    \\    a._doc = ownerDoc || null;
    \\    // textContent / nodeValue 对 Attr 就是它的值（WPT 的 attributes 用例会读）
    \\    Object.defineProperty(a, 'textContent', {
    \\      get: function(){ return a.value; },
    \\      set: function(v){ a.value = String(v); if (a.ownerElement) a.ownerElement.setAttribute(a.name, a.value); }
    \\    });
    \\    Object.defineProperty(a, 'nodeValue', {
    \\      get: function(){ return a.value; },
    \\      set: function(v){ a.value = String(v); if (a.ownerElement) a.ownerElement.setAttribute(a.name, a.value); }
    \\    });
    \\    return a;
    \\  }
    \\  // 文档的 title 是 head>title 的文本，不是独立字段：浅克隆出来的文档没有 head，
    \\  // 读 title 必须给空串（WPT Node-cloneNode 的 createHTMLDocument 用例就这么比）。
    \\  function __defDocTitle(d){
    \\    Object.defineProperty(d, 'title', {
    \\      configurable: true,
    \\      get: function(){
    \\        var h = d.head || null;
    \\        if (h) {
    \\          for (var i = 0; i < h.children.length; i++) {
    \\            var c = h.children[i];
    \\            if (c.nodeType === 1 && c.tagName === 'TITLE') return c.textContent;
    \\          }
    \\        }
    \\        return '';
    \\      },
    \\      set: function(v){
    \\        var h = d.head || null;
    \\        if (!h) return;
    \\        for (var i = 0; i < h.children.length; i++) {
    \\          var c = h.children[i];
    \\          if (c.nodeType === 1 && c.tagName === 'TITLE') { c.textContent = String(v); return; }
    \\        }
    \\        var ti = d.createElement('title');
    \\        ti.appendChild(d.createTextNode(String(v)));
    \\        h.appendChild(ti);
    \\      }
    \\    });
    \\  }
    \\  // ---- 文档工厂 ----
    \\  // 元素默认落在哪个命名空间，取决于**文档类型**（HTML/XHTML 文档 → XHTML 命名空间；
    \\  // XML/SVG 文档 → null）。WPT Document-createElement-namespace.html 整篇都在测这条。
    \\  function __docElemNs(d){
    \\    var ct = d && d.contentType;
    \\    if (ct === 'text/html' || ct === 'application/xhtml+xml') return 'http://www.w3.org/1999/xhtml';
    \\    return null;
    \\  }
    \\  function __makeDoctype(d, name, publicId, systemId){
    \\    var dt = new Node('#doctype', false, '', 10);
    \\    dt.name = String(name);
    \\    dt.publicId = publicId === undefined ? '' : String(publicId);
    \\    dt.systemId = systemId === undefined ? '' : String(systemId);
    \\    dt.nodeName = dt.name;
    \\    dt._doc = d;
    \\    return dt;
    \\  }
    \\  // WPT 到处用 document.implementation.createHTMLDocument()，拿到的必须是「另一个文档」：
    \\  // 节点要带 _doc，ownerDocument 才能正确回答（adoption 类用例全靠这个）。
  \\  // ---- 文档 / DOMImplementation 的方法表 ----
  \\  // 原来这些工厂方法是 newDocument() 里逐份写进**自有属性**的（每个文档一套函数对象）。
  \\  // 后果：WPT 拿 inner.Document.prototype.createTextNode.call(document, 'x') 跨窗口借工厂方法，
  \\  // 原型上查不到 → 'cannot read property apply of undefined'（node-creation-realm 10 条）。
  \\  // 现在挂到原型上：函数首行 `var d = this;` 取目标文档，函数体一个字没改。
  \\  var DOC_PROTO = Object.create(Node.prototype);
    \\  DOC_PROTO.createElement = function(t){ var d = this;
    \\      var raw = String(t);
    \\      // Q14：名字校验先于建节点（name-validation.html 逐码点位枚举，先抛再谈别的）
    \\      if (!__validElemLocal(raw)) domError('createElement: invalid tag name ' + raw, 'INVALID_CHARACTER_ERR');
    \\      // 只有 HTML 文档才把标签名折小写：XML/XHTML 文档的 createElement 保留原样大小写
    \\      //（WPT createDocument 的 metadata 用例直接比 createElement("DIV").localName === "DIV"）
    \\      var ln = docIsHTMLNode(d) ? asciiLower(raw) : raw;
    \\      var n = (g.HTMLIFrameElement && ln === 'iframe') ? g.HTMLIFrameElement() : new Node(ln, false, '');
    \\      n._ln = ln;
    \\      n._doc = d; n._ns = (d.__nsForCreate !== undefined) ? d.__nsForCreate : __docElemNs(d); return n; };
    \\  DOC_PROTO.createElementNS = function(ns, t){ var d = this;
    \\      var s = String(t), pr = __splitQName(s);
    \\      // 顺序照规范：先 qualified name 的字符校验（InvalidCharacterError），再命名空间约束（NamespaceError）。
    \\      // 只按**第一个**冒号切：'f:o:o' 的 localName 是 'o:o'，而 XML Name 生产式允许冒号，
    \\      // 所以它属于「有前缀、没给命名空间」→ NamespaceError，不是字符错。
    \\      // 反过来「首字符就是冒号」(:foo) 和「尾部冒号、局部名为空」(foo:) 才是 InvalidCharacterError。
    \\      if (pr[1] === '' || (pr[0] === null && s.indexOf(':') >= 0)) domError('createElementNS: invalid qualified name ' + s, 'INVALID_CHARACTER_ERR');
    \\      if (pr[0] !== null && !__validNSPrefix(pr[0])) domError('createElementNS: invalid prefix in ' + s, 'INVALID_CHARACTER_ERR');
    \\      if (!__validElemLocal(pr[1])) domError('createElementNS: invalid local name ' + s, 'INVALID_CHARACTER_ERR');
    \\      var norm = __nsValidate('createElementNS', ns, s, pr);
    \\      var n = new Node(pr[1], false, '');
    \\      n._doc = d;
    \\      n._ns = norm;
    \\      // localName 原样保留大小写（WPT：createElementNS('test','BODY') 的 localName 是 'BODY'）
    \\      n._ln = pr[1];
    \\      if (pr[0] !== null) { n._prefix = pr[0]; n.tagName = s; n.nodeName = s; }
    \\      return n;
    \\    };
    \\  DOC_PROTO.createTextNode = function(t){ var d = this; var n = new Node('#text', true, t); n._doc = d; return n; };
    \\  DOC_PROTO.createComment = function(t){ var d = this; var n = new Node('#comment', false, t, 8); n._doc = d; return n; };
    \\  DOC_PROTO.createDocumentFragment = function(){ var d = this; var n = new Node('#document-fragment', false, '', 11); n._doc = d; return n; };
    \\  DOC_PROTO.createAttribute = function(name){ var d = this;
    \\      var n = String(name);
    \\      if (!isValidName(n)) domError('createAttribute: invalid name ' + n, 'INVALID_CHARACTER_ERR');
    \\      return makeAttr(d, null, n, ''); };
    \\  DOC_PROTO.createAttributeNS = function(ns, name){ var d = this;
    \\      var q = String(name), pr = __splitQName(q);
    \\      // 口径同 createElementNS：只按第一个冒号切，局部名允许带冒号
    \\      if (pr[1] === '' || (pr[0] === null && q.indexOf(':') >= 0)) domError('createAttributeNS: invalid qualified name ' + q, 'INVALID_CHARACTER_ERR');
    \\      if (pr[0] !== null && !__validNSPrefix(pr[0])) domError('createAttributeNS: invalid prefix in ' + q, 'INVALID_CHARACTER_ERR');
    \\      if (!isValidName(pr[1])) domError('createAttributeNS: invalid local name ' + q, 'INVALID_CHARACTER_ERR');
    \\      var norm = __nsValidate('createAttributeNS', ns, q, pr);
    \\      return makeAttr(d, norm, q, ''); };
    \\  DOC_PROTO.createProcessingInstruction = function(target, data){ var d = this;
    \\      // target 必须是 XML Name（'0A' / '-A' / 'A B' / 非 ASCII 起始字符全要抛），
    \\      // data 里出现 '?>' 会提前闭合 PI，同样 InvalidCharacterError。
    \\      if (!__isXMLName(String(target))) domError('createProcessingInstruction: invalid target ' + String(target), 'INVALID_CHARACTER_ERR');
    \\      var dstr = data === undefined ? '' : String(data);
    \\      if (dstr.indexOf('?>') >= 0) domError('createProcessingInstruction: data must not contain "?>"', 'INVALID_CHARACTER_ERR');
    \\      var n = new Node('#processing-instruction', false, dstr, 7);
    \\      n.target = String(target);
    \\      n.nodeName = n.target;
    \\      n._doc = d;
    \\      return installPIAttrs(n);
    \\    };
    \\  DOC_PROTO.createCDATASection = function(data){ var d = this; var n = new Node('#cdata-section', false, data === undefined ? '' : String(data), 4); n._doc = d; return n; };
    \\  DOC_PROTO.adoptNode = function(node){ var d = this;
    \\      if (arguments.length < 1) throw new TypeError('adoptNode: 1 argument required');
    \\      if (!node || node.nodeType === undefined) throw new TypeError('adoptNode: node is not a Node');
    \\      // 文档不能被收养（规范 NOT_SUPPORTED_ERR，用例专测「Adopting a Document should throw」）
    \\      if (node.nodeType === 9) domError('adoptNode: documents cannot be adopted', 'NOT_SUPPORTED_ERR');
    \\      if (node.parentNode) node.parentNode.removeChild(node);
    \\      return __setDocDeep(node, d);
    \\    };
    \\  DOC_PROTO.importNode = function(node, deep){ var d = this;
    \\      if (!node || node.nodeType === undefined) throw new TypeError('importNode: node is required');
    \\      // 必须是副本：同一个对象换个文档是 adoptNode 干的活（WPT 直接比 ownerDocument）
    \\      var c = node.cloneNode(deep === undefined ? false : !!deep);
    \\      return __setDocDeep(c, d);
    \\    };
    \\  DOC_PROTO.createEvent = function(name){ var d = this;
    \\    var n = String(name).toLowerCase();
    \\    var iface = CREATE_EVENT_ALIASES[n];
    \\    if (!iface) domError('createEvent: unsupported interface ' + name, 'NOT_SUPPORTED_ERR');
    \\    // 直接拿接口 prototype 造对象（不走构造函数），再把初始态压成规范值：
    \\    // type ''、target/currentTarget null、eventPhase 0、bubbles/cancelable/defaultPrevented/isTrusted 全 false。
    \\    var ev = Object.create(g[iface].prototype);
    \\    FunEvent.call(ev, '', { bubbles: false, cancelable: false });
    \\    ev.type = '';
    \\    ev.target = null;
    \\    ev.currentTarget = null;
    \\    ev.eventPhase = 0;
    \\    ev.defaultPrevented = false;
    \\    ev.isTrusted = false;
    \\    return ev;
    \\  };
    \\  DOC_PROTO.querySelector = function(){ var d = this; return Node.prototype.querySelector.apply(d, arguments); };
    \\  DOC_PROTO.querySelectorAll = function(){ var d = this; return Node.prototype.querySelectorAll.apply(d, arguments); };
    \\  DOC_PROTO.getElementsByTagNameNS = function(ns, local){ var d = this; return Node.prototype.getElementsByTagNameNS.call(d, ns, local); };
    \\  DOC_PROTO.dispatchEvent = function(ev){ var d = this; return dispatchTo(d, ev); };

  \\var CREATE_EVENT_ALIASES = {
  \\event: 'Event', events: 'Event', htmlevents: 'Event', svgevents: 'Event',
  \\uievent: 'UIEvent', uievents: 'UIEvent',
  \\mouseevent: 'MouseEvent', mouseevents: 'MouseEvent',
  \\keyboardevent: 'KeyboardEvent', focusevent: 'FocusEvent',
  \\compositionevent: 'CompositionEvent', textevent: 'TextEvent',
  \\customevent: 'CustomEvent',
  \\beforeunloadevent: 'BeforeUnloadEvent', hashchangeevent: 'HashChangeEvent',
  \\messageevent: 'MessageEvent', storageevent: 'StorageEvent',
  \\devicemotionevent: 'DeviceMotionEvent', deviceorientationevent: 'DeviceOrientationEvent',
  \\dragevent: 'DragEvent', touchevent: 'TouchEvent'
  \\};

  \\  // DOMImplementation 同理：方法要能从原型上查到，而「关联文档」由调用时的 this.__doc 定
  \\  //（createDocumentType 造的 doctype 归 this.__doc，不是闭包里写死的那一份）。
  \\  var IMPL_PROTO = {
    \\hasFeature: function(){ var d = this.__doc; return true; },
    \\createDocumentType: function(name, publicId, systemId){ var d = this.__doc;
    \\var q = String(name);
    \\if (!__validDoctypeName(q)) domError('createDocumentType: invalid name ' + q, 'INVALID_CHARACTER_ERR');
    \\return __makeDoctype(d, q, publicId, systemId);
    \\},
    \\createDocument: function(ns, qname, doctype){ var d = this.__doc;
    \\// 实测口径：前两个参数必需、doctype 可省。
    \\// createDocument() / createDocument('') 要抛 TypeError（WPT 有专测），
    \\// 但 attributes.html 里有 createDocument(null, "") 这种两参调用，必须放行。
    \\if (arguments.length < 2) throw new TypeError('createDocument: 2 arguments required');
    \\if (doctype === undefined) doctype = null;
    \\// doctype 只接受 DocumentType / Document / null（用例直接传 false 测 TypeError）
    \\if (doctype !== null && (typeof doctype !== 'object' ||
    \\(doctype.nodeType !== 10 && doctype.nodeType !== 9))) {
    \\throw new TypeError('createDocument: doctype is not a DocumentType');
    \\}
    \\// 拿到手的必须是 XMLDocument（原型族），不是 HTML 文档
    \\var nd = newDocument(g.XMLDocument ? g.XMLDocument.prototype : Node.prototype);
    \\// contentType 由根元素命名空间定：XHTML → application/xhtml+xml，SVG → image/svg+xml，
    \\// 其余一律 application/xml（WPT 逐条比 contentType，也用它推 createElement 的命名空间）
    \\var n0 = (ns === null || ns === undefined || ns === '') ? null : String(ns);
    \\nd.contentType = n0 === 'http://www.w3.org/1999/xhtml' ? 'application/xhtml+xml'
    \\: (n0 === 'http://www.w3.org/2000/svg' ? 'image/svg+xml' : 'application/xml');
    \\// 空壳起步：XML 文档没有 head/body，也没有现成的根元素
    \\nd.children.length = 0;
    \\nd.documentElement = null;
    \\nd.body = null;
    \\nd.head = null;
    \\nd.doctype = null;
    \\// 根元素走 createElementNS：qualifiedName 校验与命名空间约束和它完全一致
    \\var rootEl = null;
    \\// 注意 qualifiedName 传 undefined 时按 WebIDL 转成字符串 "undefined"（要建根元素），
    \\// 只有 null 和空串才是「不要根元素」——WPT 拿 [null,undefined,null] 专测这条
    \\if (qname !== null && String(qname) !== '') rootEl = nd.createElementNS(n0, qname);
    \\// doctype 必须是第一个孩子，且要**收养**：换 ownerDocument、从原父节点摘下
    \\//（用例专门拿「已经挂在别的文档上的 doctype」试这条）
    \\if (doctype) {
    \\if (doctype.parentNode) doctype.parentNode.removeChild(doctype);
    \\__setDocDeep(doctype, nd);
    \\doctype.parentNode = nd;
    \\nd.children.push(doctype);
    \\nd.doctype = doctype;
    \\}
    \\if (rootEl) {
    \\rootEl.parentNode = nd;
    \\rootEl._doc = nd;
    \\nd.children.push(rootEl);
    \\nd.documentElement = rootEl;
    \\}
    \\return nd;
    \\},
    \\createHTMLDocument: function(title){ var d = this.__doc;
    \\var nd = newDocument();
    \\nd.contentType = 'text/html';
    \\nd.doctype = __makeDoctype(nd, 'html', '', '');
    \\nd.children.unshift(nd.doctype);
    \\nd.doctype.parentNode = nd;
    \\if (title !== undefined) {
    \\var ti = nd.createElement('title');
    \\var tx = nd.createTextNode(String(title));
    \\ti.children.push(tx);
    \\tx.parentNode = ti;
    \\nd.head.children.push(ti);
    \\ti.parentNode = nd.head;
    \\}
    \\return nd;
    \\}
  \\  };

    \\  function newDocument(proto){
    \\    // 用 Node.prototype 当原型：childNodes / appendChild / getElementsByTagName / firstChild
    \\    // 这些全部白拿，不用在 document 上手抄一遍。
    \\    // 原型可以换：createDocument 造出来的必须是 XMLDocument（WPT 直接比 Object.getPrototypeOf）
    \\    var d = Object.create(proto || DOC_PROTO);
    \\    d.body = new Node('body', false, '');
    \\    d.head = new Node('head', false, '');
    \\    d.documentElement = new Node('html', false, '');
    \\    d.children = [d.documentElement];
    \\    // __nsForCreate 只有 iframe 子文档会设（typeof 判存在，主文档仍按根元素推）
    \\  // createEvent 的别名表（键一律小写，查表前把入参 toLowerCase）：
    \\  // 值是该别名对应的接口名。复数形式只认表里写明的（Events / MouseEvents / HTMLEvents / SVGEvents / UIEvents），
    \\  // 其余复数一律 NOT_SUPPORTED_ERR —— WPT 专门拿 MouseEventss 这类做反例。
    \\  // 注意：WheelEvent / PointerEvent / AnimationEvent / TransitionEvent 虽然也是全局构造函数，
    \\  // 但**不在** createEvent 的 legacy 别名表里，传进去必须抛 NOT_SUPPORTED_ERR
    \\  // （WPT 有 4 条专门测这个，加了反而错）。
    \\    // 必须透传 arguments：写成 call(d, s) 时无参调用会变成 call(d, undefined)，
    \\    // 参数检查看到 1 个实参，WPT 的 Document.querySelector no parameter 用例就判成「没抛」。
    \\    d.contentType = 'text/html';
    \\    d.nodeType = 9;
    \\    d.nodeName = '#document';
    \\    d.tagName = '#document';
    \\    Object.defineProperty(d, 'ownerDocument', { value: null, writable: true });
    \\    d._doc = d;
    \\    __defDocTitle(d);
    \\    // 文档元信息：WPT 的 Node-cloneNode 会把整份文档克隆出来逐字段比
    \\    d.charset = 'UTF-8';
    \\    d.characterSet = 'UTF-8';
    \\    d.inputEncoding = 'UTF-8';
    \\    d.contentType = 'text/html';
    \\    d.compatMode = 'CSS1Compat';
    \\    d.URL = 'about:blank';
    \\    d.documentURI = 'about:blank';
    \\    // 没有浏览上下文的文档（createDocument 系列）location 是 null；主文档在 g.location 建好后再接上
    \\    d.location = null;
    \\    d.doctype = null;
    \\    d.readyState = 'complete';
    \\    d.documentElement._doc = d;
    \\    d.head._doc = d;
    \\    d.body._doc = d;
    \\    d.documentElement.children.push(d.head, d.body);
    \\    d.head.parentNode = d.documentElement;
    \\    d.body.parentNode = d.documentElement;
    \\    d.documentElement.parentNode = d;   // 事件冒泡要能一路走到 document
    \\    d.activeElement = d.body;
    \\    // DocumentType / Document 构造：够 createDocumentType 与 doctype 字段用
    \\    d.implementation = Object.create(IMPL_PROTO);
    \\    d.implementation.__doc = d;
    \\    return d;
    \\  }
    \\  var doc = newDocument();
    \\  // 主文档也要有 doctype：WPT 直接拿 document.doctype 当节点查命名空间（见 Node-lookupNamespaceURI）
    \\  doc.doctype = __makeDoctype(doc, 'html', '', '');
    \\  doc.body.__p = __zf_body();
    \\  // ---- 初始树镜像（C16）：把 litehtml 已经解析好的树搬进 JS 层并贴 __p ----
    \\  // 不镜像的话 document 是空壳：getElementById('root') / querySelector('#app') 全拿不到，
    \\  // React/Vue 在真页面上无从挂载（探针里能过，是因为它自己 createElement 建树）。
    \\  function __mirrorKids(jsParent, nativePtr){
    \\    var n = __zf_child_count(nativePtr);
    \\    for (var i = 0; i < n; i++) {
    \\      var cp = __zf_child_at2(nativePtr, i);
    \\      if (!cp) continue;
    \\      var c;
    \\      if (__zf_is_text(cp)) {
    \\        c = new Node('#text', true, __zf_text(cp));
    \\      } else {
    \\        c = new Node(__zf_tag(cp) || '#unknown', false, '');
    \\        var dump = String(__zf_attrs(cp) || '');
    \\        if (dump) {
    \\          var pairs = dump.split('\u001e');
    \\          for (var a = 0; a < pairs.length; a++) {
    \\            var kv = pairs[a].split('\u001f');
    \\            if (kv.length === 2 && kv[0]) c._attrs[kv[0].toLowerCase()] = kv[1];
    \\          }
    \\        }
    \\      }
    \\      c.__p = cp;
    \\      c._doc = jsParent._doc || (jsParent.nodeType === 9 ? jsParent : null);
    \\      c.parentNode = jsParent;
    \\      jsParent.children.push(c);
    \\      g.__byPtr[cp] = c;
    \\      if (c.nodeType === 1) __mirrorKids(c, cp);
    \\    }
    \\  }
    \\  var __rootP = __zf_root();
    \\  if (__rootP) {
    \\    var __he = doc.documentElement;
    \\    __he.__p = __rootP;
    \\    __he._doc = doc;
    \\    // 根元素自己的属性也必须搬：litehtml 的 <html id="html" lang="en"> 不贴的话，
    \\    // documentElement.getAttribute('id') 恒为 null —— WPT 的 html / body / :root / :lang 全判错。
    \\    var __hdump = String(__zf_attrs(__rootP) || '');
    \\    if (__hdump) {
    \\      var __hpairs = __hdump.split('\u001e');
    \\      for (var __ha = 0; __ha < __hpairs.length; __ha++) {
    \\        var __hkv = __hpairs[__ha].split('\u001f');
    \\        if (__hkv.length === 2 && __hkv[0]) __he._attrs[__hkv[0].toLowerCase()] = __hkv[1];
    \\      }
    \\    }
    \\    g.__byPtr[__rootP] = __he;
    \\    __mirrorKids(__he, __rootP);
    \\    // litehtml 里 html 下面就是 head / body 两个普通元素，重认一下
    \\    for (var __hi = 0; __hi < __he.children.length; __hi++) {
    \\      var __hk = __he.children[__hi];
    \\      if (__hk.nodeType !== 1) continue;
    \\      if (__hk.tagName === 'HEAD') { __hk._doc = doc; doc.head = __hk; }
    \\      if (__hk.tagName === 'BODY') { __hk._doc = doc; doc.body = __hk; doc.activeElement = __hk; }
    \\    }
    \\  }
    \\  if (typeof __namedRescan === "function") { try { __namedRescan(doc); } catch (e) {} }

    \\  // React 的事件委托会顺着 ownerDocument 去找 document（listenToAllSupportedEvents 里
    \\  // `var b = 9 === a.nodeType ? a : a.ownerDocument;`），节点没这个属性就直接炸。
    \\  Object.defineProperty(Node.prototype, 'ownerDocument', {
    \\    get: function(){
    \\      var dd = this._doc;
    \\      // 主文档在 __wpt 模式下会被 Proxy 包一层，而元素的 _doc 指向裸对象。
    \\      // 不统一回 g.document 的话 `assert_equals(el.ownerDocument, document)` 永远失败
    \\      // （两边的 show() 都打成 "[object Object]"，看不出差在哪，实测 28 条栽在这）。
    \\      if (dd && dd.__mainDoc === true && g.document) return g.document;
    \\      return dd || doc;
    \\    }
    \\  });
    \\  doc.nodeType = 9;
    \\  doc.nodeName = '#document';
    \\  doc.tagName = '#document';
    \\  doc.ownerDocument = null;
    \\  doc.__mainDoc = true;
    \\  g.document = doc;
    \\  // 浏览器里 DOM 接口都是全局构造器，库到处拿它们做 instanceof（React 的
    \\  // getActiveElementDeep 就会写 `b instanceof a.HTMLIFrameElement`）。
    \\  // 我们没有真接口，就把元素类的构造器直接指向 Node，让 instanceof 成立；
    \\  // HTMLIFrameElement 必须是另一个空函数——否则那个 for 循环永远退不出去。
    \\  g.Node = Node;
    \\  // Node 的 nodeType / compareDocumentPosition 常量。WPT 到处引用
    \\  // Node.PROCESSING_INSTRUCTION_NODE 这类名字，缺一个就整条断言"expected undefined"。
    \\  (function(){
    \\    var konst = {
    \\      ELEMENT_NODE: 1, ATTRIBUTE_NODE: 2, TEXT_NODE: 3, CDATA_SECTION_NODE: 4,
    \\      ENTITY_REFERENCE_NODE: 5, ENTITY_NODE: 6, PROCESSING_INSTRUCTION_NODE: 7,
    \\      COMMENT_NODE: 8, DOCUMENT_NODE: 9, DOCUMENT_TYPE_NODE: 10,
    \\      DOCUMENT_FRAGMENT_NODE: 11, NOTATION_NODE: 12,
    \\      DOCUMENT_POSITION_DISCONNECTED: 1, DOCUMENT_POSITION_PRECEDING: 2,
    \\      DOCUMENT_POSITION_FOLLOWING: 4, DOCUMENT_POSITION_CONTAINS: 8,
    \\      DOCUMENT_POSITION_CONTAINED_BY: 16, DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC: 32
    \\    };
    \\    for (var k in konst) {
    \\      try { Node[k] = konst[k]; } catch (e) {}
    \\      try { Object.defineProperty(Node.prototype, k, { value: konst[k], enumerable: false }); } catch (e) {}
    \\      try { g[k] = konst[k]; } catch (e) {}
    \\    }
    \\  })();
    \\  // ---- 文档序 / 包含关系 ----
    \\  // 不用 compareDocumentPosition 打地基：那玩意儿本身要先有文档序，
    \\  // 直接用「根 -> 节点」的下标路径做字典序比较，天然一致。
    \\  function __rootOf(n){ while (n.parentNode) n = n.parentNode; return n; }
    \\  function __pathOf(n){
    \\    var p = [];
    \\    while (n && n.parentNode) { p.unshift(n.parentNode.children.indexOf(n)); n = n.parentNode; }
    \\    return p;
    \\  }
    \\  function __cmpDoc(a, b){
    \\    if (a === b) return 0;
    \\    var pa = __pathOf(a), pb = __pathOf(b);
    \\    var m = pa.length < pb.length ? pa.length : pb.length;
    \\    for (var i = 0; i < m; i++) if (pa[i] !== pb[i]) return pa[i] < pb[i] ? -1 : 1;
    \\    if (pa.length === pb.length) return 0;
    \\    return pa.length < pb.length ? -1 : 1;
    \\  }
    \\  // n 是否包含 other（含自身）
    \\  function __containsNode(n, other){
    \\    if (!n || !other || n.nodeType === 2 || other.nodeType === 2) return false;
    \\    if (n === other) return true;
    \\    if (__rootOf(n) !== __rootOf(other)) return false;
    \\    var pa = __pathOf(n), pb = __pathOf(other);
    \\    if (pa.length >= pb.length) return false;
    \\    for (var i = 0; i < pa.length; i++) if (pa[i] !== pb[i]) return false;
    \\    return true;
    \\  }
    \\  Node.prototype.contains = function(other){ return __containsNode(this, other); };
    \\  Node.prototype.compareDocumentPosition = function(other){
    \\    if (!other || other.nodeType === undefined) throw new TypeError('compareDocumentPosition: argument is not a Node');
    \\    if (other === this) return 0;
    \\    // 不同树：DISCONNECTED(1) + IMPLEMENTATION_SPECIFIC(32)
    \\    if (__rootOf(this) !== __rootOf(other)) return 1 | 32;
    \\    // other 是祖先：PRECEDING(2) + CONTAINS(8)
    \\    if (__containsNode(other, this)) return 2 | 8;
    \\    // this 是祖先：FOLLOWING(4) + CONTAINED_BY(16)
    \\    if (__containsNode(this, other)) return 4 | 16;
    \\    return __cmpDoc(this, other) < 0 ? 4 : 2;
    \\  };
    \\  // ---- Range ----
    \\  function __isCharData(n){ var t = n && n.nodeType; return t === 3 || t === 4 || t === 7 || t === 8; }
    \\  function __nodeLen(n){
    \\    if (!n) return 0;
    \\    var t = n.nodeType;
    \\    if (t === 3 || t === 4 || t === 7 || t === 8) return (n._text || '').length;
    \\    if (t === 2) return (n.value === undefined || n.value === null) ? 0 : String(n.value).length;
    \\    return n.children ? n.children.length : 0;
    \\  }
    \\  function __checkPoint(n, off, what){
    \\    if (!n || n.nodeType === undefined) throw new TypeError(what + ': container is not a Node');
    \\    if (n.nodeType === 10) domError(what + ': container is a DocumentType', 'INVALID_NODE_TYPE_ERR');
    \\    var o = Number(off);
    \\    if (o !== o) o = 0;
    \\    if (o < 0 || o > __nodeLen(n)) domError(what + ': offset ' + o + ' out of range', 'INDEX_SIZE_ERR');
    \\    return Math.floor(o);
    \\  }
    \\  // 两个边界点比先后：返回 -1 / 0 / 1
    \\  function __cmpPoints(n1, o1, n2, o2){
    \\    if (n1 === n2) return o1 === o2 ? 0 : (o1 < o2 ? -1 : 1);
    \\    if (__containsNode(n1, n2)) {
    \\      var i1 = __pathOf(n2)[__pathOf(n1).length];
    \\      return i1 >= o1 ? -1 : 1;
    \\    }
    \\    if (__containsNode(n2, n1)) {
    \\      var i2 = __pathOf(n1)[__pathOf(n2).length];
    \\      return i2 >= o2 ? 1 : -1;
    \\    }
    \\    return __cmpDoc(n1, n2) < 0 ? -1 : 1;
    \\  }
    \\  // 改字符数据并同步活体 Range / MutationObserver / litehtml
    \\  function __charReplace(n, off, cnt, s){
    \\    var o = n._text || '';
    \\    n._text = o.slice(0, off) + s + o.slice(off + cnt);
    \\    __rangeChar(n, off, cnt, s.length);
    \\    if (n.__charNotify) n.__charNotify(o);
    \\    if (n.parentNode) n.parentNode.__syncUp();
    \\  }
    \\  function __textOf(n){
    \\    if (__isCharData(n)) return n._text || '';
    \\    var s = '';
    \\    var kids = n.children || [];
    \\    for (var i = 0; i < kids.length; i++) s += __textOf(kids[i]);
    \\    return s;
    \\  }
    \\  // 把 Range 覆盖到的内容拆成「片段」列表：{node, from, to}
    \\  // from/to 为 null = 整个节点都在范围内；否则是字符数据上的偏移区间（to 为 null 表示到末尾）。
    \\  function __rangePieces(r){
    \\    var out = [];
    \\    if (r.collapsed) return out;
    \\    var sN = r._sN, sO = r._sO, eN = r._eN, eO = r._eO, i;
    \\    if (sN === eN) {
    \\      if (__isCharData(sN)) { out.push({ node: sN, from: sO, to: eO }); return out; }
    \\      var sk = sN.children || [];
    \\    for (i = sO; i < eO; i++) out.push({ node: sk[i], from: null, to: null });
    \\      return out;
    \\    }
    \\    // 起点若是元素/文档：只收「整个都在范围内」的孩子。终点在自己子树里时，
    \\    // 要停在包含终点的那一支之前，否则那个孩子会被整个收一遍、再在末尾收一次前缀。
    \\    if (__isCharData(sN)) out.push({ node: sN, from: sO, to: null });
    \\    else {
    \\      var stopStart = (sN.children || []).length;
    \\      if (__containsNode(sN, eN)) stopStart = __pathOf(eN)[__pathOf(sN).length];
    \\      var sk2 = sN.children || [];
    \\      for (i = sO; i < stopStart; i++) out.push({ node: sk2[i], from: null, to: null });
    \\    }
    \\    // 往上走，逐层收「后继兄弟」。每一层都要有界：
    \\    //   - 这一层正是终点 -> 只收到 eO 之前
    \\    //   - 这一层是终点的祖先 -> 停在「包含终点的那一支」之前（那一支交给末端的终点处理）
    \\    var anc = sN;
    \\    while (anc && !(anc === eN || __containsNode(anc, eN))) {
    \\      var p = anc.parentNode;
    \\      if (!p) break;
    \\      var idx = p.children.indexOf(anc);
    \\      var limit = p.children.length;
    \\      if (p === eN) limit = eO;
    \\      else if (__containsNode(p, eN)) limit = __pathOf(eN)[__pathOf(p).length];
    \\      for (var k = idx + 1; k < limit; k++) out.push({ node: p.children[k], from: null, to: null });
    \\      anc = p;
    \\    }
    \\    // 终点：字符数据收 [0,eO)；元素/文档收下标 < eO 的孩子。
    \\    // 终点是起点的祖先时什么都不用收——那些孩子要么在起点之前，要么已被上面的兄弟收过。
    \\    if (__isCharData(eN)) out.push({ node: eN, from: 0, to: eO });
    \\    else if (!__containsNode(eN, sN)) {
    \\      var ek = eN.children || [];
    \\      for (var m = 0; m < eO; m++) out.push({ node: ek[m], from: null, to: null });
    \\    }
    \\    return out;
    \\  }
    \\  function __RangeProto(){}
    \\  var __RP = __RangeProto.prototype;
    \\  function makeRange(d){
    \\    var r = Object.create(__RP);
    \\    r._doc = d || doc;
    \\    r._sN = r._eN = r._doc;
    \\    r._sO = r._eO = 0;
    \\    __ranges.push(r);
    \\    return r;
    \\  }
    \\  Object.defineProperty(__RP, 'startContainer', { get: function(){ return this._sN; } });
    \\  Object.defineProperty(__RP, 'startOffset', { get: function(){ return this._sO; } });
    \\  Object.defineProperty(__RP, 'endContainer', { get: function(){ return this._eN; } });
    \\  Object.defineProperty(__RP, 'endOffset', { get: function(){ return this._eO; } });
    \\  Object.defineProperty(__RP, 'collapsed', {
    \\    get: function(){ return this._sN === this._eN && this._sO === this._eO; }
    \\  });
    \\  Object.defineProperty(__RP, 'commonAncestorContainer', {
    \\    get: function(){
    \\      var n = this._sN;
    \\      while (n) {
    \\        if (n === this._eN || __containsNode(n, this._eN)) return n;
    \\        n = n.parentNode;
    \\      }
    \\      return null;
    \\    }
    \\  });
    \\  __RP.setStart = function(node, offset){
    \\    offset = __checkPoint(node, offset, 'setStart');
    \\    this._sN = node; this._sO = offset;
    \\    if (__cmpPoints(node, offset, this._eN, this._eO) > 0) { this._eN = node; this._eO = offset; }
    \\  };
    \\  __RP.setEnd = function(node, offset){
    \\    offset = __checkPoint(node, offset, 'setEnd');
    \\    this._eN = node; this._eO = offset;
    \\    if (__cmpPoints(node, offset, this._sN, this._sO) < 0) { this._sN = node; this._sO = offset; }
    \\  };
    \\  __RP.setStartBefore = function(node){
    \\    var p = node && node.parentNode;
    \\    if (!p) domError('setStartBefore: node has no parent', 'INVALID_NODE_TYPE_ERR');
    \\    this.setStart(p, p.children.indexOf(node));
    \\  };
    \\  __RP.setStartAfter = function(node){
    \\    var p = node && node.parentNode;
    \\    if (!p) domError('setStartAfter: node has no parent', 'INVALID_NODE_TYPE_ERR');
    \\    this.setStart(p, p.children.indexOf(node) + 1);
    \\  };
    \\  __RP.setEndBefore = function(node){
    \\    var p = node && node.parentNode;
    \\    if (!p) domError('setEndBefore: node has no parent', 'INVALID_NODE_TYPE_ERR');
    \\    this.setEnd(p, p.children.indexOf(node));
    \\  };
    \\  __RP.setEndAfter = function(node){
    \\    var p = node && node.parentNode;
    \\    if (!p) domError('setEndAfter: node has no parent', 'INVALID_NODE_TYPE_ERR');
    \\    this.setEnd(p, p.children.indexOf(node) + 1);
    \\  };
    \\  __RP.collapse = function(toStart){
    \\    if (toStart) { this._eN = this._sN; this._eO = this._sO; }
    \\    else { this._sN = this._eN; this._sO = this._eO; }
    \\  };
    \\  __RP.selectNode = function(node){
    \\    var p = node && node.parentNode;
    \\    if (!p) domError('selectNode: node has no parent', 'INVALID_NODE_TYPE_ERR');
    \\    var i = p.children.indexOf(node);
    \\    this._sN = p; this._sO = i; this._eN = p; this._eO = i + 1;
    \\  };
    \\  __RP.selectNodeContents = function(node){
    \\    if (!node || node.nodeType === 10) domError('selectNodeContents: invalid node', 'INVALID_NODE_TYPE_ERR');
    \\    this._sN = node; this._sO = 0; this._eN = node; this._eO = __nodeLen(node);
    \\  };
    \\  __RP.cloneRange = function(){
    \\    var r = makeRange(this._doc);
    \\    r._sN = this._sN; r._sO = this._sO; r._eN = this._eN; r._eO = this._eO;
    \\    return r;
    \\  };
    \\  __RP.detach = function(){
    \\    var i = __ranges.indexOf(this);
    \\    if (i >= 0) __ranges.splice(i, 1);
    \\  };
    \\  __RP.compareBoundaryPoints = function(how, src){
    \\    if (!src || src._sN === undefined) throw new TypeError('compareBoundaryPoints: sourceRange is not a Range');
    \\    how = how >>> 0;
    \\    var a, b;
    \\    if (how === 0) { a = [this._sN, this._sO]; b = [src._sN, src._sO]; }
    \\    else if (how === 1) { a = [this._eN, this._eO]; b = [src._sN, src._sO]; }
    \\    else if (how === 2) { a = [this._eN, this._eO]; b = [src._eN, src._eO]; }
    \\    else if (how === 3) { a = [this._sN, this._sO]; b = [src._eN, src._eO]; }
    \\    else domError('compareBoundaryPoints: invalid how', 'NOT_SUPPORTED_ERR');
    \\    // 两个边界点必须在同一棵树里，否则规范要求 WrongDocumentError
    \\    if (__rootOf(a[0]) !== __rootOf(b[0])) domError('compareBoundaryPoints: ranges have different roots', 'WRONG_DOCUMENT_ERR');
    \\    return __cmpPoints(a[0], a[1], b[0], b[1]);
    \\  };
    \\  __RP.comparePoint = function(node, offset){
    \\    offset = __checkPoint(node, offset, 'comparePoint');
    \\    if (__rootOf(node) !== __rootOf(this._sN)) domError('comparePoint: node has a different root', 'WRONG_DOCUMENT_ERR');
    \\    if (__cmpPoints(node, offset, this._sN, this._sO) < 0) return -1;
    \\    if (__cmpPoints(node, offset, this._eN, this._eO) > 0) return 1;
    \\    return 0;
    \\  };
    \\  __RP.isPointInRange = function(node, offset){
    \\    // 规范：根不同返回 false（不是抛错）
    \\    if (!node || node.nodeType === undefined) throw new TypeError('isPointInRange: container is not a Node');
    \\    if (__rootOf(node) !== __rootOf(this._sN)) return false;
    \\    return this.comparePoint(node, offset) === 0;
    \\  };
    \\  __RP.intersectsNode = function(node){
    \\    if (!node) return false;
    \\    if (__rootOf(node) !== __rootOf(this._sN)) return false;
    \\    var p = node.parentNode;
    \\    if (!p) return true;
    \\    var i = p.children.indexOf(node);
    \\    return __cmpPoints(p, i, this._eN, this._eO) < 0 && __cmpPoints(p, i + 1, this._sN, this._sO) > 0;
    \\  };
    \\  __RP.toString = function(){
    \\    var ps = __rangePieces(this), out = '';
    \\    for (var i = 0; i < ps.length; i++) {
    \\      var p = ps[i];
    \\      if (p.from === null) out += __textOf(p.node);
    \\      else {
    \\        var t = p.node._text || '';
    \\        out += t.slice(p.from, p.to === null ? t.length : p.to);
    \\      }
    \\    }
    \\    return out;
    \\  };
    \\  __RP.deleteContents = function(){
    \\    if (this.collapsed) return;
    \\    var sN = this._sN, sO = this._sO, eN = this._eN, eO = this._eO;
    \\    if (sN === eN && __isCharData(sN)) {
    \\      __charReplace(sN, sO, eO - sO, '');
    \\      this._eN = sN; this._eO = sO;
    \\      return;
    \\    }
    \\    var ps = __rangePieces(this);
    \\    for (var i = ps.length - 1; i >= 0; i--) {
    \\      var p = ps[i];
    \\      if (p.from === null) { if (p.node.parentNode) p.node.parentNode.removeChild(p.node); }
    \\      else {
    \\        var t = p.node._text || '';
    \\        __charReplace(p.node, p.from, (p.to === null ? t.length : p.to) - p.from, '');
    \\      }
    \\    }
    \\    this._eN = sN; this._eO = sO;
    \\  };
    \\  __RP.extractContents = function(){
    \\    var frag = (this._doc || doc).createDocumentFragment();
    \\    if (this.collapsed) return frag;
    \\    var sN = this._sN, sO = this._sO;
    \\    var ps = __rangePieces(this);
    \\    for (var i = 0; i < ps.length; i++) {
    \\      var p = ps[i];
    \\      if (p.from === null) {
    \\        if (p.node.parentNode) p.node.parentNode.removeChild(p.node);
    \\        frag.appendChild(p.node);
    \\      } else {
    \\        var t = p.node._text || '';
    \\        var end = (p.to === null) ? t.length : p.to;
    \\        var c = p.node.cloneNode(false);
    \\        c._text = t.slice(p.from, end);
    \\        frag.appendChild(c);
    \\        __charReplace(p.node, p.from, end - p.from, '');
    \\      }
    \\    }
    \\    this._eN = sN; this._eO = sO;
    \\    return frag;
    \\  };
    \\  __RP.cloneContents = function(){
    \\    var frag = (this._doc || doc).createDocumentFragment();
    \\    var ps = __rangePieces(this);
    \\    for (var i = 0; i < ps.length; i++) {
    \\      var p = ps[i];
    \\      if (p.from === null) frag.appendChild(p.node.cloneNode(true));
    \\      else {
    \\        var t = p.node._text || '';
    \\        var end = (p.to === null) ? t.length : p.to;
    \\        var c = p.node.cloneNode(false);
    \\        c._text = t.slice(p.from, end);
    \\        frag.appendChild(c);
    \\      }
    \\    }
    \\    return frag;
    \\  };
    \\  __RP.insertNode = function(node){
    \\    if (!node || node.nodeType === undefined) throw new TypeError('insertNode: node is required');
    \\    var sN = this._sN, sO = this._sO;
    \\    if (sN.nodeType === 3) {
    \\      var rest = sN.splitText(sO);
    \\      var p = rest.parentNode;
    \\      if (p) p.insertBefore(node, rest);
    \\      return;
    \\    }
    \\    if (__isCharData(sN)) domError('insertNode: cannot insert into a character data node', 'HIERARCHY_REQUEST_ERR');
    \\    sN.insertBefore(node, sN.children[sO] || null);
    \\  };
    \\  __RP.surroundContents = function(n){
    \\    if (!n || n.nodeType === undefined) throw new TypeError('surroundContents: node is required');
    \\    var ps = __rangePieces(this);
    \\    for (var i = 0; i < ps.length; i++) {
    \\      if (ps[i].from !== null && ps[i].node.nodeType !== 3) {
    \\        domError('surroundContents: partially contained non-Text node', 'INVALID_STATE_ERR');
    \\      }
    \\    }
    \\    var frag = this.extractContents();
    \\    while (n.firstChild) n.removeChild(n.firstChild);
    \\    this.insertNode(n);
    \\    n.appendChild(frag);
    \\    this.selectNode(n);
    \\  };
    \\  __RP.createContextualFragment = function(html){
    \\    var frag = (this._doc || doc).createDocumentFragment();
    \\    var nodes = parseHTML(frag._doc || doc, String(html));
    \\    for (var i = 0; i < nodes.length; i++) frag.appendChild(nodes[i]);
    \\    return frag;
    \\  };
    \\  // 排版相关的两个：Range 没有自己的盒子，先把面积给 0（站点只拿它算浮层定位，
    \\  // 真值要等 T7-C 上屏之后接 selection 再说）。
    \\  __RP.getBoundingClientRect = function(){
    \\    return { x: 0, y: 0, width: 0, height: 0, top: 0, left: 0, right: 0, bottom: 0 };
    \\  };
    \\  __RP.getClientRects = function(){ return []; };
    \\  // StaticRange：不可变边界点，站点上主要出现在 selection / composition 相关代码里。
    \\  function __StaticRangeProto(){}
    \\  var __SRP = __StaticRangeProto.prototype;
    \\  Object.defineProperty(__SRP, 'startContainer', { get: function(){ return this._sN; } });
    \\  Object.defineProperty(__SRP, 'startOffset', { get: function(){ return this._sO; } });
    \\  Object.defineProperty(__SRP, 'endContainer', { get: function(){ return this._eN; } });
    \\  Object.defineProperty(__SRP, 'endOffset', { get: function(){ return this._eO; } });
    \\  Object.defineProperty(__SRP, 'collapsed', {
    \\    get: function(){ return this._sN === this._eN && this._sO === this._eO; }
    \\  });
    \\  // 相邻文本节点合并（normalize 用）：边界点在 gone 上的，原地搬到 keep 并补偏移
    \\  function __rangeTextMerge(keep, gone){
    \\    if (!__ranges.length) return;
    \\    var shift = (keep._text || '').length;
    \\    for (var i = 0; i < __ranges.length; i++) {
    \\      var r = __ranges[i];
    \\      if (r._sN === gone) { r._sN = keep; r._sO += shift; }
    \\      if (r._eN === gone) { r._eN = keep; r._eO += shift; }
    \\    }
    \\  }
    \\  // Node.normalize()：先合并连续文本节点，再删空文本节点。
    \\  // 顺序很重要——先合并再删空，否则「合并后变空」的节点会漏掉。
    \\  Node.prototype.normalize = function(){
    \\    var kids = this.children.slice();
    \\    for (var i = 0; i < kids.length; i++) {
    \\      var k = kids[i];
    \\      if (k.nodeType === 3) {
    \\        while (k.parentNode) {
    \\          var idx = k.parentNode.children.indexOf(k);
    \\          var nb = k.parentNode.children[idx + 1];
    \\          if (!nb || nb.nodeType !== 3) break;
    \\          __rangeTextMerge(k, nb);
    \\          k._text = (k._text || '') + (nb._text || '');
    \\          k.parentNode.removeChild(nb);
    \\        }
    \\        if (!(k._text || '').length && k.parentNode) k.parentNode.removeChild(k);
    \\      } else if (k.nodeType === 1) {
    \\        k.normalize();
    \\      }
    \\    }
    \\    this.__syncUp();
    \\  };
    \\  // Text.splitText：insertNode 的必经之路，编辑器类站点也常用
    \\  Node.prototype.splitText = function(off){
    \\    if (this.nodeType !== 3) domError('splitText: node is not a Text', 'INVALID_STATE_ERR');
    \\    off = off >>> 0;
    \\    if (off > (this._text || '').length) domError('splitText: offset out of range', 'INDEX_SIZE_ERR');
    \\    var rest = this.cloneNode(false);
    \\    rest._text = (this._text || '').slice(off);
    \\    __charReplace(this, off, (this._text || '').length - off, '');
    \\    var p = this.parentNode;
    \\    if (p) { var i = p.children.indexOf(this); p.insertBefore(rest, p.children[i + 1] || null); }
    \\    return rest;
    \\  };
    \\  g.Element = Node;
    \\  // ---- 排版量测：getBoundingClientRect / getComputedStyle ----
    \\  // 盒子是 litehtml 的 placement（文档坐标 px），滚动量在 bridge 里，
    \\  // 所以这里只做视口换算和 DOMRect 形状，布局不在这里重算。
    \\  Node.prototype.getBoundingClientRect = function(){
    \\    var box = { x: 0, y: 0, width: 0, height: 0, top: 0, left: 0, right: 0, bottom: 0 };
    \\    if (!this.__p) return box;
    \\    var s = __zf_rect(this.__p);
    \\    if (!s) return box;
    \\    var a = String(s).split(',');
    \\    var x = +a[0], y = +a[1], w = +a[2], h = +a[3];
    \\    box.x = box.left = x;
    \\    box.y = box.top = y;
    \\    box.width = w;
    \\    box.height = h;
    \\    box.right = x + w;
    \\    box.bottom = y + h;
    \\    return box;
    \\  };
    \\  Node.prototype.getClientRects = function(){
    \\    var r = this.getBoundingClientRect();
    \\    return (r.width > 0 || r.height > 0) ? [r] : [];
    \\  };
    \\  // 驼峰 → kebab：站点读 cs.backgroundColor，进来换成 background-color
    \\  function __cssName(p){
    \\    p = String(p);
    \\    if (p === 'cssFloat') return 'float';
    \\    return p.replace(/([A-Z])/g, '-$1').toLowerCase();
    \\  }
    \\  var __CS_KEYS = ['display', 'position', 'visibility', 'color', 'background-color',
    \\                   'font-family', 'font-size', 'font-weight', 'font-style',
    \\                   'width', 'height', 'opacity', 'z-index'];
    \\  function __makeComputed(el, pseudo){
    \\    var target = {
    \\      __el: el,
    \\      __pseudo: pseudo || null,
    \\      __props: __CS_KEYS.slice(),
    \\      getPropertyValue: function(prop){
    \\        var e = this.__el;
    \\        if (!e || !e.__p) return '';
    \\        var v = __zf_computed(e.__p, __cssName(prop));
    \\        if (v === undefined || v === null) return '';
    \\        v = String(v);
    \\        // 浏览器口径：颜色一律 rgb()/rgba()，不是 #rrggbb
    \\        var m = /^#([0-9a-fA-F]{6})$/.exec(v);
    \\        if (m) {
    \\          var n = parseInt(m[1], 16);
    \\          v = 'rgb(' + ((n >> 16) & 255) + ', ' + ((n >> 8) & 255) + ', ' + (n & 255) + ')';
    \\        }
    \\        return v;
    \\      },
    \\      getPropertyPriority: function(){ return ''; },
    \\      item: function(i){ return this.__props[i] || ''; }
    \\    };
    \\    Object.defineProperty(target, 'length', { get: function(){ return this.__props.length; } });
    \\    // 驼峰直读（cs.display / cs.backgroundColor）也认，省得站点以为没实现
    \\    return new Proxy(target, {
    \\      get: function(t, k, r){
    \\        if (typeof k !== 'string') return Reflect.get(t, k, r);
    \\        if (k in t) return Reflect.get(t, k, r);
    \\        return t.getPropertyValue(k);
    \\      }
    \\    });
    \\  }
    \\  g.getComputedStyle = function(el, pseudo){
    \\    if (!el || el.nodeType === undefined) throw new TypeError('getComputedStyle: element is required');
    \\    return __makeComputed(el, pseudo);
    \\  };
    \\  // 滚动量：唯一真值在 bridge（页面层 setScroll 注入），JS 侧只读
    \\  try {
    \\    Object.defineProperty(g, 'scrollX', { configurable: true, get: function(){ return +String(__zf_scroll()).split(',')[0] || 0; } });
    \\    Object.defineProperty(g, 'scrollY', { configurable: true, get: function(){ return +String(__zf_scroll()).split(',')[1] || 0; } });
    \\    Object.defineProperty(g, 'pageXOffset', { configurable: true, get: function(){ return g.scrollX; } });
    \\    Object.defineProperty(g, 'pageYOffset', { configurable: true, get: function(){ return g.scrollY; } });
    \\  } catch (e) {}
    \\  g.AbstractRange = __RangeProto;
    \\  // 规范里 Range 是可构造的（`new Range()` 就是「当前文档里的空 Range」），
    \\  // 站点代码里也经常这么写，所以不能做成 Illegal constructor。
    \\  g.Range = function Range(){
    \\    return makeRange(g.document || doc);
    \\  };
    \\  g.Range.prototype = __RP;
    \\  g.StaticRange = function StaticRange(init){
    \\    if (!init || init.startContainer === undefined) throw new TypeError('StaticRange: init is required');
    \\    var sN = init.startContainer, eN = init.endContainer;
    \\    var sO = __checkPoint(sN, init.startOffset, 'StaticRange');
    \\    var eO = __checkPoint(eN, init.endOffset, 'StaticRange');
    \\    if (__cmpPoints(sN, sO, eN, eO) > 0) domError('StaticRange: start is after end', 'INVALID_STATE_ERR');
    \\    this._sN = sN; this._sO = sO; this._eN = eN; this._eO = eO;
    \\  };
    \\  g.StaticRange.prototype = __SRP;
    \\  // 任何节点上都能拿到它所属文档的 createRange（document 自己也在里面）
    \\  Node.prototype.createRange = function(){ return makeRange(this._doc || (this.nodeType === 9 ? this : doc)); };
    \\  // ---- Selection（最小口径）----
    \\  // 只做「一根活 Range 托底」：anchor/focus 直接读 Range 的两端，rangeCount 0 或 1。
    \\  // 不实现浏览器的"视觉选区"与多 Range，也不做鼠标拖选后的端点修复（WPT 里依赖指针的那几条
    \\  // 需要真实布局命中，属环境层，另行挂账）。
    \\  function __mkSelection(d){
    \\    var sel = {
    \\      _doc: d, _r: null, _type: 'None',
    \\      get rangeCount(){ return sel._r ? 1 : 0; },
    \\      get isCollapsed(){ return !sel._r || sel._r.collapsed; },
    \\      get type(){ return sel._r ? (sel._r.collapsed ? 'Caret' : 'Range') : 'None'; },
    \\      get anchorNode(){ return sel._r ? sel._r.startContainer : null; },
    \\      get anchorOffset(){ return sel._r ? sel._r.startOffset : 0; },
    \\      get focusNode(){ return sel._r ? sel._r.endContainer : null; },
    \\      get focusOffset(){ return sel._r ? sel._r.endOffset : 0; },
    \\      getRangeAt: function(i){ if (!sel._r || i !== 0) throw new RangeError('getRangeAt: no range at ' + i); return sel._r; },
    \\      addRange: function(r){ if (!r) return; sel._r = r; },
    \\      removeRange: function(r){ if (sel._r === r) sel._r = null; },
    \\      removeAllRanges: function(){ sel._r = null; },
    \\      empty: function(){ sel._r = null; },
    \\      collapse: function(n, o){ var r = makeRange(d); r.setStart(n, o); r.setEnd(n, o); sel._r = r; },
    \\      collapseToStart: function(){ if (sel._r) sel._r.collapse(true); },
    \\      collapseToEnd: function(){ if (sel._r) sel._r.collapse(false); },
    \\      extend: function(n, o){ if (sel._r) sel._r.setEnd(n, o); },
    \\      setBaseAndExtent: function(an, ao, fn2, fo){ var r = makeRange(d); r.setStart(an, ao); r.setEnd(fn2, fo); sel._r = r; },
    \\      selectAllChildren: function(n){ if (!n) return; var r = makeRange(d); r.selectNodeContents(n); sel._r = r; },
    \\      containsNode: function(n, partial){ return !!sel._r && __containsNode(sel._r.commonAncestorContainer, n); },
    \\      deleteFromDocument: function(){ if (sel._r && !sel._r.collapsed) sel._r.deleteContents(); },
    \\      toString: function(){ return sel._r ? String(sel._r.toString()) : ''; },
    \\      modify: function(){}
    \\    };
    \\    return sel;
    \\  }
    \\  var __selByDoc = [];
    \\  function __selection(d){
    \\    var key = d || doc;
    \\    for (var i = 0; i < __selByDoc.length; i++) if (__selByDoc[i]._doc === key) return __selByDoc[i];
    \\    var s = __mkSelection(key);
    \\    __selByDoc.push(s);
    \\    return s;
    \\  }
    \\  Node.prototype.getSelection = function(){ return __selection(this._doc || (this.nodeType === 9 ? this : doc)); };
    \\  g.getSelection = function(){ return __selection(doc); };
    \\  // 接口身份：HTMLElement / HTMLSpanElement 不能一律指到 Node。
    \\  // WPT 拿 createElementNS('test','span') 断言「不是 HTMLElement」（7 条点位），
    \\  // 又拿 createElementNS(HTMLNS,'SPAN') 断言「不是 HTMLSpanElement」（2 条）。
    \\  // 判据用 _ns 槽位区分「从没设过」和「显式设成 null」：前者是被镜像/内部造的（按所在文档推断），
    \\  // 后者是 createElementNS(null,…) 真正没有命名空间。
    \\  function __isHTMLElem(v){
    \\    if (!v || v.nodeType !== 1) return false;
    \\    if (v._ns === undefined) return docIsHTMLNode(v);
    \\    return v._ns === 'http://www.w3.org/1999/xhtml';
    \\  }
    \\  function __ifaceCtor(test){
    \\    var f = function(){ throw new TypeError('Illegal constructor'); };
    \\    try { Object.defineProperty(f, Symbol.hasInstance, { value: function(v){ return test(v); } }); } catch (e) {}
    \\    return f;
    \\  }
    \\  g.HTMLElement = __ifaceCtor(__isHTMLElem);
    \\  // 原型链必须真的接上 Node.prototype：WPT 会 Object.create(HTMLElement.prototype)
    \\  // 再 setPrototypeOf 到元素上，然后用 cloneNode —— 链断了它就没方法（Node-cloneNode 有一条专测）
    \\  g.HTMLElement.prototype = Object.create(Node.prototype);
    \\  g.HTMLDivElement = Node;
    \\  // HTMLSpanElement 还要看 localName：大写 'SPAN' 在 HTML 命名空间里是 HTMLUnknownElement
    \\  g.HTMLSpanElement = __ifaceCtor(function(v){ return __isHTMLElem(v) && String(v.localName) === 'span'; });
    \\  g.HTMLSpanElement.prototype = Object.create(g.HTMLElement.prototype);
    \\  g.HTMLAnchorElement = Node;
    \\  g.HTMLImageElement = Node;
    \\  g.HTMLButtonElement = Node;
    \\  // Q11：input.type 反射。getter 按已知类型表净化（不认识的回落 'text'），
    \\  // setter 写回 type 属性 —— 否则 `el.type = 'x'` 只落实例自有属性，
    \\  // 属性监听（WPT MutationObserver-attributes）看不到记录。
    \\  var __INPUT_TYPES = { hidden: 1, text: 1, search: 1, tel: 1, url: 1, email: 1, password: 1,
    \\    date: 1, month: 1, week: 1, time: 1, 'datetime-local': 1, number: 1, range: 1, color: 1,
    \\    checkbox: 1, radio: 1, file: 1, submit: 1, image: 1, reset: 1, button: 1 };
    \\  Object.defineProperty(Node.prototype, 'type', {
    \\    configurable: true,
    \\    get: function(){
    \\      if (this.nodeType !== 1) return undefined;
    \\      var v = this._attrs ? this._attrs['type'] : undefined;
    \\      if (this.tagName === 'BUTTON') return v === undefined || v === null ? 'submit' : asciiLower(String(v));
    \\      if (this.tagName !== 'INPUT') return v;
    \\      if (v === undefined || v === null) return 'text';
    \\      var lv = asciiLower(v);
    \\      return __INPUT_TYPES[lv] ? lv : 'text';
    \\    },
    \\    set: function(v){
    \\      if (this.nodeType === 1 && (this.tagName === 'INPUT' || this.tagName === 'BUTTON')) this.setAttribute('type', v === null ? '' : String(v));
    \\      else this.__typeOther = v;
    \\    }
    \\  });
    \\  g.HTMLInputElement = Node;
    \\  g.HTMLTextAreaElement = Node;
    \\  g.HTMLSelectElement = Node;
    \\  g.HTMLOptionElement = Node;
    \\  g.HTMLUListElement = Node;
    \\  g.HTMLLIElement = Node;
    \\  g.HTMLParagraphElement = Node;
    \\  // 其余 HTML 元素接口一律先指到 Node：我们在 JS 侧只有一种元素对象，
    \\  // 但 `node instanceof window.HTMLAreaElement` 这类断言（Node-cloneNode 逐标签检查）
    \\  // 需要这些全局名字存在。真正的 per-tag 类留到 ABI 改名（T8）之后再拆。
    \\  g.HTMLAreaElement = Node;
    \\  g.HTMLAudioElement = Node;
    \\  g.HTMLBaseElement = Node;
    \\  g.HTMLBRElement = Node;
    \\  g.HTMLCanvasElement = Node;
    \\  g.HTMLTableCaptionElement = Node;
    \\  g.HTMLTableColElement = Node;
    \\  g.HTMLTableElement = Node;
    \\  g.HTMLTableCellElement = Node;
    \\  g.HTMLTableDataCellElement = Node;
    \\  g.HTMLTableHeaderCellElement = Node;
    \\  g.HTMLTableRowElement = Node;
    \\  g.HTMLTableSectionElement = Node;
    \\  g.HTMLDataElement = Node;
    \\  g.HTMLDataListElement = Node;
    \\  g.HTMLDetailsElement = Node;
    \\  g.HTMLDialogElement = Node;
    \\  g.HTMLDListElement = Node;
    \\  g.HTMLEmbedElement = Node;
    \\  g.HTMLFieldSetElement = Node;
    \\  g.HTMLFormElement = Node;
    \\  g.HTMLHeadingElement = Node;
    \\  g.HTMLHRElement = Node;
    \\  g.HTMLHtmlElement = Node;
    \\  g.HTMLModElement = Node;
    \\  g.HTMLLabelElement = Node;
    \\  g.HTMLLegendElement = Node;
    \\  g.HTMLLinkElement = Node;
    \\  g.HTMLMapElement = Node;
    \\  g.HTMLMediaElement = Node;
    \\  g.HTMLMenuElement = Node;
    \\  g.HTMLMetaElement = Node;
    \\  g.HTMLMeterElement = Node;
    \\  g.HTMLObjectElement = Node;
    \\  g.HTMLOListElement = Node;
    \\  g.HTMLOptGroupElement = Node;
    \\  g.HTMLOutputElement = Node;
    \\  g.HTMLParamElement = Node;
    \\  g.HTMLPictureElement = Node;
    \\  g.HTMLPreElement = Node;
    \\  g.HTMLProgressElement = Node;
    \\  g.HTMLQuoteElement = Node;
    \\  g.HTMLScriptElement = Node;
    \\  g.HTMLSlotElement = Node;
    \\  g.HTMLSourceElement = Node;
    \\  g.HTMLStyleElement = Node;
    \\  g.HTMLTemplateElement = Node;
    \\  g.HTMLTimeElement = Node;
    \\  g.HTMLTitleElement = Node;
    \\  g.HTMLTrackElement = Node;
    \\  g.HTMLUnknownElement = Node;
    \\  g.HTMLVideoElement = Node;
    \\  g.HTMLFrameSetElement = Node;
    \\  g.HTMLFrameElement = Node;
    \\  g.HTMLMarqueeElement = Node;
    \\  g.HTMLFontElement = Node;
    \\  g.HTMLDirectoryElement = Node;
    \\  g.HTMLBaseFontElement = Node;
    \\  g.HTMLAppletElement = Node;
    \\  g.HTMLHeadElement = Node;
    \\  g.HTMLBodyElement = Node;
    \\  g.SVGElement = Node;
    \\  // ---- T7-W-PT 批 2：点层 API（template.content / getElementsByName / NodeIterator / dialog）----
    \\  function __isTag(n, t){ return !!n && n.nodeType === 1 && String(n.tagName).toLowerCase() === t; }
    \\  // <template>.content：解析期子节点先挂在 template 自己身上，第一次访问时整体搬进片段。
    \\  // 片段不挂在 template 下，__serialize 看不到它——模板内容本来不上屏，正合适。
    \\  Object.defineProperty(Node.prototype, 'content', {
    \\    get: function(){
    \\      if (!__isTag(this, 'template')) return undefined;
    \\      if (!this.__content) {
    \\        var f = new Node('#document-fragment', false, '', 11);
    \\        f._doc = this._doc || doc;
    \\        while (this.children.length > 0) {
    \\          var c = this.children.shift();
    \\          c.parentNode = f;
    \\          f.children.push(c);
    \\        }
    \\        this.__content = f;
    \\      }
    \\      return this.__content;
    \\    }
    \\  });
    \\  Node.prototype.getElementsByName = function(name){
    \\    var nm = String(name);
    \\    return liveList(this, function(n){ return n._attrs['name'] === nm; });
    \\  };
    \\  g.NodeFilter = {
    \\    FILTER_ACCEPT: 1, FILTER_REJECT: 2, FILTER_SKIP: 3,
    \\    SHOW_ALL: 4294967295, SHOW_ELEMENT: 1, SHOW_ATTRIBUTE: 2, SHOW_TEXT: 4,
    \\    SHOW_CDATA_SECTION: 8, SHOW_ENTITY_REFERENCE: 16, SHOW_ENTITY: 32,
    \\    SHOW_PROCESSING_INSTRUCTION: 64, SHOW_COMMENT: 128, SHOW_DOCUMENT: 256,
    \\    SHOW_DOCUMENT_TYPE: 512, SHOW_DOCUMENT_FRAGMENT: 1024, SHOW_NOTATION: 2048
    \\  };
    \\  var __SHOW_BIT = { 1: 1, 2: 2, 3: 4, 4: 8, 7: 64, 8: 128, 9: 256, 10: 512, 11: 1024 };
    \\  function __iterAcceptor(whatToShow, filter){
    \\    var w = (whatToShow === undefined || whatToShow === null || whatToShow === 0)
    \\      ? 4294967295 : (whatToShow >>> 0);
    \\    return function(n){
    \\      if (!(w & (__SHOW_BIT[n.nodeType] || 0))) return false;
    \\      if (typeof filter === 'function') return filter(n) === 1;
    \\      if (filter && typeof filter.acceptNode === 'function') return filter.acceptNode(n) === 1;
    \\      return true;
    \\    };
    \\  }
    \\  function __preorder(root){
    \\    var out = [root];
    \\    (function walk(n){
    \\      for (var i = 0; i < n.children.length; i++) { out.push(n.children[i]); walk(n.children[i]); }
    \\    })(root);
    \\    return out;
    \\  }
    \\  // 迭代器每次现算前序表：表是活的，moveBefore 之后看到的顺序就是真顺序。
    \\  function makeNodeIterator(root, whatToShow, filter){
    \\    var acc = __iterAcceptor(whatToShow, filter);
    \\    return {
    \\      root: root, referenceNode: root, pointerBeforeReferenceNode: true,
    \\      whatToShow: whatToShow >>> 0, filter: filter || null,
    \\      nextNode: function(){
    \\        var list = __preorder(this.root), i = list.indexOf(this.referenceNode);
    \\        var start = this.pointerBeforeReferenceNode ? i : i + 1;
    \\        for (var j = start; j < list.length; j++) {
    \\          if (acc(list[j])) { this.referenceNode = list[j]; this.pointerBeforeReferenceNode = false; return list[j]; }
    \\        }
    \\        return null;
    \\      },
    \\      previousNode: function(){
    \\        var list = __preorder(this.root), i = list.indexOf(this.referenceNode);
    \\        var start = this.pointerBeforeReferenceNode ? i : i - 1;
    \\        for (var j = start; j >= 0; j--) {
    \\          if (acc(list[j])) { this.referenceNode = list[j]; this.pointerBeforeReferenceNode = true; return list[j]; }
    \\        }
    \\        return null;
    \\      },
    \\      detach: function(){}
    \\    };
    \\  }
    \\  Node.prototype.createNodeIterator = function(root, whatToShow, filter){
    \\    return makeNodeIterator(root, whatToShow, filter);
    \\  };
    \\  // TreeWalker：和 NodeIterator 的关键差别是 **FILTER_REJECT 连子树一起剪**，
    \\  // FILTER_SKIP 只跳过自己、子节点还照走（NodeIterator 两个都当跳过）。
    \\  // 另外 currentNode 是活的：每次从它现算，不看缓存表，改动后立刻反映。
    \\  function __twFilter(whatToShow, filter){
    \\    var w = (whatToShow === undefined || whatToShow === null || whatToShow === 0)
    \\      ? 4294967295 : (whatToShow >>> 0);
    \\    return function(n){
    \\      if (!(w & (__SHOW_BIT[n.nodeType] || 0))) return 3;
    \\      if (typeof filter === 'function') return filter(n);
    \\      if (filter && typeof filter.acceptNode === 'function') return filter.acceptNode(n);
    \\      return 1;
    \\    };
    \\  }
    \\  function makeTreeWalker(root, whatToShow, filter){
    \\    var f = __twFilter(whatToShow, filter);
    \\    function kids(n){ return (n && n.children) ? n.children : []; }
    \\    function parentOf(n){ return n ? n.parentNode : null; }
    \\    var tw = {
    \\      root: root,
    \\      whatToShow: (whatToShow === undefined || whatToShow === null || whatToShow === 0) ? 4294967295 : (whatToShow >>> 0),
    \\      filter: filter || null,
    \\      currentNode: root
    \\    };
    \\    tw.parentNode = function(){
    \\      var n = this.currentNode;
    \\      while (n && n !== this.root) {
    \\        n = n.parentNode;
    \\        if (n && n !== this.root && f(n) === 1) { this.currentNode = n; return n; }
    \\      }
    \\      return this.root && f(this.root) === 1 && this.root !== this.currentNode ? (this.currentNode = this.root, this.root) : null;
    \\    };
    \\    tw.firstChild = function(){
    \\      var n = this.currentNode;
    \\      while (n) {
    \\        var ks = kids(n);
    \\        if (!ks.length) return null;
    \\        n = ks[0];
    \\        var r = f(n);
    \\        if (r === 1) { this.currentNode = n; return n; }
    \\        if (r === 2) return null;   // REJECT：整棵子树剪掉
    \\      }
    \\      return null;
    \\    };
    \\    tw.lastChild = function(){
    \\      var n = this.currentNode;
    \\      while (n) {
    \\        var ks = kids(n);
    \\        if (!ks.length) return null;
    \\        n = ks[ks.length - 1];
    \\        var r = f(n);
    \\        if (r === 1) { this.currentNode = n; return n; }
    \\        if (r === 2) return null;
    \\      }
    \\      return null;
    \\    };
    \\    tw.nextSibling = function(){
    \\      var n = this.currentNode;
    \\      if (n === this.root) return null;
    \\      while (n) {
    \\        var p = parentOf(n);
    \\        if (!p) return null;
    \\        var ks = kids(p), i = ks.indexOf(n);
    \\        while (i >= 0 && i + 1 < ks.length) {
    \\          n = ks[++i];
    \\          var r = f(n);
    \\          if (r === 1) { this.currentNode = n; return n; }
    \\          if (r === 3) { var ks2 = kids(n); if (ks2.length && f(ks2[0]) === 1) { this.currentNode = ks2[0]; return ks2[0]; } }
    \\        }
    \\        return null;
    \\      }
    \\      return null;
    \\    };
    \\    tw.previousSibling = function(){
    \\      var n = this.currentNode;
    \\      if (n === this.root) return null;
    \\      var p = parentOf(n);
    \\      if (!p) return null;
    \\      var ks = kids(p), i = ks.indexOf(n);
    \\      while (i > 0) {
    \\        n = ks[--i];
    \\        var r = f(n);
    \\        if (r === 1) { this.currentNode = n; return n; }
    \\        if (r === 3) {
    \\          // SKIP：往下找它最后一个被接受的子孙
    \\          var deep = n;
    \\          while (true) {
    \\            var kk = kids(deep);
    \\            if (!kk.length) break;
    \\            var cand = null;
    \\            for (var q = kk.length - 1; q >= 0; q--) { var rr = f(kk[q]); if (rr === 1) { cand = kk[q]; break; } if (rr === 3) { cand = kk[q]; break; } }
    \\            if (!cand) break;
    \\            deep = cand;
    \\            if (f(deep) === 1) { this.currentNode = deep; return deep; }
    \\          }
    \\        }
    \\      }
    \\      return null;
    \\    };
    \\    tw.nextNode = function(){
    \\      var node = this.currentNode, result = 1;
    \\      while (true) {
    \\        while (result !== 2) {
    \\          var ks = kids(node);
    \\          if (!ks.length) break;
    \\          node = ks[0];
    \\          result = f(node);
    \\          if (result === 1) { this.currentNode = node; return node; }
    \\        }
    \\        var sib = null;
    \\        while (node) {
    \\          if (node === this.root) return null;
    \\          var p = parentOf(node);
    \\          var kp = p ? kids(p) : [];
    \\          var idx = kp.indexOf(node);
    \\          if (idx >= 0 && idx + 1 < kp.length) { sib = kp[idx + 1]; break; }
    \\          node = p;
    \\        }
    \\        if (!sib) return null;
    \\        node = sib;
    \\        result = f(node);
    \\        if (result === 1) { this.currentNode = node; return node; }
    \\      }
    \\    };
    \\    tw.previousNode = function(){
    \\      var node = this.currentNode, result = 1;
    \\      while (true) {
    \\        if (node === this.root) return null;
    \\        var p = parentOf(node), kp = p ? kids(p) : [], idx = kp.indexOf(node);
    \\        if (idx > 0) {
    \\          node = kp[idx - 1];
    \\          result = f(node);
    \\          if (result === 2) continue;
    \\          if (result === 1) { this.currentNode = node; return node; }
    \\        } else {
    \\          node = p;
    \\          if (!node) return null;
    \\          result = f(node);
    \\          if (result === 1) { this.currentNode = node; return node; }
    \\          continue;
    \\        }
    \\        while (result !== 2) {
    \\          var ks = kids(node);
    \\          if (!ks.length) break;
    \\          var last = ks[ks.length - 1];
    \\          node = last;
    \\          result = f(node);
    \\          if (result === 1) { this.currentNode = node; return node; }
    \\        }
    \\      }
    \\    };
    \\    return tw;
    \\  }
    \\  Node.prototype.createTreeWalker = function(root, whatToShow, filter){
    \\    if (root === undefined || root === null) throw new TypeError('createTreeWalker: root is required');
    \\    return makeTreeWalker(root, whatToShow, filter);
    \\  };
    \\  // <dialog>：只做 DOM 语义（open / returnValue / close 事件），不上屏、不做 ::backdrop / 模态阻塞。
    \\  // IDL 反射只认 null 命名空间的那个属性：`setAttributeNS('foo', 'open', ...)` 不该让
    \\  // `details.open` 变 true（WPT：A namespaced open attribute does not fire a toggle event）。
    \\  function __nullNsAttr(n, local){
    \\    if (!n._attrs || n._attrs[local] === undefined) return false;
    \\    var a = n._attrNodes && n._attrNodes[local];
    \\    if (!a) return true;
    \\    var ns = a.namespaceURI;
    \\    return ns === null || ns === undefined || ns === '';
    \\  }
    \\  Object.defineProperty(Node.prototype, 'open', {
    \\    get: function(){ return __nullNsAttr(this, 'open'); },
    \\    set: function(v){
    \\      if (v) { if (this._attrs['open'] === undefined) this.setAttribute('open', ''); }
    \\      else if (this._attrs['open'] !== undefined) this.removeAttribute('open');
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'returnValue', {
    \\    get: function(){ return this.__returnValue === undefined ? '' : this.__returnValue; },
    \\    set: function(v){ this.__returnValue = String(v); }
    \\  });
    \\  function __dialogOpen(d, name){
    \\    if (d._attrs['open'] !== undefined) domError(name + ': the dialog is already open', 'InvalidStateError');
    \\    d._attrs['open'] = '';
    \\    d.__syncUp();
    \\    // 规范：show/showModal 之后焦点落在 autofocus 后代，否则落在 dialog 自己
    \\    var t = null;
    \\    (function walk(n){
    \\      for (var i = 0; i < n.children.length && !t; i++) {
    \\        if (n.children[i].nodeType === 1 && n.children[i]._attrs['autofocus'] !== undefined) t = n.children[i];
    \\        walk(n.children[i]);
    \\      }
    \\    })(d);
    \\    var f = t || (typeof d.focus === 'function' ? d : null);
    \\    if (f && typeof f.focus === 'function') f.focus();
    \\  }
    \\  Node.prototype.show = function(){ __dialogOpen(this, 'show'); };
    \\  Node.prototype.showModal = function(){ this.__modal = true; __dialogOpen(this, 'showModal'); };
    \\  Node.prototype.close = function(rv){
    \\    if (rv !== undefined) this.returnValue = rv;
    \\    this.__modal = false;
    \\    if (this._attrs['open'] === undefined) return;
    \\    delete this._attrs['open'];
    \\    this.__syncUp();
    \\    try {
    \\      var ev = new g.Event('close');
    \\      ev.bubbles = false; ev.cancelable = false;
    \\      this.dispatchEvent(ev);
    \\    } catch (e) { /* 事件层没通不影响 open 状态结算 */ }
    \\  };
    \\  // ---- T7-F-A：iframe 子文档（DOM / 事件层）----
    \\  // 分工（见 docs/TODO.md 的 T7-F 节）：
    \\  //   · 这一层只管 JS 侧骨架与事件：子文档 DOM 由 JS 侧分词器（parseHTML）建，
    \\  //     contentWindow 是最小对象（document / frameElement / 父链），没有独立 realm、没有 postMessage；
    \\  //   · 上屏不在这层：T7-F-B 由 src/page/frames.zig 在同一 canvas 上另建一份 litehtml 文档，
    \\  //     按其盒子宽排版、画在父文档之后、裁剪夹到盒子里（子文档真上屏已通，B1–B9）；
    \\  //   · 于是同一份 iframe HTML 会被解析两遍（JS 侧一遍、frames.zig 一遍），这是刻意的取舍：
    \\  //     借真容器会让每个 iframe 在真树里多一层 display:none 子树，搬走时还得整树 forgetTree，
    \\  //     代价比拆两遍高一个量级。
    \\  g.HTMLIFrameElement = function HTMLIFrameElement(){
    \\    var n = new Node('iframe', false, '');
    \\    n.__frameDoc = null;
    \\    n.__frameWin = null;
    \\    return n;
    \\  };
    \\  g.HTMLIFrameElement.prototype = Node.prototype;
    \\  // 页面里解析出来的 <iframe> 不是 createElement 建的，所以访问器挂在 Node.prototype 上
    \\  // 按标签判；非 iframe 读到 undefined（等价于「没这个属性」）。
    \\  Object.defineProperty(Node.prototype, 'contentDocument', {
    \\    configurable: true,
    \\    get: function(){
    \\      if (!this.tagName || String(this.tagName).toLowerCase() !== 'iframe') return undefined;
    \\      return this.__frameDoc || null;
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'contentWindow', {
    \\    configurable: true,
    \\    get: function(){
    \\      if (!this.tagName || String(this.tagName).toLowerCase() !== 'iframe') return undefined;
    \\      return this.__frameWin || null;
    \\    }
    \\  });
    \\  function __makeFrameWindow(sub, node){
    \\    // 子窗口的原型就是 g：接口对象（NodeList / DOMException 等）、定时器、window 上的
    \\    // 杂项全沿原型链拿到，不逐个复制。复制法漏一个名字就会在
    \\    // `x instanceof win.NodeList`、`win.DOMException` 这类判据上直接炸。
    \\    var w = Object.create(g);
    \\    var own = {
    \\      document: sub,
    \\      frameElement: node,
    \\      name: '',
    \\      closed: false,
    \\      length: 0,
    \\      addEventListener: function(t, fn, o){ sub.addEventListener(t, fn, o); },
    \\      removeEventListener: function(t, fn, o){ sub.removeEventListener(t, fn, o); },
    \\      dispatchEvent: function(ev){ return sub.dispatchEvent(ev); }
    \\    };
    \\    for (var k in own) if (Object.prototype.hasOwnProperty.call(own, k)) w[k] = own[k];
    \\    w.window = w;
    \\    w.self = w;
    \\    w.parent = g;
    \\    w.top = g;
    \\    return w;
    \\  }
    \\  // 把 <html>/<head>/<body> 拆开搬到子文档骨架上；散内容按解析器口径落进 body。
    \\  // 帧文档的 html / head / body 是 newDocument() 造的裸节点，innerHTML 解析出来的那三个
    \\  // 带属性的同名元素只被取走了子节点、自己被扔掉 —— id / lang / dir / class 全丢，
    \\  // documentElement.getAttribute('id') 恒为 null。WPT 的 html / body / :root / :lang 一族就死在这。
    \\  function __copyAttrs(src, dst){
    \\    if (!src || !dst || !src._attrs) return;
    \\    for (var k in src._attrs) dst._attrs[k] = src._attrs[k];
    \\  }
    \\  function __adoptFrameTree(sub, box){
    \\    var head = sub.head, body = sub.body;
    \\    var kids = box.children.slice();
    \\    for (var i = 0; i < kids.length; i++) {
    \\      var n = kids[i];
    \\      var tn = (n.nodeType === 1 && n.tagName) ? String(n.tagName).toLowerCase() : '';
    \\      if (tn === 'html') {
    \\        var inner = n.children.slice();
    \\        __copyAttrs(n, sub.documentElement);
    \\        for (var j = 0; j < inner.length; j++) {
    \\          var c = inner[j];
    \\          var ct = (c.nodeType === 1 && c.tagName) ? String(c.tagName).toLowerCase() : '';
    \\          if (ct === 'head') { __copyAttrs(c, head); while (c.children.length) head.appendChild(c.children[0]); }
    \\          else if (ct === 'body') { __copyAttrs(c, body); while (c.children.length) body.appendChild(c.children[0]); }
    \\          else { body.appendChild(c); }
    \\        }
    \\      } else if (n.nodeType === 3 && !String(n.data === undefined ? "" : n.data).replace(/\s+/g, "")) {
    \\        continue;   // <html> 之外的空白文本直接丢（真解析器也不会留）
    \\      } else {
    \\        body.appendChild(n);
    \\      }
    \\    }
    \\  }
    \\  function __frameLoadEvent(node){
    \\    var ev = Object.create(g.Event.prototype);
    \\    ev.type = 'load';
    \\    ev.bubbles = false;
    \\    ev.cancelable = false;
    \\    ev.target = node;
    \\    ev.currentTarget = node;
    \\    ev.eventPhase = 2;
    \\    ev.defaultPrevented = false;
    \\    ev.isTrusted = false;
    \\    ev._stopNow = false;
    \\    fireAll(node, ev, false);
    \\  }
    \\  // 宿主（Zig）拿到 src 内容后调它；probe 直接调。返回子文档，参数不对返回 null。
    \\  // load 按 DOM 口径异步发，且只在这一帧真的入文档后才发（没入文档就排队重来）。
    \\  g.__frameLoad = function(node, html, url, mime){
    \\    if (!node || node.nodeType !== 1) return null;
    \\    var sub = newDocument();
    \\    sub.URL = url || 'about:blank';
    \\    sub.documentURI = sub.URL;
    \\    // 文档类型由后缀定（T7-W-C）：contentType 决定 createElement 的默认命名空间，
    \\    // 写死 text/html 会让 .xhtml/.xml/.svg 三种用例必判错。
    \\    sub.contentType = mime ? String(mime) : 'text/html';
    \\    sub.__nsForCreate = (sub.contentType === 'text/html' || sub.contentType === 'application/xhtml+xml')
    \\                        ? 'http://www.w3.org/1999/xhtml' : null;
    \\    sub.readyState = 'loading';
    \\    // XML 声明（<?xml version=…?>）不是根元素的一部分：HTML 解析器会把它当 PI 塞进 body，
    \\    // documentElement.textContent 就多出 'version="1.0" encoding="utf-8"'（WPT 逐字比这条）。
    \\    // 帧内容一律先剥掉声明再喂解析器。
    \\    if (html === undefined || html === null) html = "";
    \\    html = String(html).replace(/^\s*<\?xml[^>]*\?>/, '');
    \\    var box = (node._doc || doc).createElement("div");
    \\    box.innerHTML = html === undefined || html === null ? "" : String(html);
    \\    __adoptFrameTree(sub, box);
    \\    node.__frameDoc = sub;
    \\    node.__frameWin = __makeFrameWindow(sub, node);
    \\    // 注意：defaultView 是 Node.prototype 上只有 getter 的访问器，写 sub.defaultView = win
    \\    // 在非严格模式静默无效（严格模式直接抛），必须写它背后的槽位 __frameWin。
    \\    sub.__frameWin = node.__frameWin;
    \\    sub.readyState = 'complete';
    \\    var tries = 0;
    \\    var fire = function(){
    \\      if (!node.isConnected && tries++ < 32) { setTimeout(fire, 0); return; }
    \\      if (g.__stats) g.__stats.frameLoad = (g.__stats.frameLoad || 0) + 1;
    \\      __frameLoadEvent(node);
    \\    };
    \\    setTimeout(fire, 0);
    \\    return sub;
    \\  };
    \\  // 由后缀推 MIME。查表与 WPT 的 testExtensions 对齐：html/xhtml/xml/svg。
    \\  function __frameMime(url){
    \\    var u = String(url).toLowerCase();
    \\    var q = u.indexOf('?'); if (q >= 0) u = u.slice(0, q);
    \\    var h = u.indexOf('#'); if (h >= 0) u = u.slice(0, h);
    \\    if (/\.xhtml$/.test(u)) return 'application/xhtml+xml';
    \\    if (/\.svg$/.test(u)) return 'image/svg+xml';
    \\    if (/\.xml$/.test(u)) return 'application/xml';
    \\    return 'text/html';
    \\  }
    \\  // 入文档时拉一次 src 内容并建子文档。宿主没接钩子（真浏览器 / 老探针）就静默不动。
    \\  // 子浏览上下文只给「有浏览上下文」的文档：主文档（真窗口）与帧文档（iframe 自己的）。
    \\  // createDocument / createHTMLDocument 造出来的文档没有浏览上下文，塞进去的 iframe 不该有
    \\  // contentWindow（frame-post-connection-steps 有一条专测这个，我们原来给它造了 about:blank）。
    \\  function __docHasBC(d){
    \\    if (!d) return false;
    \\    if (d === (g.__rawDoc || doc)) return true;
    \\    return !!d.__frameWin;
    \\  }
    \\  function __frameStart(node){
    \\    if (!node || node.__frameDoc || node.__frameLoading) return;
    \\    if (!__docHasBC(node._doc || doc)) return;
    \\    // 站点和 WPT 里 iframe.src 基本是 IDL 赋值（`f.src = '...'`），我们这层桩不做属性反射，
    \\    // 它只会落成实例自有属性、_attrs 里没有名字——只读 getAttribute 会永远拿到 null，
    \\    // 整条帧源通路就静默不动（2026-12-20 首次全量跑测就是这么白跑的：成绩与修前逐条一致）。
    \\    // 注意：判"有没有 IDL 赋值"必须用 hasOwnProperty——直接读 node.src 会穿到被 WPT 包成
    \\    // Proxy 的 Node.prototype 上，被 __missing 记成「缺 src」（2026-12-20 记出 56 次噪音）。
    \\    var src = null;
    \\    if (Object.prototype.hasOwnProperty.call(node, 'src')) src = node.src;
    \\    else if (node.getAttribute) src = node.getAttribute('src');
    \\    if (!src) {
    \\      // 规格（DOM / HTML）：没写 src 的 iframe 也有一份初始 about:blank 文档与 contentWindow。
    \\      // 原来这里直接 return —— contentWindow 恒 null，realm 一族 42 条全卡在这扇门上。
    \\      g.__frameLoad(node, "", 'about:blank', 'text/html');
    \\      return;
    \\    }
    \\    if (typeof __zf_frame_fetch !== 'function') return;
    \\    node.__frameLoading = 1;
    \\    var txt = null;
    \\    try { txt = __zf_frame_fetch(String(src)); } catch (e) { txt = null; }
    \\    node.__frameLoading = 0;
    \\    if (typeof txt !== 'string') {
    \\      if (g.__stats) g.__stats.frameMiss = (g.__stats.frameMiss || 0) + 1;
    \\      return;
    \\    }
    \\    g.__frameLoad(node, txt, String(src), __frameMime(String(src)));
    \\  }
    \\  g.__frameStart = __frameStart;
    \\  // 插入路径的公共尾巴：只对 iframe 动手（别的一律走不到下一行）。
    \\  function __frameAfterInsert(n){
    \\    if (n && n.nodeType === 1 && n.tagName && String(n.tagName).toLowerCase() === 'iframe') __frameStart(n);
    \\  }
    \\  // `new Document()` 造的是**空 XML 文档**（没有 documentElement），
    \\  // 不能指到主文档上，否则 lookupNamespaceURI 会借到页面的 <html>。
    \\  g.Document = function Document(){
    \\    var d = newDocument();
    \\    d.children.length = 0;
    \\    d.documentElement = null;
    \\    d.body = null;
    \\    d.head = null;
    \\    d.doctype = null;
    \\    d.contentType = 'application/xml';
    \\    return d;
    \\  };
    \\  g.Document.prototype = DOC_PROTO;
    \\  // XMLDocument：createDocument 造出来的文档原型（WPT 直接比 Object.getPrototypeOf(doc)）
    \\  // 真浏览器里 new XMLDocument() 抛 TypeError，这里照做；建的活由 createDocument 干
    \\  g.XMLDocument = function XMLDocument(){ throw new TypeError('Illegal constructor'); };
    \\  g.XMLDocument.prototype = Object.create(DOC_PROTO);
    \\  // DOMImplementation 同上是 Illegal constructor（WPT 断言 new DOMImplementation() 抛 TypeError）
    \\  g.DOMImplementation = function DOMImplementation(){ throw new TypeError('Illegal constructor'); };
    \\  g.DOMImplementation.prototype = IMPL_PROTO;
    \\  g.HTMLDocument = function HTMLDocument(){ return doc; };
    \\  g.HTMLDocument.prototype = DOC_PROTO;
    \\  
    \\  g.Text = function Text(d){ return new Node('#text', true, d === undefined ? '' : String(d)); };
    \\  g.Text.prototype = Node.prototype;
    \\  g.DocumentFragment = function DocumentFragment(){ return new Node('#document-fragment', false, '', 11); };
    \\  g.DocumentFragment.prototype = Node.prototype;
    \\  g.Comment = function Comment(d){ return new Node('#comment', false, d === undefined ? '' : String(d), 8); };
    \\  g.Comment.prototype = Node.prototype;
    \\  // 新规范里 PI 有属性表（data 解析出来的），WPT 会 `new ProcessingInstruction` / instanceof 它
    \\  g.ProcessingInstruction = function ProcessingInstruction(){ return new Node('#processing-instruction', false, '', 7); };
    \\  g.ProcessingInstruction.prototype = Node.prototype;
    \\  g.DocumentType = function DocumentType(){ return new Node('#doctype', false, '', 10); };
    \\  g.DocumentType.prototype = Node.prototype;
    \\  // CDATASection 是 Text 的子接口：node-creation-realm 拿 window.CDATASection 当 instanceof 右操作数，
    \\  // 名字不存在时报的是 "invalid 'instanceof' right operand"（不是断言失败，容易被误读成用例坏了）。
    \\  g.CDATASection = __ifaceCtor(function(v){ return !!v && v.nodeType === 4; });
    \\  g.CDATASection.prototype = Object.create(Node.prototype);
    \\  // 集合的 instanceof：我们的集合是 Proxy（不是数组），
    \\  // 靠一处 '__coll' 标记区分 NodeList（childNodes / querySelectorAll）与
    \\  // HTMLCollection（getElementsBy*）——WPT 的 tagNameNS 用例专门断言这个区分。
    \\  function __makeCollCtor(kind){
    \\    var f = function(){};
    \\    try {
    \\      Object.defineProperty(f, Symbol.hasInstance, {
    \\        value: function(v){ return !!v && v.__coll === kind; }
    \\      });
    \\    } catch (e) {}
    \\    return f;
    \\  }
    \\  g.NodeList = __makeCollCtor('node');
    \\  g.HTMLCollection = __makeCollCtor('html');
    \\  g.Attr = function Attr(){ return makeAttr(null, null, '', ''); };
    \\  g.Attr.prototype = ATTR_PROTO;
    \\  g.CharacterData = Node;
    \\  doc.activeElement = doc.body;
    \\  if (doc.body.__p) g.__byPtr[doc.body.__p] = doc.body;
    \\  // document 也套一层（原型已在上面对 doc 的创建之前换好了）
    \\  // 文档对象是 Object.create(Node.prototype) 出来的裸对象，不走 Node 构造，
  \\  // 所以这里补一次登记，否则 body/head/documentElement 这类会被记成缺 API。
  \\  if (g.__wpt) { g.__noteOwn(doc); g.__rawDoc = doc; g.document = doc = g.__wrapRec(doc, 'document'); }
  \\  // 主文档的 doctype 必须是文档的第一个孩子：document.doctype 早就在了，但没挂进 children，
  \\  // 结果 doctype.parentNode 是 null、document.childNodes.length 少一个（adoptNode 用例直接比这两条）。
  \\  if (doc.doctype && doc.children[0] !== doc.doctype) {
  \\    doc.children.unshift(doc.doctype);
  \\    doc.doctype.parentNode = doc;
  \\    doc.doctype._doc = g.__rawDoc || doc;
  \\  }
    \\
    \\  // 探针用：这一点下面是哪个元素（返回 'TAG@ptr'，没命中返回 '#none'）
    \\  g.__fun_hit = function(x, y){
    \\    var p = __zf_hit(x, y);
    \\    if (!p) return '#none';
    \\    var n = g.__byPtr[p];
    \\    return (n ? n.tagName : '#ptr') + '@' + p;
    \\  };
    \\  // 命中 -> 最近的「自己认识」的节点：文本段和没登记的元素都没有 __p 映射，
    \\  // 沿真实 parent 往上走，直到撞进 __byPtr。
    \\  g.__fun_hit_node = function(x, y){
    \\    var p = __zf_hit(x, y);
    \\    var hops = 0;
    \\    while (p && !g.__byPtr[p]) { p = __zf_parent(p); hops++; }
    \\    if (!p) return null;
    \\    var n = g.__byPtr[p];
    \\    n.__hops = hops;
    \\    return n;
    \\  };
    \\  // 按标签找第一个元素（探针要拿它的矩形）
    \\  g.__fun_find = function(tag){
    \\    tag = String(tag).toUpperCase();
    \\    var stack = [doc.body];
    \\    while (stack.length) {
    \\      var n = stack.pop();
    \\      if (n.nodeType === 1 && n.tagName === tag) return n;
    \\      for (var i = n.children.length - 1; i >= 0; i--) stack.push(n.children[i]);
    \\    }
    \\    return null;
    \\  };
    \\  // 探针用：节点的矩形 "x,y,w,h"（文档坐标，必须在 render 之后调）
    \\  g.__fun_place = function(tag){
    \\    var n = (typeof tag === 'string') ? g.__fun_find(tag) : tag;
    \\    if (!n || !n.__p) return '';
    \\    return __zf_placement(n.__p);
    \\  };
    \\  // 真·点哪儿打哪儿：先命中测试，再往上找登记过的节点，最后在它身上派发 click。
    \\  // 返回 'TAG@x,y(hops=N)' 或 '#none'。
    \\  g.__fun_click_at = function(x, y){
    \\    var n = g.__fun_hit_node(x, y);
    \\    if (!n) return '#none';
    \\    var ev = new FunEvent('click', { bubbles: true, cancelable: true, clientX: x, clientY: y });
    \\    dispatchTo(n, ev);
    \\    return n.tagName + '@' + x + ',' + y + '(hops=' + n.__hops + ')';
    \\  };
    \\  // 探针用：按标签找到第一个元素，发一个真冒泡的 click
    \\  g.__fun_click_tag = function(tag){
    \\    var n = g.__fun_find(tag);
    \\    if (!n) return null;
    \\    n.dispatchEvent(new FunEvent('click', { bubbles: true, cancelable: true }));
    \\    return n.tagName;
    \\  };
    \\  // ---- DOMParser ----
    \\  // XML 分支没有现成解析器（litehtml 只有 gumbo 的 HTML 模式），这里自己扫一遍：
    \\  // 只做 XML 用得到的四件事——元素、属性、文本、`<?target data?>`，
    \\  // 外加注释 / CDATA / DOCTYPE 三个边角。不做命名空间解析、不做 DTD 校验。
    \\  function __xmlUnent(x){
    \\    return String(x).replace(/&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z][a-zA-Z0-9]*);/g, function(m, b){
    \\      if (b.charAt(0) === '#') {
    \\        var cp = (b.charAt(1) === 'x' || b.charAt(1) === 'X')
    \\          ? parseInt(b.slice(2), 16) : parseInt(b.slice(1), 10);
    \\        if (!isFinite(cp)) return m;
    \\        try { return String.fromCodePoint(cp); } catch (e) { return m; }
    \\      }
    \\      var t = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" };
    \\      return Object.prototype.hasOwnProperty.call(t, b) ? t[b] : m;
    \\    });
    \\  }
    \\  function __xmlParse(src){
    \\    // XML 文档不能带 HTML 的骨架：把 newDocument 造出来的 html/head/body 清干净
    \\    var d = newDocument();
    \\    d.children.length = 0;
    \\    d.documentElement = null;
    \\    d.body = null;
    \\    d.head = null;
    \\    d.doctype = null;
    \\    d.contentType = 'application/xml';
    \\    var s = String(src), i = 0, n = s.length, stack = [];
    \\    function push(nd){
    \\      nd._doc = d;
    \\      var p = stack.length ? stack[stack.length - 1] : null;
    \\      if (p) { nd.parentNode = p; p.children.push(nd); }
    \\      else { nd.parentNode = d; d.children.push(nd); }
    \\    }
    \\    while (i < n) {
    \\      var lt = s.indexOf('<', i);
    \\      if (lt < 0) lt = n;
    \\      if (lt > i) push(d.createTextNode(__xmlUnent(s.slice(i, lt))));
    \\      if (lt >= n) break;
    \\      i = lt;
    \\      if (s.substr(i, 4) === '<!--') {
    \\        var ce = s.indexOf('-->', i + 4); if (ce < 0) ce = n;
    \\        push(d.createComment(s.slice(i + 4, ce))); i = ce + 3; continue;
    \\      }
    \\      if (s.substr(i, 9) === '<![CDATA[') {
    \\        var de = s.indexOf(']]>', i + 9); if (de < 0) de = n;
    \\        push(new Node('#cdata-section', true, s.slice(i + 9, de), 4)); i = de + 3; continue;
    \\      }
    \\      if (s.substr(i, 2) === '<?') {
    \\        var pe = s.indexOf('?>', i + 2); if (pe < 0) pe = n;
    \\        var body = s.slice(i + 2, pe);
    \\        var sp = body.search(/[ \t\r\n]/);
    \\        var tgt = sp < 0 ? body : body.slice(0, sp);
    \\        var dta = sp < 0 ? '' : body.slice(sp + 1);
    \\        push(d.createProcessingInstruction(tgt, dta)); i = pe + 2; continue;
    \\      }
    \\      if (s.substr(i, 2) === '<!') {
    \\        var dte = s.indexOf('>', i); if (dte < 0) dte = n;
    \\        var dt = d.implementation.createDocumentType(s.slice(i + 2, dte).trim(), '', '');
    \\        dt._doc = d;
    \\        dt.parentNode = d;
    \\        d.children.push(dt);
    \\        d.doctype = dt;
    \\        i = dte + 1; continue;
    \\      }
    \\      if (s.substr(i, 2) === '</') {
    \\        var ge = s.indexOf('>', i); if (ge < 0) ge = n;
    \\        if (stack.length) stack.pop();
    \\        i = ge + 1; continue;
    \\      }
    \\      // 开始标签：名字保持原样（XML 区分大小写，不能走 Node 构造里的大写化）
    \\      var j = i + 1, name = '';
    \\      while (j < n && !/[ \t\r\n/>]/.test(s.charAt(j))) { name += s.charAt(j); j++; }
    \\      var el = new Node(name, false, '');
    \\      el.tagName = name; el.nodeName = name; el._ln = name; el._ns = null;
    \\      var selfClosed = false;
    \\      while (j < n) {
    \\        while (j < n && /[ \t\r\n]/.test(s.charAt(j))) j++;
    \\        if (j >= n) break;
    \\        if (s.charAt(j) === '>') { j++; break; }
    \\        if (s.substr(j, 2) === '/>') { j += 2; selfClosed = true; break; }
    \\        var an = '';
    \\        while (j < n && !/[ \t\r\n=/>]/.test(s.charAt(j))) { an += s.charAt(j); j++; }
    \\        while (j < n && /[ \t\r\n]/.test(s.charAt(j))) j++;
    \\        var av = '';
    \\        if (s.charAt(j) === '=') {
    \\          j++;
    \\          while (j < n && /[ \t\r\n]/.test(s.charAt(j))) j++;
    \\          var q = s.charAt(j);
    \\          if (q === '"' || q === "'") {
    \\            var qe = s.indexOf(q, j + 1); if (qe < 0) qe = n;
    \\            av = __xmlUnent(s.slice(j + 1, qe));
    \\            j = qe + 1;
    \\          } else {
    \\            while (j < n && !/[ \t\r\n/>]/.test(s.charAt(j))) { av += s.charAt(j); j++; }
    \\            av = __xmlUnent(av);
    \\          }
    \\        }
    \\        if (an) { if (el.__setAttrRaw) el.__setAttrRaw(an, av); else el._attrs[an] = av; }
    \\      }
    \\      // Q14：XML 解析要认 xmlns。元素的命名空间是 tagName 大小写的判据之一：
    \\      // DOMParser('text/xml') 解析 `<div xmlns="…xhtml">` 得到的元素本身在 XHTML 命名空间里，
    \\      // 只是所在文档是 XML —— importNode 进 HTML 文档后 tagName 必须变 DIV。原先一律 _ns = null 就答成 div。
    \\      var dnsFound = false, dnsVal = null;
    \\      for (var dk in el._attrs) {
    \\        var dnm = dk;
    \\        if (el._attrNodes && el._attrNodes[dk] && el._attrNodes[dk].name) dnm = String(el._attrNodes[dk].name);
    \\        if (dnm === 'xmlns') { dnsVal = String(el._attrs[dk]); dnsFound = true; break; }
    \\      }
    \\      if (dnsFound) el._ns = (dnsVal === '' ? null : dnsVal);
    \\      else if (stack.length) el._ns = (stack[stack.length - 1]._ns === undefined ? null : stack[stack.length - 1]._ns);
    \\      push(el);
    \\      if (!selfClosed) stack.push(el);
    \\      i = j;
    \\    }
    \\    for (var k = 0; k < d.children.length; k++) {
    \\      if (d.children[k].nodeType === 1 && !d.documentElement) d.documentElement = d.children[k];
    \\    }
    \\    return d;
    \\  }
    \\  g.DOMParser = function DOMParser(){};
    \\  g.DOMParser.prototype.parseFromString = function(str, type){
    \\    type = String(type === undefined ? 'text/html' : type);
    \\    if (type === 'text/html') {
    \\      var hd = newDocument();
    \\      hd.contentType = 'text/html';
    \\      var nodes = parseHTML(hd, String(str));
    \\      for (var hi = 0; hi < nodes.length; hi++) hd.body.appendChild(nodes[hi]);
    \\      return hd;
    \\    }
    \\    // contentType 必须原样回传（WPT 拿它推 createElement 的命名空间，也比 MIME 字符串本身）
    \\    var xd = __xmlParse(str);
    \\    xd.contentType = type.toLowerCase();
    \\    return xd;
    \\  };
    \\  g.window = g;
    \\  // WPT 的异步用例几乎都是 window.addEventListener('load', …) 起跑。
    \\  // window 就是全局对象，不是 Node、没有事件表 —— 转发给当前 document（load 派发在 document 上）。
    \\  g.addEventListener = function(t, fn, o){ return g.document.addEventListener(t, fn, o); };
    \\  g.removeEventListener = function(t, fn, o){ return g.document.removeEventListener(t, fn, o); };
    \\  g.dispatchEvent = function(ev){ return g.document.dispatchEvent(ev); };
    \\  // 跑测器在脚本跑完后显式派发 load：真浏览器 parse 完就发，这里没有事件循环自动发。
    \\  // 顺序照规范：iframe 的 load 先于顶层文档的 load（用例靠它等 contentDocument）。
    \\  g.__fireLoad = function(){
    \\    var d = g.document || doc;
    \\    try { d.readyState = 'complete'; } catch (e) {}
    \\    try {
    \\      var frames = d.getElementsByTagName ? d.getElementsByTagName('iframe') : [];
    \\      for (var i = 0; i < frames.length; i++) {
    \\        var f = frames[i];
    \\        // 用例里的 iframe 多是「body 静态 HTML 里就有的」，那条路进不了 appendChild 的钩子，
    \\        // __frameStart 从来没被调过 → contentDocument 恒 null（createElementNS 那 441 条就是这个）。
    \\        // 派发 load 之前先补一刀：所有还没抓过的 iframe 都拉一次源。
    \\        try { if (typeof __frameStart === 'function') __frameStart(f); } catch (e) {}
    \\        if (f.__frameDoc && !f.__loadFired) { f.__loadFired = true; try { dispatchTo(f, new FunEvent('load')); } catch (e) {} }
    \\      }
    \\    } catch (e) {}
    \\    try { dispatchTo(d, new FunEvent('load')); } catch (e) {}
    \\    return 1;
    \\  };
    \\  g.self = g;
    \\  // React 的 scheduler 只要发现 MessageChannel 是函数就走 port 消息，否则退到 setTimeout。
    \\  // 这里用 Promise 微任务实现 MessageChannel：postMessage 到 A 必须触发 B.onmessage，
    \\  // 这样 JS_ExecutePendingJob 一泵就能把 render 推完，不需要真的定时器。
    \\  if (!g.MessageChannel) {
    \\    g.MessageChannel = function(){
    \\      var self = this;
    \\      function makePort(target){
    \\        return {
    \\          onmessage: null,
    \\          postMessage: function(m){
    \\            if (!target) return;
    \\            Promise.resolve().then(function(){
    \\              var f = target.onmessage;
    \\              if (typeof f !== 'function') return;
    \\              try { f({ data: m }); }
    \\              catch (e) { g.__logs.push('port: ' + e + ' @ ' + (e && e.stack)); }
    \\            });
    \\          },
    \\          close: function(){}
    \\        };
    \\      }
    \\      self.port1 = makePort(null);
    \\      self.port2 = makePort(self.port1);
    \\    };
    \\  }
    \\  if (!g.setTimeout) g.setTimeout = function(fn){
    \\    Promise.resolve().then(function(){
    \\      try { fn(); } catch (e) { g.__logs.push('timer: ' + e + ' @ ' + (e && e.stack)); }
    \\    });
    \\    return 1;
    \\  };
    \\  if (!g.clearTimeout) g.clearTimeout = function(){};
    \\  // rAF 垫片。每一帧回调结束都跑一次焦点修复：真浏览器在「渲染更新」时做这件事，
    \\  // 用例常用裸 requestAnimationFrame 等两帧来断言「焦点已修好」，
    \\  // 只在 harness 的 waitFor* 里结算会漏掉这些用例（fire-focusin-focusout 实测 1 vs 2）。
    \\  if (!g.requestAnimationFrame) g.requestAnimationFrame = function(fn){
    \\    Promise.resolve().then(function(){
    \\      try { fn(0); } catch (e) {}
    \\      try { if (typeof g.__focusFixup === 'function' && g.document) g.__focusFixup(g.document); } catch (e) {}
    \\    });
    \\    return 1;
    \\  };
    \\  if (!g.cancelAnimationFrame) g.cancelAnimationFrame = function(){};
    \\  if (!g.navigator) g.navigator = { userAgent: 'fun/0.1', language: 'zh-CN', platform: 'Win32' };
    \\  // location：href 可读可写，replace/assign/reload 都变成「宿主待导航」。
    \\  // 网页里最常见的跳转就这四种写法（百度那种壳页就是 location.replace）。
    \\  if (!g.location) {
    \\    var __loc_url = (typeof g.__fun_url === 'string' && g.__fun_url) ? g.__fun_url : 'about:blank';
    \\    var __loc = { protocol: 'about:', host: '', hostname: '', pathname: '/', search: '', hash: '' };
    \\    var __syncLoc = function(u){
    \\      __loc_url = String(u);
    \\      var m = /^([a-zA-Z][a-zA-Z0-9+.-]*:)\/\/([^\/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/.exec(__loc_url);
    \\      if (m) {
    \\        __loc.protocol = m[1]; __loc.hostname = (m[2] || '').split(':')[0]; __loc.host = m[2] || '';
    \\        __loc.pathname = m[3] || '/'; __loc.search = m[4] || ''; __loc.hash = m[5] || '';
    \\      }
    \\    };
    \\    __syncLoc(__loc_url);
    \\    var __go = function(u){ try { g.__zf_nav(String(u)); } catch (e) {} };
    \\    try {
    \\      Object.defineProperty(__loc, 'href', {
    \\        get: function(){ return __loc_url; },
    \\        set: function(v){ __syncLoc(v); __go(v); },
    \\        configurable: true
    \\      });
    \\    } catch (e) { __loc.href = __loc_url; }
    \\    __loc.replace = function(u){ __syncLoc(u); __go(u); };
    \\    __loc.assign = function(u){ __syncLoc(u); __go(u); };
    \\    __loc.reload = function(){ __go(__loc_url); };
    \\    g.location = __loc;
    \\  }

    \\  // 主文档有浏览上下文：document.location 就是 window.location（没有上下文的文档保持 null）
    \\  if (doc && !doc.location) doc.location = g.location;
    \\  if (!g.console) g.console = { log: function(){}, warn: function(){}, error: function(){} };
    \\  // 探针要看 React 自己报了什么（生产版把 render 错误交给 onRecoverableError / console.error）
    \\  if (!g.__logs) g.__logs = [];
    \\  (function(){
    \\    var old = g.console;
    \\    function rec(level){
    \\      return function(){
    \\        var s = '';
    \\        for (var i = 0; i < arguments.length; i++) {
    \\          var a = arguments[i];
    \\          try { s += (typeof a === 'string' ? a : String(a)) + ' '; } catch (e) { s += '<unprintable> '; }
    \\        }
    \\        g.__logs.push(level + ': ' + s);
    \\        if (g.__logs.length > 50) g.__logs.shift();
    \\      };
    \\    }
    \\    g.console = { log: rec('log'), warn: rec('warn'), error: rec('error'), info: rec('info') };
    \\  })();
    \\})();
;

fn argPtr(ctx: ?*c.JSContext, v: c.JSValue) ?usize {
    var d: f64 = 0;
    if (c.JS_ToFloat64(ctx, &d, v) != 0) return null;
    if (d <= 0) return null;
    return @intFromFloat(d);
}

fn argStr(ctx: ?*c.JSContext, v: c.JSValue) ?[*:0]const u8 {
    const s = c.JS_ToCStringLen2(ctx, null, v, false);
    return s;
}

fn zfAppend(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 2 or g_doc == null) return c.JS_NewInt32(ctx, 0);
    const t0 = nsNow();
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewInt32(ctx, 0);
    const s = argStr(ctx, argv[1]) orelse return c.JS_NewInt32(ctx, 0);
    defer c.JS_FreeCString(ctx, s);
    noteStructWrite(t0, nsNow());
    const rc = zf.fun_node_set_html(g_doc, p, s, 0);
    return c.JS_NewInt32(ctx, rc);
}

fn zfReplace(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 2 or g_doc == null) return c.JS_NewInt32(ctx, 0);
    const t0 = nsNow();
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewInt32(ctx, 0);
    const s = argStr(ctx, argv[1]) orelse return c.JS_NewInt32(ctx, 0);
    defer c.JS_FreeCString(ctx, s);
    noteStructWrite(t0, nsNow());
    const rc = zf.fun_node_set_html(g_doc, p, s, 1);
    return c.JS_NewInt32(ctx, rc);
}

// 追加并返回新节点指针（float64：x64 地址装不进 int32）
fn zfAppendChild(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 2 or g_doc == null) return c.JS_NewFloat64(ctx, 0);
    const t0 = nsNow();
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewFloat64(ctx, 0);
    const s = argStr(ctx, argv[1]) orelse return c.JS_NewFloat64(ctx, 0);
    defer c.JS_FreeCString(ctx, s);
    noteStructWrite(t0, nsNow());
    const child = zf.fun_node_append_child_html(g_doc, p, s);
    return c.JS_NewFloat64(ctx, @floatFromInt(child));
}

fn zfSetAttr(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 3 or g_doc == null) return c.JS_NewInt32(ctx, 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewInt32(ctx, 0);
    const name = argStr(ctx, argv[1]) orelse return c.JS_NewInt32(ctx, 0);
    defer c.JS_FreeCString(ctx, name);
    const value = argStr(ctx, argv[2]) orelse return c.JS_NewInt32(ctx, 0);
    defer c.JS_FreeCString(ctx, value);
    const rc = zf.fun_node_set_attr(g_doc, p, name, value);
    return c.JS_NewInt32(ctx, rc);
}

// 全局常量：body 的句柄（A/B 级只需要这一个挂点）
fn zfBody(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    _ = argc;
    _ = argv;
    if (g_doc == null) return c.JS_NewFloat64(ctx, 0);
    const root = zf.fun_doc_root(g_doc);
    const body = zf.fun_node_find(g_doc, root, "body", 0);
    return c.JS_NewFloat64(ctx, @floatFromInt(body));
}

// iframe 内容源：JS 传 src，宿主读文件写进 g_frame_buf。
// 返回字符串 = 读到了（空文件也是 ""）；返回 0 = 没内容（JS 侧用 typeof 判，不把 0 当空串）。
fn zfFrameFetch(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 1) return c.JS_NewInt32(ctx, 0);
    const f = g_frame_loader orelse return c.JS_NewInt32(ctx, 0);
    const url = argStr(ctx, argv[0]) orelse return c.JS_NewInt32(ctx, 0);
    defer c.JS_FreeCString(ctx, url);
    g_frame_buf.clearRetainingCapacity();
    if (!f(g_frame_loader_ctx, std.mem.span(url), &g_frame_buf, std.heap.page_allocator)) return c.JS_NewInt32(ctx, 0);
    if (g_frame_buf.items.len == 0) return c.JS_NewStringLen(ctx, "", 0);
    return c.JS_NewStringLen(ctx, g_frame_buf.items.ptr, @intCast(g_frame_buf.items.len));
}

fn defineFn(ctx: ?*c.JSContext, global: c.JSValue, name: [*c]const u8, f: *const c.JSCFunction) bool {
    const v = c.JS_NewCFunction(ctx, f, name, 3);
    if (c.JS_IsException(v)) return false;
    return c.JS_DefinePropertyValueStr(ctx, global, name, v, 7) != 0;
}

// 命中测试：给 JS 世界一个「这一点下面是哪个元素」。
// 返回 element* 的 float64（x64 地址装不进 int32）；0 表示没命中。
fn zfHit(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 2 or g_doc == null) return c.JS_NewFloat64(ctx, 0);
    var x: f64 = 0;
    var y: f64 = 0;
    if (c.JS_ToFloat64(ctx, &x, argv[0]) != 0) return c.JS_NewFloat64(ctx, 0);
    if (c.JS_ToFloat64(ctx, &y, argv[1]) != 0) return c.JS_NewFloat64(ctx, 0);
    const hit = zf.fun_doc_hit_test(g_doc, @intFromFloat(x), @intFromFloat(y));
    return c.JS_NewFloat64(ctx, @floatFromInt(hit));
}

// 第 index 个元素子节点（跳过文本段）。rewrite 之后重新贴指针用。
fn zfChildAt(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 2 or g_doc == null) return c.JS_NewFloat64(ctx, 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewFloat64(ctx, 0);
    var idx: i32 = 0;
    if (c.JS_ToInt32(ctx, &idx, argv[1]) != 0) return c.JS_NewFloat64(ctx, 0);
    const child = zf.fun_node_element_child_at(g_doc, p, idx);
    return c.JS_NewFloat64(ctx, @floatFromInt(child));
}

// 父节点句柄：命中点落在文本段或没登记的节点上时，JS 侧靠它往上找。
fn zfParent(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 1 or g_doc == null) return c.JS_NewFloat64(ctx, 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewFloat64(ctx, 0);
    const par = zf.fun_node_parent(g_doc, p);
    return c.JS_NewFloat64(ctx, @floatFromInt(par));
}

// 节点矩形（文档坐标）：探针要按真实坐标点下去，不能靠猜。
// 返回 "x,y,w,h"；不可见返回 ""。
fn zfPlacement(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 1 or g_doc == null) return c.JS_NewStringLen(ctx, "", 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewStringLen(ctx, "", 0);
    var box: [4]i32 = .{ 0, 0, 0, 0 };
    if (zf.fun_node_placement(g_doc, p, @ptrCast(&box[0])) == 0) return c.JS_NewStringLen(ctx, "", 0);
    var buf: [64]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{d},{d},{d},{d}", .{ box[0], box[1], box[2], box[3] }) catch
        return c.JS_NewStringLen(ctx, "", 0);
    return c.JS_NewStringLen(ctx, s.ptr, @intCast(s.len));
}

// 微秒级时钟：探针要量「派发本身」的耗时，不能把 JS 解析也算进去。
extern fn QueryPerformanceCounter(out: *i64) c_int;
extern fn QueryPerformanceFrequency(out: *i64) c_int;

// ---- T24-0 取证：C 类结构写的 JS 侧那一半 ----
//
// 一次结构写在账上被拆成四段（ser / parse / rebuild / layout）：
//   ser     = JS 字符串 → C 字符串的拷贝（本文件，`argStr` 那一步）
//   parse   = gumbo 片段解析 + 建 element（适配层）
//   rebuild = rebuild_render_tree 整树重建（适配层）
//   layout  = 帧末那一次 `fun_doc_render`（page 层）
// 前两段在每次写里都发生，layout 只在帧末发生一次 —— 这正是 B3-lite 要利用的差。
pub var dom_n: u64 = 0;
pub var dom_ser_ns: i64 = 0;
pub var dom_max_ns: i64 = 0;

pub fn resetDomStats() void {
    dom_n = 0;
    dom_ser_ns = 0;
    dom_max_ns = 0;
}

/// 记一次结构写：`t0` 是进函数时的时钟，`t1` 是取出 C 字符串之后的时钟。
fn noteStructWrite(t0: i64, t1: i64) void {
    const d = t1 - t0;
    dom_n += 1;
    dom_ser_ns += d;
    if (d > dom_max_ns) dom_max_ns = d;
}

pub fn nsNow() i64 {
    const S = struct {
        var freq: i64 = 0;
    };
    if (S.freq == 0) {
        var f: i64 = 1;
        _ = QueryPerformanceFrequency(&f);
        S.freq = if (f > 0) f else 1;
    }
    var v: i64 = 0;
    _ = QueryPerformanceCounter(&v);
    return @intCast(@divTrunc(@as(i128, v) * 1_000_000_000, S.freq));
}

var g_qpc_freq: i64 = 0;

fn zfNow(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    _ = argc;
    _ = argv;
    if (g_qpc_freq == 0) {
        var f: i64 = 1;
        _ = QueryPerformanceFrequency(&f);
        g_qpc_freq = if (f > 0) f else 1;
    }
    var v: i64 = 0;
    _ = QueryPerformanceCounter(&v);
    return c.JS_NewFloat64(ctx, @as(f64, @floatFromInt(v)) * 1000000.0 / @as(f64, @floatFromInt(g_qpc_freq)));
}

// ---- 滚动量：视口坐标 = 文档坐标 − 它。页面层用 setScroll 注入（T7-C 还没接）----
var g_scroll_x: i32 = 0;
var g_scroll_y: i32 = 0;

pub fn setScroll(x: i32, y: i32) void {
    g_scroll_x = x;
    g_scroll_y = y;
}

fn zfScroll(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    _ = argc;
    _ = argv;
    var buf: [32]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{d},{d}", .{ g_scroll_x, g_scroll_y }) catch
        return c.JS_NewStringLen(ctx, "", 0);
    return c.JS_NewStringLen(ctx, s.ptr, @intCast(s.len));
}

// 元素矩形（**视口**坐标，已减滚动量）：getBoundingClientRect 的底座。
// 返回 "x,y,w,h"；不可见返回 ""。
fn zfRect(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 1 or g_doc == null) return c.JS_NewStringLen(ctx, "", 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewStringLen(ctx, "", 0);
    var box: [4]i32 = .{ 0, 0, 0, 0 };
    if (zf.fun_node_placement(g_doc, p, @ptrCast(&box[0])) == 0) return c.JS_NewStringLen(ctx, "", 0);
    var buf: [64]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{d},{d},{d},{d}", .{
        box[0] - g_scroll_x, box[1] - g_scroll_y, box[2], box[3],
    }) catch return c.JS_NewStringLen(ctx, "", 0);
    return c.JS_NewStringLen(ctx, s.ptr, @intCast(s.len));
}

// 计算样式：prop 走 kebab-case CSS 名，返回 CSS 文本（"#rrggbb" / "12px" / "block"）。
// 不认识的属性原生回 0，这里转成 ""（getPropertyValue 的空值语义）。
var g_style_buf: [256]u8 = undefined;

fn zfComputed(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 2 or g_doc == null) return c.JS_NewStringLen(ctx, "", 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewStringLen(ctx, "", 0);
    const prop = argStr(ctx, argv[1]) orelse return c.JS_NewStringLen(ctx, "", 0);
    defer c.JS_FreeCString(ctx, prop);
    const n = zf.fun_node_computed_style(g_doc, p, prop, @ptrCast(&g_style_buf[0]), @intCast(g_style_buf.len));
    if (n <= 0) return c.JS_NewStringLen(ctx, "", 0);
    return c.JS_NewStringLen(ctx, @ptrCast(&g_style_buf[0]), @intCast(n));
}

// ---- 树遍历原生（C16 初始树镜像用）----
// 索引口径与 canvas.h 一致：child_at2 含文本段，child_count 也含文本段。

var g_tree_buf: [512]u8 = undefined;

fn zfRoot(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    _ = argc;
    _ = argv;
    if (g_doc == null) return c.JS_NewFloat64(ctx, 0);
    const root = zf.fun_doc_root(g_doc);
    return c.JS_NewFloat64(ctx, @floatFromInt(root));
}

fn zfTag(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 1 or g_doc == null) return c.JS_NewStringLen(ctx, "", 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewStringLen(ctx, "", 0);
    const n = zf.fun_node_tag(g_doc, p, @ptrCast(&g_tree_buf[0]), @intCast(g_tree_buf.len));
    if (n <= 0) return c.JS_NewStringLen(ctx, "", 0);
    return c.JS_NewStringLen(ctx, @ptrCast(&g_tree_buf[0]), @intCast(n));
}

fn zfIsText(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 1 or g_doc == null) return c.JS_NewInt32(ctx, 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewInt32(ctx, 0);
    return c.JS_NewInt32(ctx, zf.fun_node_is_text(g_doc, p));
}

fn zfText(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 1 or g_doc == null) return c.JS_NewStringLen(ctx, "", 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewStringLen(ctx, "", 0);
    const n = zf.fun_node_text(g_doc, p, @ptrCast(&g_tree_buf[0]), @intCast(g_tree_buf.len));
    if (n <= 0) return c.JS_NewStringLen(ctx, "", 0);
    return c.JS_NewStringLen(ctx, @ptrCast(&g_tree_buf[0]), @intCast(n));
}

fn zfAttrs(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 1 or g_doc == null) return c.JS_NewStringLen(ctx, "", 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewStringLen(ctx, "", 0);
    const n = zf.fun_node_attrs_dump(g_doc, p, @ptrCast(&g_tree_buf[0]), @intCast(g_tree_buf.len));
    if (n <= 0) return c.JS_NewStringLen(ctx, "", 0);
    return c.JS_NewStringLen(ctx, @ptrCast(&g_tree_buf[0]), @intCast(n));
}


fn zfChildCount(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 1 or g_doc == null) return c.JS_NewInt32(ctx, 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewInt32(ctx, 0);
    return c.JS_NewInt32(ctx, zf.fun_node_child_count(g_doc, p));
}

fn zfChildAt2(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 2 or g_doc == null) return c.JS_NewFloat64(ctx, 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewFloat64(ctx, 0);
    var idx: i32 = 0;
    if (c.JS_ToInt32(ctx, &idx, argv[1]) != 0) return c.JS_NewFloat64(ctx, 0);
    const child = zf.fun_node_child_at2(g_doc, p, idx);
    return c.JS_NewFloat64(ctx, @floatFromInt(child));
}

/// 把原生函数和 DOM 预置脚本装进 context。doc 必须是已经建好的 litehtml 文档。
/// 待处理的导航（`location.href=…` / `location.replace(…)` 落在这里）。
/// 脚本不自己发起网络请求：宿主每帧取一次，交给真正的导航栈去加载。
/// 只留最后一条：同一轮里连跳多次，真浏览器也只落到最后那个地址。
/// 当前文档地址：prelude 建 location 时拿它当 href 初值（相对跳转由宿主拼绝对）。
var g_url_buf: [1024]u8 = undefined;
var g_url_len: usize = 0;

pub fn setUrl(u: []const u8) void {
    const n = @min(u.len, g_url_buf.len);
    @memcpy(g_url_buf[0..n], u[0..n]);
    g_url_len = n;
}

var g_nav_buf: [2048]u8 = undefined;
var g_nav_len: usize = 0;

fn pushNav(url: []const u8) void {
    const n = @min(url.len, g_nav_buf.len);
    @memcpy(g_nav_buf[0..n], url[0..n]);
    g_nav_len = n;
}

/// 宿主取走待导航地址；没有就 null（取走即清空）。
pub fn takeNav(out: []u8) ?[]const u8 {
    if (g_nav_len == 0) return null;
    const n = @min(g_nav_len, out.len);
    @memcpy(out[0..n], g_nav_buf[0..n]);
    g_nav_len = 0;
    return out[0..n];
}

pub fn hasNav() bool {
    return g_nav_len > 0;
}

fn zfNav(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc >= 1 and !c.JS_IsUndefined(argv[0])) {
        var len: usize = 0;
        const cs = c.JS_ToCStringLen2(ctx, &len, argv[0], false);
        if (cs != null) {
            defer c.JS_FreeCString(ctx, cs);
            if (len > 0) pushNav(cs[0..len]);
        }
    }
    // JS_UNDEFINED 是 comptime 常量（内部 zeroInit 不许 comptime 用），这里造一个
    return c.JS_NewInt32(ctx, 0);
}

/// T24-J2：prelude 的编译/执行两段耗时（ns）。0 表示这一轮没跑 prelude
extern "kernel32" fn GetEnvironmentVariableW(lpName: [*]const u16, lpBuffer: [*]u16, nSize: u32) u32;
fn qpcNsJ2() i64 {
    const S = struct {
        var freq: i64 = 0;
    };
    if (S.freq == 0) _ = QueryPerformanceFrequency(&S.freq);
    var c0: i64 = 0;
    _ = QueryPerformanceCounter(&c0);
    if (S.freq <= 0) return c0;
    return @intCast(@divTrunc(@as(i128, c0) * 1_000_000_000, @as(i128, S.freq)));
}
pub var shim_compile_ns: i64 = 0;
pub var shim_exec_ns: i64 = 0;

pub fn install(ctx: ?*c.JSContext, doc: ?*anyopaque) bool {
    g_doc = doc;
    const global = c.JS_GetGlobalObject(ctx);
    if (c.JS_IsException(global)) return false;
    defer c.JS_FreeValue(ctx, global);

    if (!defineFn(ctx, global, "__zf_append", &zfAppend)) return false;
    if (!defineFn(ctx, global, "__zf_replace", &zfReplace)) return false;
    if (!defineFn(ctx, global, "__zf_append_child", &zfAppendChild)) return false;
    if (!defineFn(ctx, global, "__zf_setattr", &zfSetAttr)) return false;
    if (!defineFn(ctx, global, "__zf_body", &zfBody)) return false;
    if (!defineFn(ctx, global, "__zf_hit", &zfHit)) return false;
    if (!defineFn(ctx, global, "__zf_child_at", &zfChildAt)) return false;
    if (!defineFn(ctx, global, "__zf_parent", &zfParent)) return false;
    if (!defineFn(ctx, global, "__zf_placement", &zfPlacement)) return false;
    if (!defineFn(ctx, global, "__zf_rect", &zfRect)) return false;
    if (!defineFn(ctx, global, "__zf_scroll", &zfScroll)) return false;
    if (!defineFn(ctx, global, "__zf_computed", &zfComputed)) return false;
    if (!defineFn(ctx, global, "__zf_root", &zfRoot)) return false;
    if (!defineFn(ctx, global, "__zf_tag", &zfTag)) return false;
    if (!defineFn(ctx, global, "__zf_is_text", &zfIsText)) return false;
    if (!defineFn(ctx, global, "__zf_text", &zfText)) return false;
    if (!defineFn(ctx, global, "__zf_attrs", &zfAttrs)) return false;
    if (!defineFn(ctx, global, "__zf_child_count", &zfChildCount)) return false;
    if (!defineFn(ctx, global, "__zf_child_at2", &zfChildAt2)) return false;
    if (!defineFn(ctx, global, "__zf_now", &zfNow)) return false;
    if (!defineFn(ctx, global, "__zf_frame_fetch", &zfFrameFetch)) return false;
    if (!defineFn(ctx, global, "__zf_nav", &zfNav)) return false;
    if (g_url_len > 0) {
        const u = c.JS_NewStringLen(ctx, &g_url_buf, g_url_len);
        if (c.JS_IsException(u)) return false;
        _ = c.JS_SetPropertyStr(ctx, global, "__fun_url", u);
    }

    const old_eval = blk: {
        var wb: [8]u16 = undefined;
        const n = GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("FUN_JS_EVAL_OLD"), &wb, wb.len);
        break :blk n > 0 and wb[0] == '1';
    };
    if (old_eval) {
        const r0 = c.JS_Eval(ctx, Prelude.ptr, Prelude.len, "prelude.js", c.JS_EVAL_TYPE_GLOBAL);
        shim_compile_ns = 0;
        shim_exec_ns = 0;
        if (c.JS_IsException(r0)) {
            c.JS_FreeValue(ctx, r0);
            return false;
        }
        c.JS_FreeValue(ctx, r0);
        return true;
    }
    // T24-J2：分成「编译」和「执行」两段。COMPILE_ONLY 是唯一正确入口——
    // 对已经执行出来的函数对象做 JS_WriteObject 会撞 p->class_id 白名单（quickjs.c:39672-39678）。
    const _tc0 = qpcNsJ2();
    const fnv = c.JS_Eval(
        ctx,
        Prelude.ptr,
        Prelude.len,
        "prelude.js",
        c.JS_EVAL_TYPE_GLOBAL | c.JS_EVAL_FLAG_COMPILE_ONLY,
    );
    const _tc1 = qpcNsJ2();
    shim_compile_ns = @intCast(_tc1 - _tc0);
    if (c.JS_IsException(fnv)) {
        // 编译失败：异常值要放掉，否则每开一页漏一个
        c.JS_FreeValue(ctx, fnv);
        return false;
    }
    // JS_EvalFunction 吃掉 fnv 的引用，不再 Free 它
    const r = c.JS_EvalFunction(ctx, fnv);
    const _te1 = qpcNsJ2();
    shim_exec_ns = @intCast(_te1 - _tc1);
    if (c.JS_IsException(r)) {
        c.JS_FreeValue(ctx, r);
        return false;
    }
    c.JS_FreeValue(ctx, r);
    return true;
}

pub fn lastExceptionText(ctx: ?*c.JSContext, buf: []u8) []const u8 {
    const exc = c.JS_GetException(ctx);
    defer c.JS_FreeValue(ctx, exc);
    var len: usize = 0;
    const s = c.JS_ToCStringLen2(ctx, &len, exc, false);
    if (s == null) return buf[0..0];
    defer c.JS_FreeCString(ctx, s);
    const n = @min(len, buf.len);
    @memcpy(buf[0..n], s[0..n]);
    return buf[0..n];
}
