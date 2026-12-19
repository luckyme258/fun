// JS 世界与 C++ 树之间的桥（T7-E A/B 级）
//
// 两条路，代价完全不同，别混：
//   - 结构变化（appendChild / textContent 整体替换）：序列化成 HTML 片段，走
//     zigfly_node_append_child_html / zigfly_node_set_html，内部 gumbo 解析 + rebuild_render_tree，
//     一次约 6ms 固定税。litehtml 的 rebuild_render_tree 是 private，公开路径只有这一条。
//   - 属性/样式变化（setAttribute / style / className / classList）：直连 zigfly_node_set_attr，
//     不解析 HTML、不重建渲染树，只作废布局缓存。
//
// appendChild 会返回新节点的真指针（追加后取父节点最后一个子元素），
// 所以挂上去之后再改样式是直连的，不必整段重写。
//
// 已知边界（B 级不处理）：只有被 append 的那一个节点拿到指针，它的后代暂时是 0，
// 后代的样式改动落不下去。要么后面补 __zf_find_child，要么等 create_element 进 ABI。

const std = @import("std");
const c = @import("quickjs_c");
const zf = @import("zf_canvas");

var g_doc: ?*anyopaque = null;

pub const Prelude =
    \\(function(){
    \\  var g = globalThis;
    \\  if (!g.__logs) g.__logs = [];
    \\  if (!g.__byPtr) g.__byPtr = {};   // element* -> JS 节点，命中测试反查用
    \\  // 维护性计数（只增不减，探针读它出证据）
    \\  if (!g.__stats) g.__stats = { replace: 0, replaced: 0, maxNodes: 0, maxTag: '', syncUp: 0 };
    \\  function esc(s){
    \\    return String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');
    \\  }
    \\  function Node(tag, isText, text){
    \\    this.nodeType = isText ? 3 : 1;
    \\    this.tagName = isText ? '#text' : String(tag).toUpperCase();
    \\    this.children = [];
    \\    this.parentNode = null;
    \\    this._text = isText ? String(text) : '';
    \\    this._attrs = {};
    \\    this._styleStore = {};
    \\    this._styleProxy = null;
    \\    this.__p = 0;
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
    \\  Node.prototype.__serialize = function(){
    \\    if (this.nodeType === 3) return esc(this._text);
    \\    var name = this.tagName.toLowerCase();
    \\    var s = '<' + name;
    \\    for (var k in this._attrs) s += ' ' + k + '="' + esc(this._attrs[k]) + '"';
    \\    s += '>';
    \\    if (this._text) s += esc(this._text);
    \\    for (var i = 0; i < this.children.length; i++) s += this.children[i].__serialize();
    \\    return s + '</' + name + '>';
    \\  };
    \\  Node.prototype.appendChild = function(n){
    \\    if (n.parentNode) n.parentNode.removeChild(n);
    \\    n.parentNode = this;
    \\    this.children.push(n);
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
    \\  Node.prototype.removeChild = function(n){
    \\    var i = this.children.indexOf(n);
    \\    if (i >= 0) this.children.splice(i, 1);
    \\    n.parentNode = null;
    \\    this.__syncUp();
    \\    return n;
    \\  };
    \\  Node.prototype.insertBefore = function(n, ref){
    \\    if (!ref) return this.appendChild(n);
    \\    var i = this.children.indexOf(ref);
    \\    if (i < 0) return this.appendChild(n);
    \\    if (n.parentNode) n.parentNode.removeChild(n);
    \\    n.parentNode = this;
    \\    this.children.splice(i, 0, n);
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
    \\      if (ch.nodeType !== 1) continue;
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
    \\    v = String(v);
    \\    this._attrs[k] = v;
    \\    if (k === 'style') { this._styleStore = {}; }
    \\    if (this.__p) __zf_setattr(this.__p, k, v); else this.__syncUp();
    \\  };
    \\  Node.prototype.getAttribute = function(k){
    \\    return Object.prototype.hasOwnProperty.call(this._attrs, k) ? this._attrs[k] : null;
    \\  };
    \\  Node.prototype.hasAttribute = function(k){
    \\    return Object.prototype.hasOwnProperty.call(this._attrs, k);
    \\  };
    \\  Node.prototype.removeAttribute = function(k){
    \\    delete this._attrs[k];
    \\    if (this.__p) __zf_setattr(this.__p, k, ''); else this.__syncUp();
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
    \\  function FunEvent(type, init){
    \\    init = init || {};
    \\    this.type = String(type);
    \\    this.bubbles = init.bubbles !== false;
    \\    this.cancelable = init.cancelable !== false;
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
    \\  g.Event = FunEvent;
    \\  g.MouseEvent = FunEvent;
    \\  g.UIEvent = FunEvent;
    \\  g.CustomEvent = FunEvent;
    \\  function fireAll(target, ev, capture){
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
    \\      n = n.parentNode || (n === doc.body ? doc : null);
    \\    }
    \\    if (path.length === 0 || path[path.length - 1] !== doc) path.push(doc);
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
    \\  Object.defineProperty(Node.prototype, 'firstChild', {
    \\    get: function(){ return this.children.length ? this.children[0] : null; }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'childNodes', {
    \\    get: function(){ return this.children; }
    \\  });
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
    \\      if (!this._styleProxy) {
    \\        var self = this;
    \\        if (!this._styleStore) this._styleStore = {};
    \\        this._styleProxy = new Proxy(this._styleStore, {
    \\          set: function(t, k, v){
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
    \\          get: function(t, k){ return t[k]; }
    \\        });
    \\      }
    \\      return this._styleProxy;
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'classList', {
    \\    get: function(){
    \\      var self = this;
    \\      function cur(){
    \\        var s = self._attrs['class'] || '';
    \\        return s.split(/\s+/).filter(function(x){ return x.length > 0; });
    \\      }
    \\      return {
    \\        add: function(){
    \\          var list = cur();
    \\          for (var i = 0; i < arguments.length; i++) {
    \\            if (list.indexOf(arguments[i]) < 0) list.push(arguments[i]);
    \\          }
    \\          self.setAttribute('class', list.join(' '));
    \\        },
    \\        remove: function(){
    \\          var list = cur();
    \\          for (var i = 0; i < arguments.length; i++) {
    \\            var at = list.indexOf(arguments[i]);
    \\            if (at >= 0) list.splice(at, 1);
    \\          }
    \\          self.setAttribute('class', list.join(' '));
    \\        },
    \\        contains: function(x){ return cur().indexOf(x) >= 0; },
    \\        toggle: function(x){
    \\          if (cur().indexOf(x) >= 0) { this.remove(x); return false; }
    \\          this.add(x); return true;
    \\        }
    \\      };
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'textContent', {
    \\    get: function(){
    \\      if (this.nodeType === 3) return this._text;
    \\      var s = this._text;
    \\      for (var i = 0; i < this.children.length; i++) s += this.children[i].textContent;
    \\      return s;
    \\    },
    \\    set: function(v){
    \\      this.children = [];
    \\      this._text = String(v);
    \\      this.__syncUp();
    \\    }
    \\  });
    \\  // React 更新文本走的是 textInstance.nodeValue = newText（不是 textContent），
    \\  // 所以这一条是「点一下数字变一下」的必经之路。litehtml 侧没有按文本节点改字
    \\  // 的 ABI，只能把父节点的内容整体重写一次。
    \\  Object.defineProperty(Node.prototype, 'nodeValue', {
    \\    get: function(){ return this.nodeType === 3 ? this._text : null; },
    \\    set: function(v){
    \\      if (this.nodeType !== 3) return;
    \\      this._text = String(v);
    \\      var p = this.parentNode;
    \\      if (p) p.__syncUp();
    \\    }
    \\  });
    \\  Object.defineProperty(Node.prototype, 'data', {
    \\    get: function(){ return this.nodeType === 3 ? this._text : null; },
    \\    set: function(v){
    \\      if (this.nodeType !== 3) return;
    \\      this._text = String(v);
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
    \\    function wrapRec(o, tag){
    \\      return new Proxy(o, {
    \\        get: function(t, k, r){
    \\          // 必须把 receiver 传进去：直接写 t[k] 会让 getter 里的 this 变成裸对象，
    \\          // 少数用例（textContent 之类）的行为会跟着变（实测通过数 36 -> 29）。
    \\          var v = Reflect.get(t, k, r);
    \\          if (v === undefined && typeof k === 'string' && !(k in t)) {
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
    \\  var doc = {
    \\    body: new Node('body', false, ''),
    \\    head: new Node('head', false, ''),
    \\    documentElement: new Node('html', false, ''),
    \\    createElement: function(t){ return new Node(t, false, ''); },
    \\    createTextNode: function(t){ return new Node('#text', true, t); },
    \\    getElementById: function(){ return null; },
    \\    querySelector: function(){ return null; },
    \\    querySelectorAll: function(){ return []; },
    \\    addEventListener: function(){ return Node.prototype.addEventListener.apply(doc, arguments); },
    \\    removeEventListener: function(){ return Node.prototype.removeEventListener.apply(doc, arguments); },
    \\    dispatchEvent: function(ev){ return dispatchTo(doc, ev); }
    \\  };
    \\  doc.body.__p = __zf_body();
    \\  // React 的事件委托会顺着 ownerDocument 去找 document（listenToAllSupportedEvents 里
    \\  // `var b = 9 === a.nodeType ? a : a.ownerDocument;`），节点没这个属性就直接炸。
    \\  Object.defineProperty(Node.prototype, 'ownerDocument', {
    \\    get: function(){ return doc; }
    \\  });
    \\  doc.nodeType = 9;
    \\  doc.nodeName = '#document';
    \\  doc.tagName = '#document';
    \\  doc.ownerDocument = null;
    \\  g.document = doc;
    \\  // 浏览器里 DOM 接口都是全局构造器，库到处拿它们做 instanceof（React 的
    \\  // getActiveElementDeep 就会写 `b instanceof a.HTMLIFrameElement`）。
    \\  // 我们没有真接口，就把元素类的构造器直接指向 Node，让 instanceof 成立；
    \\  // HTMLIFrameElement 必须是另一个空函数——否则那个 for 循环永远退不出去。
    \\  g.Node = Node;
    \\  g.Element = Node;
    \\  g.HTMLElement = Node;
    \\  g.HTMLDivElement = Node;
    \\  g.HTMLSpanElement = Node;
    \\  g.HTMLAnchorElement = Node;
    \\  g.HTMLImageElement = Node;
    \\  g.HTMLButtonElement = Node;
    \\  g.HTMLInputElement = Node;
    \\  g.HTMLTextAreaElement = Node;
    \\  g.HTMLSelectElement = Node;
    \\  g.HTMLOptionElement = Node;
    \\  g.HTMLUListElement = Node;
    \\  g.HTMLLIElement = Node;
    \\  g.HTMLParagraphElement = Node;
    \\  g.HTMLHeadElement = Node;
    \\  g.HTMLBodyElement = Node;
    \\  g.SVGElement = Node;
    \\  g.HTMLIFrameElement = function HTMLIFrameElement(){};
    \\  g.HTMLDocument = function HTMLDocument(){};
    \\  g.Document = g.HTMLDocument;
    \\  g.Text = function Text(){};
    \\  doc.activeElement = doc.body;
    \\  if (doc.body.__p) g.__byPtr[doc.body.__p] = doc.body;
    \\  // document 也套一层（原型已在上面对 doc 的创建之前换好了）
    \\  if (g.__wpt) g.document = doc = g.__wrapRec(doc, 'document');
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
    \\  g.window = g;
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
    \\  if (!g.requestAnimationFrame) g.requestAnimationFrame = function(fn){ Promise.resolve().then(function(){ fn(0); }); return 1; };
    \\  if (!g.cancelAnimationFrame) g.cancelAnimationFrame = function(){};
    \\  if (!g.navigator) g.navigator = { userAgent: 'fun/0.1', language: 'zh-CN', platform: 'Win32' };
    \\  if (!g.location) g.location = { href: 'about:blank', protocol: 'about:', host: '', hostname: '', pathname: 'blank', search: '', hash: '' };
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
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewInt32(ctx, 0);
    const s = argStr(ctx, argv[1]) orelse return c.JS_NewInt32(ctx, 0);
    defer c.JS_FreeCString(ctx, s);
    const rc = zf.zigfly_node_set_html(g_doc, p, s, 0);
    return c.JS_NewInt32(ctx, rc);
}

fn zfReplace(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 2 or g_doc == null) return c.JS_NewInt32(ctx, 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewInt32(ctx, 0);
    const s = argStr(ctx, argv[1]) orelse return c.JS_NewInt32(ctx, 0);
    defer c.JS_FreeCString(ctx, s);
    const rc = zf.zigfly_node_set_html(g_doc, p, s, 1);
    return c.JS_NewInt32(ctx, rc);
}

// 追加并返回新节点指针（float64：x64 地址装不进 int32）
fn zfAppendChild(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 2 or g_doc == null) return c.JS_NewFloat64(ctx, 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewFloat64(ctx, 0);
    const s = argStr(ctx, argv[1]) orelse return c.JS_NewFloat64(ctx, 0);
    defer c.JS_FreeCString(ctx, s);
    const child = zf.zigfly_node_append_child_html(g_doc, p, s);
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
    const rc = zf.zigfly_node_set_attr(g_doc, p, name, value);
    return c.JS_NewInt32(ctx, rc);
}

// 全局常量：body 的句柄（A/B 级只需要这一个挂点）
fn zfBody(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    _ = argc;
    _ = argv;
    if (g_doc == null) return c.JS_NewFloat64(ctx, 0);
    const root = zf.zigfly_doc_root(g_doc);
    const body = zf.zigfly_node_find(g_doc, root, "body", 0);
    return c.JS_NewFloat64(ctx, @floatFromInt(body));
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
    const hit = zf.zigfly_doc_hit_test(g_doc, @intFromFloat(x), @intFromFloat(y));
    return c.JS_NewFloat64(ctx, @floatFromInt(hit));
}

// 第 index 个元素子节点（跳过文本段）。rewrite 之后重新贴指针用。
fn zfChildAt(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 2 or g_doc == null) return c.JS_NewFloat64(ctx, 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewFloat64(ctx, 0);
    var idx: i32 = 0;
    if (c.JS_ToInt32(ctx, &idx, argv[1]) != 0) return c.JS_NewFloat64(ctx, 0);
    const child = zf.zigfly_node_element_child_at(g_doc, p, idx);
    return c.JS_NewFloat64(ctx, @floatFromInt(child));
}

// 父节点句柄：命中点落在文本段或没登记的节点上时，JS 侧靠它往上找。
fn zfParent(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 1 or g_doc == null) return c.JS_NewFloat64(ctx, 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewFloat64(ctx, 0);
    const par = zf.zigfly_node_parent(g_doc, p);
    return c.JS_NewFloat64(ctx, @floatFromInt(par));
}

// 节点矩形（文档坐标）：探针要按真实坐标点下去，不能靠猜。
// 返回 "x,y,w,h"；不可见返回 ""。
fn zfPlacement(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 1 or g_doc == null) return c.JS_NewStringLen(ctx, "", 0);
    const p = argPtr(ctx, argv[0]) orelse return c.JS_NewStringLen(ctx, "", 0);
    var box: [4]i32 = .{ 0, 0, 0, 0 };
    if (zf.zigfly_node_placement(g_doc, p, @ptrCast(&box[0])) == 0) return c.JS_NewStringLen(ctx, "", 0);
    var buf: [64]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{d},{d},{d},{d}", .{ box[0], box[1], box[2], box[3] }) catch
        return c.JS_NewStringLen(ctx, "", 0);
    return c.JS_NewStringLen(ctx, s.ptr, @intCast(s.len));
}

// 微秒级时钟：探针要量「派发本身」的耗时，不能把 JS 解析也算进去。
extern fn QueryPerformanceCounter(out: *i64) c_int;
extern fn QueryPerformanceFrequency(out: *i64) c_int;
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

/// 把原生函数和 DOM 预置脚本装进 context。doc 必须是已经建好的 litehtml 文档。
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
    if (!defineFn(ctx, global, "__zf_now", &zfNow)) return false;

    const r = c.JS_Eval(ctx, Prelude.ptr, Prelude.len, "prelude.js", c.JS_EVAL_TYPE_GLOBAL);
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
