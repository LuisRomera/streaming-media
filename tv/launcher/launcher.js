/* Only asks for the address of the server and opens its interface, which is always the one of its version. */
(function () {
  var KEY = "server";
  var $ = function (id) { return document.getElementById(id); };
  var waiting = null;

  // The media keys of Samsung have to be asked for here, inside the package.
  try {
    ["MediaPlay", "MediaPause", "MediaPlayPause", "MediaStop", "MediaFastForward", "MediaRewind", "MediaTrackNext", "MediaTrackPrevious"].forEach(function (k) {
      try { tizen.tvinputdevice.registerKey(k); } catch (e) {}
    });
  } catch (e) {}

  /* A picture can be asked to any server, without its permission. */
  function sees(url, done) {
    var img = new Image();
    var timer = setTimeout(function () { finish(false); }, 6000);
    function finish(ok) {
      clearTimeout(timer);
      img.onload = img.onerror = null;
      done(ok);
    }
    img.onload = function () { finish(true); };
    img.onerror = function () { finish(false); };
    img.src = url + "?" + Date.now();
  }
  function find(list, done) {
    if (!list.length) return done(null);
    sees(list[0] + "/tv/logo.png", function (ok) {
      if (ok) return done(list[0]);
      sees(list[0] + "/icon-192.png", function (old) {
        if (old) return done(list[0], true);
        find(list.slice(1), done);
      });
    });
  }
  function ask(message) {
    waiting = null;
    $("connecting").hidden = true;
    $("form").hidden = false;
    // What was typed stays, to correct it.
    if (!$("address").value) $("address").value = (localStorage.getItem(KEY) || "").replace(/^http:\/\//, "");
    $("error").textContent = message || "";
    $("connect").disabled = false;
    (message ? $("connect") : $("address")).focus();
  }
  function connect(list, automatic) {
    var mine = (waiting = {});
    var began = Date.now();
    find(list, function (url, old) {
      if (waiting !== mine) return;
      if (old) return ask("This server needs an update to work with TVs.");
      if (!url) return ask("The server can't be reached. Check the address, and that the TV is in the same network.");
      localStorage.setItem(KEY, url);
      // Long enough to read how to change it.
      setTimeout(function () { if (waiting === mine) location.href = url + "/tv/"; }, automatic ? Math.max(1500 - (Date.now() - began), 0) : 0);
    });
  }

  $("form").addEventListener("submit", function (e) {
    e.preventDefault();
    var list = candidates($("address").value);
    if (!list.length) return ask("Write the address, such as 192.168.1.20:8096");
    $("error").textContent = "Connecting…";
    $("connect").disabled = true;
    connect(list, false);
  });
  document.addEventListener("keydown", function (e) {
    var code = e.keyCode;
    var back = code === 461 || code === 10009;
    if (!$("connecting").hidden && !back) {
      e.preventDefault();
      return ask();
    }
    if (back) {
      try { return tizen.application.getCurrentApplication().exit(); } catch (x) {}
      return window.close();
    }
    var there = [$("address"), $("connect")].concat($("vpn").hidden ? [] : [$("vpn")]);
    var at = there.indexOf(document.activeElement);
    if (code === 40) { e.preventDefault(); there[Math.min(at + 1, there.length - 1)].focus(); }
    if (code === 38) { e.preventDefault(); there[Math.max(at - 1, 0)].focus(); }
    // They are side by side.
    if (at > 0 && code === 39) there[there.length - 1].focus();
    if (at > 0 && code === 37) $("connect").focus();
    if (code === 65376) $("connect").focus();
  });

  // Only in the application for Android TV.
  if (window.television && television.vpn) {
    $("vpn").hidden = false;
    $("vpn").addEventListener("click", function () { television.vpn(null); });
  }

  var saved = localStorage.getItem(KEY);
  if (!saved) return ask();
  $("where").textContent = saved.replace(/^https?:\/\//, "");
  $("connecting").hidden = false;
  connect([saved], true);
})();
