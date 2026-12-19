// JS 世界与 C++ 树之间的第一层桥（T7-E A 级）
//
// 现在的口径很窄，只为一件事服务：让 JS 建出来的节点能真的落进 litehtml 树并出字。
// 所以这一版是「pending 节点 + 序列化成片段 append」的过渡实现：
//
//   JS: document.createElement('div')  ->  Node 对象（纯 JS，未进树，__p = 0）
//   JS: body.appendChild(div)          ->  __zf_append(body.__p, "<div>...</div>")
//                                          C++: zigfly_node_set_html(doc, body, html, 0)
//
// 为什么先这么干：litehtml 的 append_children_from_string 已经在 T7-D 验过，
// 能在不整页重解析的前提下把片段挂上去。先打通「JS -> 树 -> 出字」，再换直连 element 指针。
//
// 下一步（B 级）要换掉的部分：createElement 直接调 zigfly_node_create_element 拿真指针，
// appendChild 直接调 zigfly_node_append，不再序列化字符串。
// 规格见 docs/T7-E-DOM绑定规格.md。

const std = @import("std");
const c = @import("quickjs_c");
const zf = @import("zf_canvas");

// 单文档（A 级只有一个）——B 级要多标签页时这里要换成 handle 表。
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
    \\    this.style = {};
    \\    this.__p = 0;
    \\  }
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
    \\    if (this.__p) __zf_append(this.__p, n.__serialize());
    \\    return n;
    \\  };
    \\  Node.prototype.removeChild = function(n){
    \\    var i = this.children.indexOf(n);
    \\    if (i >= 0) this.children.splice(i, 1);
    \\    n.parentNode = null;
    \\    return n;
    \\  };
    \\  Node.prototype.setAttribute = function(k, v){ this._attrs[k] = String(v); if (this.__p) __zf_replace(this.__p, this.__serialize()); };
    \\  Node.prototype.getAttribute = function(k){ return Object.prototype.hasOwnProperty.call(this._attrs, k) ? this._attrs[k] : null; };
    \\  Node.prototype.removeAttribute = function(k){ delete this._attrs[k]; };
    \\  Node.prototype.addEventListener = function(){};
    \\  Node.prototype.removeEventListener = function(){};
    \\  Object.defineProperty(Node.prototype, 'firstChild', { get: function(){ return this.children.length ? this.children[0] : null; } });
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
    \\      if (this.__p) __zf_replace(this.__p, this.__serialize());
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

fn zfAppend(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 2 or g_doc == null) return c.JS_NewInt32(ctx, 0);
    var p: f64 = 0;
    if (c.JS_ToFloat64(ctx, &p, argv[0]) != 0) return c.JS_NewInt32(ctx, 0);
    var len: usize = 0;
    const s = c.JS_ToCStringLen2(ctx, &len, argv[1], false);
    if (s == null) return c.JS_NewInt32(ctx, 0);
    defer c.JS_FreeCString(ctx, s);
    const rc = zf.zigfly_node_set_html(g_doc, @as(usize, @intFromFloat(p)), s, 0);
    return c.JS_NewInt32(ctx, rc);
}

fn zfReplace(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    if (argc < 2 or g_doc == null) return c.JS_NewInt32(ctx, 0);
    var p: f64 = 0;
    if (c.JS_ToFloat64(ctx, &p, argv[0]) != 0) return c.JS_NewInt32(ctx, 0);
    var len: usize = 0;
    const s = c.JS_ToCStringLen2(ctx, &len, argv[1], false);
    if (s == null) return c.JS_NewInt32(ctx, 0);
    defer c.JS_FreeCString(ctx, s);
    const rc = zf.zigfly_node_set_html(g_doc, @as(usize, @intFromFloat(p)), s, 1);
    return c.JS_NewInt32(ctx, rc);
}

// 全局常量：body 的句柄（A 级只需要这一个挂点）
fn zfBody(ctx: ?*c.JSContext, this_val: c.JSValue, argc: c_int, argv: [*c]c.JSValue) callconv(.c) c.JSValue {
    _ = this_val;
    _ = argc;
    _ = argv;
    if (g_doc == null) return c.JS_NewFloat64(ctx, 0);
    const root = zf.zigfly_doc_root(g_doc);
    const body = zf.zigfly_node_find(g_doc, root, "body", 0);
    // 指针必须走 float64：x64 上的地址装不进 int32（这一刀踩过一次 panic）
    return c.JS_NewFloat64(ctx, @floatFromInt(body));
}

fn defineFn(ctx: ?*c.JSContext, global: c.JSValue, name: [*c]const u8, f: *const c.JSCFunction) bool {
    const v = c.JS_NewCFunction(ctx, f, name, 2);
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
