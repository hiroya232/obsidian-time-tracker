/**
 * unload後、キュー内の処理が古いインスタンスのままvaultへ書き込むのを防ぐための目印。
 * ログ書き込みが disposed を検知した時点で投げ、async/await の通常の例外伝播に任せて
 * 呼び出し元の操作全体（続く frontmatter 更新を含む）を中断させる。
 * silent に戻り値だけ変えると、ログは書かれず frontmatter だけ書かれるといった不整合が
 * 残ってしまう（ログが唯一の正本、という docs/architecture.md の方針に反する）。
 */
export class PluginDisposedError extends Error {}

/**
 * ログの読み取り→書き込みを行う操作（start/stop/complete/undo/redo/recalculate）を1本ずつ実行する。
 * 直列化しないと競合状態で片方の書き込みが失われる。
 */
export class OperationRunner {
  private queue: Promise<unknown> = Promise.resolve();
  /** unload 後に、layout ready を待っていた初期化やキュー中の処理が古いインスタンスのまま走らないようにする目印。 */
  private disposed = false;

  isDisposed(): boolean {
    return this.disposed;
  }

  dispose(): void {
    this.disposed = true;
  }

  enqueue<T>(operation: () => Promise<T>): Promise<T> {
    // 実行の順番が回ってきた時点で disposed を確認する（enqueue() 呼び出し時点ではなく）。
    // unload前にキューへ積まれた操作でも、実際に走る頃には plugin が unload されている
    // ことがあり、古いインスタンスからのログ・frontmatter書き込みを防ぐ。
    const guarded = (): Promise<T> =>
      this.disposed ? Promise.resolve(undefined as unknown as T) : operation();
    // queue は常に fulfilled になる（下で reject を握りつぶして代入する）ため、拒否側の引数は要らない。
    const result = this.queue.then(guarded);
    this.queue = result.then(
      () => undefined,
      () => undefined,
    );
    return result;
  }
}
