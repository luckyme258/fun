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
    \\    if (this.__p) __zf_setattr(this.__p, 'style', s);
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
    \\    if (this.__p) n.__p = __zf_append_child(this.__p, n.__serialize());
    \\    return n;
    \\  };
    \\  Node.prototype.removeChild = function(n){
    \\    var i = this.children.indexOf(n);
    \\    if (i >= 0) this.children.splice(i, 1);
    \\    n.parentNode = null;
    \\    return n;
    \\  };
    \\  Node.prototype.setAttribute = function(k, v){
    \\    v = String(v);
    \\    this._attrs[k] = v;
    \\    if (k === 'style') { this._styleStore = {}; }
    \\    if (this.__p) __zf_setattr(this.__p, k, v);
    \\  };
    \\  Node.prototype.getAttribute = function(k){
    \\    return Object.prototype.hasOwnProperty.call(this._attrs, k) ? this._attrs[k] : null;
    \\  };
    \\  Node.prototype.hasAttribute = function(k){
    \\    return Object.prototype.hasOwnProperty.call(this._attrs, k);
    \\  };
    \\  Node.prototype.removeAttribute = function(k){
    \\    delete this._attrs[k];
    \\    if (this.__p) __zf_setattr(this.__p, k, '');
    \\  };
    \\  Node.prototype.addEventListener = function(){};
    \\  Node.prototype.removeEventListener = function(){};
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
    \\          set: function(t, k, v){ t[k] = String(v); self.__flushStyle(); return true; },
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
    \\      if (this.__p) __zf_replace(this.__p, esc(this._text));
    \\    }
    \\  });
    \\  var doc = {
    \\    body: new Node('body', false, ''),
    \\    head: new Node('head', false, ''),
    \\    documentElement: new Node('html', false, ''),
    \\    createElement: function(t){ return new Node(t, false, ''); },
    \\    createTextNode: function(t){ return new Node('#text', true, t); },
    \\    getElementById: function(){ return null; },
    \\    querySelector: function(){ return null; },
    \\    querySelectorAll: function(){ return []; },
    \\    addEventListener: function(){},
    \\    removeEventListener: function(){}
    \\  };
    \\  doc.body.__p = __zf_body();
    \\  g.document = doc;
    \\  g.window = g;
    \\  if (!g.console) g.console = { log: function(){}, warn: function(){}, error: function(){} };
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
