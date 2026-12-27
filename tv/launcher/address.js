/* What people type, as the addresses to try, the likeliest first. */
function candidates(text) {
  var t = text.trim().replace(/\/+$/, "").replace(/\/tv$/, "");
  if (!t || /\s/.test(t)) return [];
  if (/^https?:\/\//i.test(t)) return [t];
  var host = t.split("/")[0];
  if (/:\d+$/.test(host)) return ["http://" + t, "https://" + t];
  // A name with a dot that isn't a number is probably behind a proxy.
  var numbers = /^[\d.]+$/.test(host) || host.indexOf(".") < 0 || /\.(local|lan|home)$/i.test(host);
  return numbers ? ["http://" + t + ":8096", "http://" + t, "https://" + t] : ["https://" + t, "http://" + t + ":8096", "http://" + t];
}
if (typeof module !== "undefined") module.exports = candidates;
