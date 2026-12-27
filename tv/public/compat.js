/* What Chrome 68 lacks and the libraries use. A plain script, to run before the modules. */
(function () {
  if (typeof globalThis === "undefined") window.globalThis = window;
  function add(proto, name, fn) {
    if (!proto[name]) Object.defineProperty(proto, name, { value: fn, configurable: true, writable: true });
  }
  add(Array.prototype, "flat", function (depth) {
    var d = depth === undefined ? 1 : depth;
    return this.reduce(function (all, x) {
      return all.concat(Array.isArray(x) && d > 1 ? x.flat(d - 1) : x);
    }, []);
  });
  add(Array.prototype, "flatMap", function (fn, self) {
    return this.map(fn, self).flat();
  });
  add(Array.prototype, "at", function (i) {
    return this[i < 0 ? this.length + i : i];
  });
  add(Object, "fromEntries", function (entries) {
    var out = {};
    Array.from(entries).forEach(function (e) {
      out[e[0]] = e[1];
    });
    return out;
  });
  add(Promise, "allSettled", function (list) {
    return Promise.all(
      Array.from(list, function (p) {
        return Promise.resolve(p).then(
          function (value) { return { status: "fulfilled", value: value }; },
          function (reason) { return { status: "rejected", reason: reason }; }
        );
      })
    );
  });
  if (!window.queueMicrotask)
    window.queueMicrotask = function (fn) {
      Promise.resolve().then(fn);
    };
})();
