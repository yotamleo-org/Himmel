const escape = text => text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

function share(hit, total, unit) {
  if (!total) return '—';
  const percent = Math.floor(hit * 1000 / total) / 10;
  const bar = unit === 'files' ? `<meter aria-label="Files reached" value="${hit}" max="${total}"></meter> ` : '';
  return `<span>${bar}${hit} / ${total} ${total === 1 ? unit.slice(0, -1) : unit} · <strong>${percent}%</strong></span>`;
}

function totals(files) {
  let hit = 0, lines = 0, ran = 0, scripts = 0;
  for (const file of files) {
    if (file.path.endsWith('.sh')) {
      ran += file.hit;
      scripts++;
    } else {
      hit += file.hit;
      lines += file.total;
    }
  }
  return [
    share(files.filter(f => f.hit).length, files.length, 'files'),
    lines && share(hit, lines, 'lines'),
    scripts && share(ran, scripts, 'scripts'),
  ].filter(Boolean).join(' ');
}

export function renderCoverage({ date, files }) {
  const groups = new Map();
  for (const file of files) {
    if (!Number.isSafeInteger(file.hit) || !Number.isSafeInteger(file.total) || file.hit < 0 || file.hit > file.total) {
      throw new Error('Invalid coverage counts');
    }
    if (!groups.has(file.feature)) groups.set(file.feature, []);
    groups.get(file.feature).push(file);
  }
  const sections = [...groups].map(([name, rows]) => {
    const table = rows.map(({ path, hit, total }) => {
      const result = total ? share(hit, total, path.endsWith('.sh') ? 'scripts' : 'lines') : 'No line data';
      return `<tr><th scope="row"><code>${escape(path)}</code></th><td>${result}</td></tr>`;
    }).join('');
    return `<details><summary><b>${escape(name)}</b> ${totals(rows)}</summary>
      <table><thead><tr><th>File</th><th>Covered</th></tr></thead><tbody>${table}</tbody></table></details>`;
  });
  return `<p>Run on <time>${escape(date)}</time> UTC</p><p class="totals">${totals(files)}</p>
    <p>Expand a package to see which files the nightly suites reached.
    File totals include tracked sources with no line data. Line totals cover measured files only.
    Go counts lines in statement blocks. Shell coverage counts scripts launched by Bash.</p>
    <p>This run covers the core and control plane Go modules, lessons and workspace summaries
    in Node, UI models in Bun, Python status and Colab tests,
    and shell tests for nightly results and workflow alerts.
    Other suites are not counted here, so a file shown as not reached may still have tests.</p>${sections.join('\n')}`;
}
