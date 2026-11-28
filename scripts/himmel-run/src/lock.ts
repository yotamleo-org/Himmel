import lockfile from 'proper-lockfile';

const queues = new Map<string, Promise<unknown>>();

export async function withLock<T>(target: string, fn: () => Promise<T>): Promise<T> {
  const prev = queues.get(target) ?? Promise.resolve();

  const next = prev.then(async () => {
    const release = await lockfile.lock(target, {
      stale: 30_000,
      retries: { retries: 10, factor: 1.5, minTimeout: 50, maxTimeout: 500 },
    });
    try {
      return await fn();
    } finally {
      await release();
    }
  });

  queues.set(target, next.catch(() => undefined));

  return next;
}
