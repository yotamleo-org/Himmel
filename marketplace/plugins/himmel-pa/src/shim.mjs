import { connect } from 'node:net';
import { managedPaths } from './paths.mjs';

export function defaultSocketPath(env = process.env) {
  const paths = managedPaths(env);
  return paths.refuse ? null : paths.socket;
}

export function frameRequest(socketPath, payload, timeoutMs = 5000) {
  return new Promise((resolve, reject) => {
    const socket = connect(socketPath);
    const chunks = [];
    const timer = setTimeout(() => {
      socket.destroy();
      reject(new Error('frame timeout'));
    }, timeoutMs);
    const fail = (error) => {
      clearTimeout(timer);
      reject(error);
    };
    socket.on('error', fail);
    socket.on('close', () => fail(new Error('connection closed')));
    socket.on('connect', () => {
      const body = Buffer.from(JSON.stringify(payload));
      const head = Buffer.alloc(4);
      head.writeUInt32BE(body.length);
      socket.write(Buffer.concat([head, body]));
    });
    socket.on('data', (chunk) => {
      chunks.push(chunk);
      const buffer = Buffer.concat(chunks);
      if (buffer.length < 4 || buffer.length < 4 + buffer.readUInt32BE(0)) return;
      clearTimeout(timer);
      socket.removeAllListeners('close');
      socket.end();
      try {
        resolve(JSON.parse(buffer.subarray(4, 4 + buffer.readUInt32BE(0)).toString('utf8')));
      } catch (error) {
        reject(error);
      }
    });
  });
}

const PROTOCOLS = ['2025-06-18', '2025-03-26', '2024-11-05'];

const TOOL = {
  name: 'whoami',
  description: 'Ask the himmel-pa broker which registered run this session is.',
  inputSchema: { type: 'object', properties: {}, additionalProperties: false },
};

export function serveShim(input, output, { socketPath = defaultSocketPath() } = {}) {
  const reply = (id, result) => output.write(`${JSON.stringify({ jsonrpc: '2.0', id, result })}\n`);
  const fail = (id, code, message) => output.write(`${JSON.stringify({ jsonrpc: '2.0', id, error: { code, message } })}\n`);
  const callBroker = async () => {
    if (!socketPath) return { refuse: true, reason: 'runtime-dir-unsafe' };
    try {
      return await frameRequest(socketPath, { type: 'call', pid: process.pid, ppid: process.ppid });
    } catch {
      return { refuse: true, reason: 'unavailable' };
    }
  };
  const handle = async (message) => {
    if (message === null || typeof message !== 'object' || Array.isArray(message)) return fail(null, -32600, 'invalid request');
    const { id, method, params } = message;
    if (method === 'initialize') {
      const asked = params?.protocolVersion;
      reply(id, { protocolVersion: PROTOCOLS.includes(asked) ? asked : PROTOCOLS[0], capabilities: { tools: {} }, serverInfo: { name: 'himmel-pa', version: '0.0.0' } });
    } else if (method === 'ping') {
      reply(id, {});
    } else if (method === 'tools/list') {
      reply(id, { tools: [TOOL] });
    } else if (method === 'tools/call') {
      if (params?.name !== TOOL.name) return fail(id, -32602, 'unknown tool');
      const answer = await callBroker();
      reply(id, { content: [{ type: 'text', text: JSON.stringify(answer) }], isError: answer.refuse === true });
    } else if (id !== undefined) {
      fail(id, -32601, 'method not found');
    }
  };
  return new Promise((done) => {
    let buffer = '';
    const work = new Set();
    input.setEncoding?.('utf8');
    input.on('data', (chunk) => {
      buffer += chunk;
      let newline;
      while ((newline = buffer.indexOf('\n')) >= 0) {
        const line = buffer.slice(0, newline).trim();
        buffer = buffer.slice(newline + 1);
        if (!line) continue;
        let message;
        try {
          message = JSON.parse(line);
        } catch {
          fail(null, -32700, 'parse error');
          continue;
        }
        const task = handle(message).finally(() => work.delete(task));
        work.add(task);
      }
    });
    input.on('end', () => Promise.all(work).then(done));
  });
}
