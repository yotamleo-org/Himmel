// settings-seek.js: looks for a regular expression beside the page, in a worker of its own, so that one that never ends can be stopped.
const MOST = 99;
onmessage = ({ data: { pattern, rows } }) => {
  const re = new RegExp(pattern, "gi");
  postMessage(rows.map((row) => row.map((text) => {
    const at = [];
    for (const m of text.matchAll(re)) {
      if (m[0]) at.push([m.index, m.index + m[0].length]);
      if (at.length > MOST) break;
    }
    return at;
  })));
};
postMessage("ready");
