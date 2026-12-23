'use strict';

const { StringDecoder } = require('string_decoder');

const BULLET = '•';

function readMasked(label, { input = process.stdin, output = process.stdout } = {}) {
  return new Promise((resolve) => {
    const saved = input.listeners('data');
    input.removeAllListeners('data');
    input.setRawMode(true);
    input.resume();
    output.write(label);
    let value = '';
    const decoder = new StringDecoder('utf8');
    let esc = 0;
    const finish = () => {
      input.removeListener('data', onData);
      input.setRawMode(false);
      for (const fn of saved) input.on('data', fn);
      output.write('\n');
    };
    function onData(chunk) {
      for (const ch of decoder.write(chunk)) {
        if (esc === 1) { esc = (ch === '[' || ch === 'O') ? 2 : 0; continue; }
        if (esc === 2) { if (ch >= '@' && ch <= '~') esc = 0; continue; }
        if (ch === '\u001b') { esc = 1; continue; }
        if (ch === '\r' || ch === '\n') { finish(); resolve(value); return; }
        if (ch === '\u0003') { finish(); process.kill(process.pid, 'SIGINT'); resolve(''); return; }
        if (ch === '\u007f' || ch === '\b') {
          if (value.length > 0) { value = Array.from(value).slice(0, -1).join(''); output.write('\b \b'); }
        } else if (ch >= ' ') {
          value += ch;
          output.write(BULLET);
        }
      }
    }
    input.on('data', onData);
  });
}

module.exports = { readMasked, BULLET };
