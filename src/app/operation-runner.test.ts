import { describe, expect, it } from 'vitest';
import { OperationRunner, PluginDisposedError } from './operation-runner';

function deferred(): { promise: Promise<void>; resolve: () => void } {
  let resolve!: () => void;
  const promise = new Promise<void>((r) => {
    resolve = r;
  });
  return { promise, resolve };
}

/** マイクロタスクを一巡させ、待機中の続きを進める。 */
async function flush(): Promise<void> {
  for (let i = 0; i < 10; i++) await Promise.resolve();
}

describe('OperationRunner.enqueue', () => {
  it('操作の結果を返す', async () => {
    const runner = new OperationRunner();
    await expect(runner.enqueue(() => Promise.resolve(42))).resolves.toBe(42);
  });

  it('後続の操作は、先行の操作が完了してから始まる', async () => {
    const runner = new OperationRunner();
    const events: string[] = [];
    const gate = deferred();

    const first = runner.enqueue(async () => {
      events.push('first:start');
      await gate.promise;
      events.push('first:end');
    });
    const second = runner.enqueue(() => {
      events.push('second:start');
      return Promise.resolve();
    });

    await flush();
    expect(events).toEqual(['first:start']);

    gate.resolve();
    await Promise.all([first, second]);
    expect(events).toEqual(['first:start', 'first:end', 'second:start']);
  });

  it('先行の操作が失敗しても、後続の操作は実行される', async () => {
    const runner = new OperationRunner();
    const failing = runner.enqueue(() => Promise.reject(new Error('boom')));
    const following = runner.enqueue(() => Promise.resolve('done'));

    await expect(failing).rejects.toThrow('boom');
    await expect(following).resolves.toBe('done');
  });

  it('dispose 後に投入した操作は実行されない', async () => {
    const runner = new OperationRunner();
    runner.dispose();
    let ran = false;

    const result = await runner.enqueue(() => {
      ran = true;
      return Promise.resolve('x');
    });

    expect(ran).toBe(false);
    expect(result).toBeUndefined();
  });

  it('キューに積まれた後に dispose された操作は、順番が回っても実行されない', async () => {
    const runner = new OperationRunner();
    const gate = deferred();
    let secondRan = false;

    const first = runner.enqueue(() => gate.promise);
    const second = runner.enqueue(() => {
      secondRan = true;
      return Promise.resolve();
    });

    runner.dispose();
    gate.resolve();
    await Promise.all([first, second]);

    expect(secondRan).toBe(false);
  });

  it('PluginDisposedError は他の例外と同様に呼び出し元へ伝わり、後続を止めない', async () => {
    const runner = new OperationRunner();
    const aborted = runner.enqueue(() => Promise.reject(new PluginDisposedError()));
    const following = runner.enqueue(() => Promise.resolve('next'));

    await expect(aborted).rejects.toBeInstanceOf(PluginDisposedError);
    await expect(following).resolves.toBe('next');
  });
});

describe('OperationRunner.isDisposed', () => {
  it('dispose するまでは false', () => {
    const runner = new OperationRunner();
    expect(runner.isDisposed()).toBe(false);
    runner.dispose();
    expect(runner.isDisposed()).toBe(true);
  });
});
