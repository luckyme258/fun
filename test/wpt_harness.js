// SPDX-FileCopyrightText: 2026 luckyme258
// SPDX-License-Identifier: GPL-3.0-or-later

// fun 的 WPT harness 子集（T7-E C4）
//
// WPT 官方 testharness.js 有四千多行、依赖大量浏览器 API，直接跑只会测试 harness 自己。
// 这里只实现「跑断言、记结果」必需的那一层，语义尽量贴 WPT：
//   test / async_test / promise_test / setup / add_completion_callback / done
//   assert_true / assert_false / assert_equals / assert_not_equals / assert_array_equals
//   assert_throws_js / assert_throws_dom / assert_throws_exactly / assert_unreached / assert_in_array
//
// 结果写进 globalThis.__results = [{ name, status, msg }]，runner 读它汇总。
// 所有断言失败都抛 AssertionError；被 try/catch 漏掉的异常由 runner 记为文件级错误。

(function (g) {
  var results = (g.__results = []);

  function rec(name, status, msg) {
    results.push({ name: String(name), status: status, msg: msg ? String(msg) : '' });
  }
  g.__rec = rec;

  function AssertionError(msg) {
    this.name = 'AssertionError';
    this.message = msg;
    this.stack = (new Error(msg)).stack;
  }
  AssertionError.prototype = Object.create(Error.prototype);
  AssertionError.prototype.constructor = AssertionError;
  g.AssertionError = AssertionError;

  function fail(msg) { throw new AssertionError(msg); }

  // FUN_WPT_STACK=1 时把异常栈拼进失败消息：WPT 的失败消息只有 e.message，
  // `cannot read property 'id' of undefined` 这种根本看不出是哪一行，栈才定位得到。
  // 开关由 runner 在装载 harness 前写进 globalThis.__envStack（默认不存在 = 关）。
  function __errText(e) {
    var head = (e && e.name) + ': ' + (e && e.message);
    if (g.__envStack && e && e.stack) head += '\n' + String(e.stack);
    return head;
  }


  // WPT 的「可选项」断言：条件不成立时整个用例记为 SKIP，不算通过也不算失败。
  // 真实 testharness 也是这个语义；不区分的话，没实现的 optional 特性会被算成失败，
  // 通过率就没法看了（touch 事件那几条就是这种情况）。
  function SkipError(msg) { this.name = 'SkipError'; this.message = msg || ''; }
  SkipError.prototype = Object.create(Error.prototype);
  SkipError.prototype.constructor = SkipError;
  g.assert_implements_optional = function (cond, msg) {
    if (!cond) throw new SkipError('optional not implemented: ' + (msg || ''));
  };
  g.assert_optional = g.assert_implements_optional;

  // /common/rendering-utils.js 提供的辅助。本机 WPT 是稀疏检出，没有这个文件，
  // 用例里却直接引用 waitForAtLeastOneFrame —— 在这里给等价实现（等两帧 rAF）。
  // 每帧末尾结一下焦点修复：真浏览器在渲染更新时做这件事，用例断言的正是「两帧后」。
  function frameFixup() {
    try {
      if (typeof g.__focusFixup === 'function' && g.document) g.__focusFixup(g.document);
    } catch (e) {}
  }
  g.waitForAtLeastOneFrame = function () {
    return new Promise(function (res) {
      g.requestAnimationFrame(function () {
        g.requestAnimationFrame(function () { frameFixup(); res(); });
      });
    });
  };
  g.waitForAnimationFrames = function (n) {
    var left = n || 2;
    return new Promise(function (res) {
      var tick = function () {
        left--;
        frameFixup();
        if (left <= 0) { res(); return; }
        g.requestAnimationFrame(tick);
      };
      g.requestAnimationFrame(tick);
    });
  };

  function show(v) {
    if (typeof v === 'string') return '"' + v + '"';
    if (v === null) return 'null';
    if (v === undefined) return 'undefined';
    if (typeof v === 'object') {
      try { return JSON.stringify(v); } catch (e) { return String(v); }
    }
    return String(v);
  }

  // testharness 的 format_value：断言消息里格式化值（option-text-spaces 直接调它）
  g.format_value = function (v) { return show(v); };
  // ---- 断言 ----
  g.assert_true = function (v, msg) { if (!v) fail((msg || 'assert_true') + ': got ' + show(v)); };
  g.assert_false = function (v, msg) { if (v) fail((msg || 'assert_false') + ': got ' + show(v)); };
  g.assert_equals = function (actual, expected, msg) {
    if (actual !== expected) fail((msg || 'assert_equals') + ': expected ' + show(expected) + ' got ' + show(actual));
  };
  g.assert_not_equals = function (actual, expected, msg) {
    if (actual === expected) fail((msg || 'assert_not_equals') + ': both ' + show(actual));
  };
  // WPT 的 assert_class_string：比的是 Object.prototype.toString 里的类名，
  // 所以被测对象必须自己挂 Symbol.toStringTag（ValidityState 就是这样）。
  g.assert_class_string = function (obj, expected, msg) {
    var s = String(Object.prototype.toString.call(obj));
    var actual = s.replace(/^\[object\s/, '').replace(/\]$/, '');
    if (actual !== expected) fail((msg || 'assert_class_string') + ': expected "' + expected + '" got "' + actual + '"');
  };

  // DataTransfer 的最小壳：夹具只用 items.add(file) 和 files 两件事
  if (typeof g.DataTransfer === 'undefined') {
    g.DataTransfer = function DataTransfer() {
      var files = [];
      this.files = files;
      this.items = { add: function (f) { files.push(f); } };
    };
  }

  g.assert_array_equals = function (actual, expected, msg) {
    var a = actual && actual.length, b = expected && expected.length;
    if (a !== b) fail((msg || 'assert_array_equals') + ': length ' + a + ' vs ' + b);
    for (var i = 0; i < a; i++) {
      if (actual[i] !== expected[i]) fail((msg || 'assert_array_equals') + ': [' + i + '] ' + show(actual[i]) + ' vs ' + show(expected[i]));
    }
  };
  g.assert_object_equals = function (actual, expected, msg) {
    var ka = Object.keys(actual || {}), kb = Object.keys(expected || {});
    if (ka.length !== kb.length) fail((msg || 'assert_object_equals') + ': key count ' + ka.length + ' vs ' + kb.length);
    for (var i = 0; i < ka.length; i++) {
      if (actual[ka[i]] !== expected[ka[i]]) fail((msg || 'assert_object_equals') + ': ' + ka[i]);
    }
  };
  g.assert_unreached = function (msg) { fail((msg || 'assert_unreached') + ': should not be reached'); };
  g.assert_in_array = function (v, arr, msg) {
    if (arr.indexOf(v) < 0) fail((msg || 'assert_in_array') + ': ' + show(v) + ' not in array');
  };

  // assert_throws_js(TypeError, fn)
  g.assert_throws_js = function (ctor, fn, msg) {
    try {
      fn();
    } catch (e) {
      if (ctor && e instanceof ctor) return;
      fail((msg || 'assert_throws_js') + ': threw ' + (e && e.name) + ' (' + (e && e.message) + '), expected ' + (ctor && ctor.name));
    }
    fail((msg || 'assert_throws_js') + ': did not throw, expected ' + (ctor && ctor.name));
  };

  // assert_throws_dom("HIERARCHY_REQUEST_ERR", fn) 或 assert_throws_dom(3, fn)
  var DOM_CODES = {
    INDEX_SIZE_ERR: 1, DOMSTRING_SIZE_ERR: 2, HIERARCHY_REQUEST_ERR: 3, WRONG_DOCUMENT_ERR: 4,
    INVALID_CHARACTER_ERR: 5, NO_DATA_ALLOWED_ERR: 6, NO_MODIFICATION_ALLOWED_ERR: 7,
    NOT_FOUND_ERR: 8, NOT_SUPPORTED_ERR: 9, INUSE_ATTRIBUTE_ERR: 10, INVALID_STATE_ERR: 11,
    SYNTAX_ERR: 12, INVALID_MODIFICATION_ERR: 13, NAMESPACE_ERR: 14, INVALID_ACCESS_ERR: 15,
    VALIDATION_ERR: 16, TYPE_MISMATCH_ERR: 17, SECURITY_ERR: 18, NETWORK_ERR: 19,
    ABORT_ERR: 20, URL_MISMATCH_ERR: 21, QUOTA_EXCEEDED_ERR: 22, TIMEOUT_ERR: 23,
    INVALID_NODE_TYPE_ERR: 24, DATA_CLONE_ERR: 25
  };
  // DOMException 的 name 有两种写法：规范名（NotFoundError）和旧式常量（NOT_FOUND_ERR）。
  // WPT 两种都在用，assert_throws_dom 必须都认——真实 testharness 里也有这张转换表。
  var DOM_CODES = {
    INDEX_SIZE_ERR: 1, DOMSTRING_SIZE_ERR: 2, HIERARCHY_REQUEST_ERR: 3, WRONG_DOCUMENT_ERR: 4,
    INVALID_CHARACTER_ERR: 5, NO_DATA_ALLOWED_ERR: 6, NO_MODIFICATION_ALLOWED_ERR: 7,
    NOT_FOUND_ERR: 8, NOT_SUPPORTED_ERR: 9, INUSE_ATTRIBUTE_ERR: 10, INVALID_STATE_ERR: 11,
    SYNTAX_ERR: 12, INVALID_MODIFICATION_ERR: 13, NAMESPACE_ERR: 14, INVALID_ACCESS_ERR: 15,
    VALIDATION_ERR: 16, TYPE_MISMATCH_ERR: 17, SECURITY_ERR: 18, NETWORK_ERR: 19,
    ABORT_ERR: 20, URL_MISMATCH_ERR: 21, QUOTA_EXCEEDED_ERR: 22, TIMEOUT_ERR: 23,
    INVALID_NODE_TYPE_ERR: 24, DATA_CLONE_ERR: 25
  };
  var CANONICAL = {
    HIERARCHY_REQUEST_ERR: 'HierarchyRequestError', NOT_FOUND_ERR: 'NotFoundError',
    INDEX_SIZE_ERR: 'IndexSizeError', WRONG_DOCUMENT_ERR: 'WrongDocumentError',
    INVALID_CHARACTER_ERR: 'InvalidCharacterError', NO_MODIFICATION_ALLOWED_ERR: 'NoModificationAllowedError',
    NOT_SUPPORTED_ERR: 'NotSupportedError', INUSE_ATTRIBUTE_ERR: 'InUseAttributeError',
    INVALID_STATE_ERR: 'InvalidStateError', SYNTAX_ERR: 'SyntaxError',
    INVALID_MODIFICATION_ERR: 'InvalidModificationError', NAMESPACE_ERR: 'NamespaceError',
    INVALID_ACCESS_ERR: 'InvalidAccessError', TYPE_MISMATCH_ERR: 'TypeMismatchError',
    SECURITY_ERR: 'SecurityError', NETWORK_ERR: 'NetworkError', ABORT_ERR: 'AbortError',
    URL_MISMATCH_ERR: 'URLMismatchError', QUOTA_EXCEEDED_ERR: 'QuotaExceededError',
    TIMEOUT_ERR: 'TimeoutError', INVALID_NODE_TYPE_ERR: 'InvalidNodeTypeError',
    DATA_CLONE_ERR: 'DataCloneError', DOMSTRING_SIZE_ERR: 'DOMStringSizeError',
    VALIDATION_ERR: 'ValidationError'
  };
  // 真实 testharness 有两种签名：assert_throws_dom(type, fn[, msg]) 和
  // assert_throws_dom(type, ctor, fn[, msg])。WPT 里大量用后者，第二参就是 window.DOMException。
  // 只按前者解析会把构造函数当回调调用，报出来的消息还会变成 "function() {…}"（把 fn 当 msg 拼了）。
  g.assert_throws_dom = function (name, a, b, c) {
    var fn = a, msg = b;
    if (typeof b === 'function') { fn = b; msg = c; }   // (type, ctor, fn[, msg])：ctor 不做身份校验
    var wantName = typeof name === 'string' ? (CANONICAL[name] || name) : null;
    var wantCode = typeof name === 'number' ? name : DOM_CODES[name];
    try {
      fn();
    } catch (e) {
      var gotName = e && e.name;
      var gotCode = e && e.code;
      // 名字对得上（规范名或旧式常量），或 code 对得上，都算过
      if (wantName !== null && (gotName === wantName || CANONICAL[gotName] === wantName)) return;
      if (wantCode !== undefined && gotCode === wantCode) return;
      fail((msg || 'assert_throws_dom') + ': threw ' + gotName + '/' + gotCode + ', expected ' + (wantName || name));
    }
    fail((msg || 'assert_throws_dom') + ': did not throw, expected ' + (wantName || name));
  };

  g.assert_throws_exactly = function (expected, fn, msg) {
    try {
      fn();
    } catch (e) {
      if (e === expected) return;
      fail((msg || 'assert_throws_exactly') + ': threw ' + show(e) + ', expected ' + show(expected));
    }
    fail((msg || 'assert_throws_exactly') + ': did not throw');
  };

  g.assert_readonly = function (obj, prop, msg) {
    try {
      obj[prop] = obj[prop];
    } catch (e) {
      return;
    }
    fail((msg || 'assert_readonly') + ': ' + prop + ' is writable');
  };

  // ---- 测试注册 ----
  // 所有活着的 t：跑测器收尾时把没结束的记成 timeout（见 g.__finalize）
  var __liveTests = [];

  g.setup = function (func_or_props, maybe_props) {
    // 真 testharness 的语义：setup() 会**同步**执行传进来的函数
    // （Tests.prototype.setup 里就是直接 func()）。
    // 早先这里只读 explicit_done、把函数丢掉，导致 Element-getElementsByTagNameNS 这类
    // 「先 setup 造树、再在顶层调测试函数」的页面全部拿到 undefined。
    var func = null;
    var props = null;
    if (arguments.length === 2) {
      func = func_or_props;
      props = maybe_props;
    } else if (typeof func_or_props === 'function') {
      func = func_or_props;
    } else {
      props = func_or_props;
    }
    if (props && props.explicit_done) g.__explicit_done = true;
    if (func) func();
  };

  // ---- t 对象 ----
  // WPT 的用例回调都会收到一个 t，清理、异步步进、超时都挂在它上面。
  // 早先 promise_test 是 fn.call(g)、压根没传 t，于是 t.add_cleanup / t.step_func_done
  // 全炸成 "cannot read property 'add_cleanup' of undefined"（实测 98 + 32 + 8 条断言）。
  // 这里按 testharness 的语义补齐：add_cleanup / step_func_done / unreached_func /
  // set_timeout / force_timeout，并在结束前统一跑 cleanup。
  function makeT(name) {
    var finished = false;
    var cleanups = [];

    function runCleanups() {
      while (cleanups.length) {
        try { cleanups.shift().call(t); } catch (e) {}
      }
    }
    function finish(status, msg) {
      if (finished) return;
      finished = true;
      t.__done = true;
      runCleanups();
      // assert_implements_optional 抛的 SkipError 不记 FAIL，记 SKIP（不计入通过率）
      if (status === 'FAIL' && typeof msg === 'string' && msg.indexOf('SkipError:') === 0) {
        status = 'SKIP';
        msg = '';
      }
      rec(name, status, msg);
    }

    var t = {
      name: name,
      step: function (fn, thisObj) {
        if (finished) return;
        try {
          fn.call(thisObj === undefined ? t : thisObj);
        } catch (e) {
          finish('FAIL', (e && e.name) + ': ' + (e && e.message));
        }
      },
      step_func: function (fn) { return function () { t.step(fn, this); }; },
      step_func_done: function (fn) {
        return function () {
          t.step(function () { if (fn) fn.apply(this, arguments); t.done(); }, this);
        };
      },
      unreached_func: function (msg) {
        return function () { t.step(function () { fail(msg || 'unreached'); }); };
      },
      add_cleanup: function (fn) { if (!finished) cleanups.push(fn); },
      step_timeout: function (fn) {
        Promise.resolve().then(function () { t.step(fn); });
        return 1;
      },
      set_timeout: function () { return 1; },
      done: function () { finish('PASS'); },
      force_timeout: function () { finish('FAIL', 'Timeout'); },
      fail: function (msg) { finish('FAIL', msg); }
    };
    __liveTests.push(t);
    return t;
  }

  // ---- 串行执行队列（2026-12-21 修口径）----
  // 真 WPT 是「按声明顺序，一条跑完再跑下一条」，每条结束时跑 cleanup。
  // 早先我们是 promise_test 声明时立刻并发启动，于是前一条的焦点/选区/挂载状态
  // 会串到下一条的断言里（focus-preserve 就是这么被冤枉的：B 提前抛错污染 A 的 activeElement）。
  var __queue = [];
  g.__ptAllDone = false;

  // 同步 test() 必须**声明即执行**：WPT 里大量用例是「setup 里先跑一条 test() 建好 Range/节点，
  // 紧接着在声明处就用它」（MutationObserver-* 的 r70 / n70.firstChild 就是），
  // 塞进队列会让他们在声明时读到 null（实测四个文件 −19）。
  g.test = function (fn, name) {
    var t = makeT(name);
    try {
      fn.call(t, t);
    } catch (e) {
      t.fail(__errText(e));
      return;
    }
    t.done();
  };

  // 内部：把队列里的一条真正跑掉（供 __runQueued 调用）
  function __runOne(e) {
    var t = e.t;
    if (t.__done) return null;
    var p;
    try {
      p = e.fn.call(t, t);
    } catch (err) {
      t.fail(__errText(err));
      return null;
    }
    if (!e.isPromise) { t.done(); return null; }
    if (!p || typeof p.then !== 'function') {
      t.fail('promise_test: did not return a promise');
      return null;
    }
    return p.then(
      function () { t.done(); },
      function (err) { t.fail(__errText(err)); }
    );
  }

  // 逐条串行：每条的 promise 结算后（cleanup 已跑）再进下一条。
  g.__runQueued = function () {
    var i = 0;
    function next() {
      while (i < __queue.length) {
        var r = __runOne(__queue[i++]);
        if (r) return r.then(next, next);
      }
      g.__ptAllDone = true;
      return null;
    }
    return next();
  };

  g.async_test = function (fnOrName, maybeName) {
    var name = typeof fnOrName === 'string' ? fnOrName : maybeName;
    var t = makeT(name);
    if (typeof fnOrName === 'function') {
      // 必须把 t 传进去：WPT 的 async_test 回调签名是 function(t){ … t.step_func_done() … }，
      // 早先直接 t.step(fn) 会让回调拿到 undefined，报 "cannot read property 'step_func_done' of undefined"。
      t.step(function () { return fnOrName.call(t, t); });
    }
    return t;
  };

  g.promise_test = function (fn, name) {
    var t = makeT(name);
    __queue.push({ t: t, fn: fn, isPromise: true });
    return t;
  };

  // WPT testharness 的 on_event / off_event：注册（并在用例结束时回收）一个事件监听器。
  // 官方实现返回监听器本身，夹具只关心「注册上、事件到了能置旗标」。
  // 表单校验那批（html/semantics/forms/constraints 的 support/validator.js）每一条都靠它验 invalid 事件，
  // 缺了会整批 ReferenceError: on_event is not defined —— 而这跟被测语义无关，属于 harness 缺口。
  g.on_event = function (target, type, func, useCapture) {
    target.addEventListener(type, func, !!useCapture);
    return func;
  };
  g.off_event = function (target, type, func, useCapture) {
    target.removeEventListener(type, func, !!useCapture);
    return func;
  };

  g.add_completion_callback = function () {};
  g.done = function () {};
  // 跑测器在脚本跑完后调用：把还没结束的 async_test 显式记成 FAIL。
  // 不能静默丢弃——否则「等 iframe.onload 才 step_func_done」的用例会整条从分母里消失，
  // 汇总看着变好，实际是口径缩水（Document-createElement-namespace 51 → 11 就是这么来的）。
  g.__finalize = function () {
    // 文档树成型后把带 id 的元素挂到全局（window.new_parent 这类写法要用）
    if (typeof __namedRescan === 'function') { try { __namedRescan(); } catch (e) {} }
    for (var i = 0; i < __liveTests.length; i++) {
      var t = __liveTests[i];
      if (!t.__done) t.fail('timeout: async test never completed');
    }
  };
  g.step_timeout = function (fn) { Promise.resolve().then(fn); return 1; };
})(this);
