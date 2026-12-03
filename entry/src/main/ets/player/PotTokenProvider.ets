/*
 * PoToken 提供方（单例）。移植自 YourPipe SabrWebViewPoTokenProvider，按
 * Tudoupi 直连探测场景裁剪：
 * - 每视频 content 绑定铸币缓存（TTL 6h）；
 * - in-flight 铸币去重（同视频 join，异视频排队后重入）；
 * - 铸币硬超时 30s + 连续 2 次超时开 30s 熔断（卡死 ArkWeb 桥快速失败）；
 * - warmRuntime 启动预热：隐藏 WebView 挂载前排队，挂载后立即引导 BotGuard，
 *   用户点开视频时铸币近乎瞬时（直连秒开的关键）。
 */

import { hilog } from '../utils/AppHilog';
import { potTokenBytesToString } from './PotTokenGenerator';

const TAG = 'PotToken';

export type PotMintFn = (
  visitorData: string,
  videoId: string,
  forceRefresh: boolean
) => Promise<Uint8Array | undefined>;

export type PotInvalidateFn = (expectedGeneration?: number) => void;

interface CachedPot {
  tokenStr: string;
  mintedAtMs: number;
}

export class PotTokenProvider {
  private static instance: PotTokenProvider = new PotTokenProvider();
  private tokenCache: Map<string, CachedPot> = new Map<string, CachedPot>();
  private mint?: PotMintFn;
  private invalidateMinter?: PotInvalidateFn;
  private getVisitorDataFn?: () => string;
  private getWebClientVersionFn?: () => string;
  private getUserAgentFn?: () => string;
  private mintPromise?: Promise<string | undefined>;
  /** in-flight 铸币绑定的 videoId（其结果的唯一缓存键）。 */
  private mintVideoId: string = '';
  /** 连续铸币超时次数——卡死 ArkWeb 桥的典型特征。 */
  private mintTimeoutStreak: number = 0;
  /** 熔断窗口：开启期间 getPoToken 快速失败，不再反复进入卡死的 WebView。 */
  private mintBrokenUntilMs: number = 0;
  /** BotGuard 运行时预热状态（启动 warmRuntime）。 */
  private runtimeWarmed: boolean = false;
  private pendingWarm: boolean = false;
  /** 单次铸币硬上限：覆盖冷 BotGuard 初始化（首页 + interpreter + GenerateIT）。 */
  private static readonly MINT_TIMEOUT_MS: number = 30000;
  private static readonly MINT_BREAKER_MS: number = 30000;
  private static readonly MINT_BREAKER_STREAK: number = 2;
  private static readonly TOKEN_TTL_MS: number = 6 * 60 * 60 * 1000;

  static getInstance(): PotTokenProvider {
    return PotTokenProvider.instance;
  }

  setMinter(
    mint?: PotMintFn,
    invalidate?: PotInvalidateFn,
    getVisitorData?: () => string,
    getWebClientVersion?: () => string,
    getUserAgent?: () => string
  ): void {
    this.mint = mint;
    this.invalidateMinter = invalidate;
    this.getVisitorDataFn = getVisitorData;
    this.getWebClientVersionFn = getWebClientVersion;
    this.getUserAgentFn = getUserAgent;
    if (mint && this.pendingWarm) {
      this.pendingWarm = false;
      this.warmRuntime();
    }
  }

  /** bootstrap 解析出的匿名 visitorData（直连 player 请求要带）。 */
  getVisitorData(): string {
    return this.getVisitorDataFn ? this.getVisitorDataFn() : '';
  }

  /** 首页 WEB 客户端版本。 */
  getWebClientVersion(): string {
    return this.getWebClientVersionFn ? this.getWebClientVersionFn() : '';
  }

  /** 铸币 UA（去 wv 的 WebView 引擎 UA）。 */
  getUserAgent(): string {
    return this.getUserAgentFn ? this.getUserAgentFn() : '';
  }

  /**
   * 启动预热：立即引导 BotGuard（首页解析 + interpreter + GenerateIT + minter
   * 创建），运行时热好后真正铸币只剩 mintIdentifier。隐藏 WebView 尚未挂载时
   * 排队，setMinter 后自动触发。预热铸币用 '__warmup__' 标识，走共享 mint fn
   * 之外的裸调用，不污染 per-video 缓存。
   */
  warmRuntime(): void {
    if (this.runtimeWarmed) {
      return;
    }
    if (!this.mint) {
      this.pendingWarm = true;
      hilog.info(0x0, TAG, 'warmRuntime: queued until WebView attaches');
      return;
    }
    this.runtimeWarmed = true;
    hilog.info(0x0, TAG, 'warmRuntime: BotGuard pre-init start');
    this.mint('', '__warmup__', false).then((_token: Uint8Array | undefined) => {
      hilog.info(0x0, TAG, 'warmRuntime: BotGuard pre-init done');
    }).catch((e: Error) => {
      this.runtimeWarmed = false;
      hilog.warn(0x0, TAG, 'warmRuntime: BotGuard pre-init failed: %{public}s', e.message ?? String(e));
    });
  }

  /**
   * 取 base64url 编码的 PoToken（content 绑定：每 videoId 一个）。
   * 缓存 TTL 6h；in-flight 同视频 join、异视频排队后重入；
   * 熔断开启或铸币失败返回 undefined（调用方降级走无 pot 链路）。
   */
  async getPoToken(videoId: string): Promise<string | undefined> {
    const cached = this.tokenCache.get(videoId);
    if (cached && Date.now() - cached.mintedAtMs < PotTokenProvider.TOKEN_TTL_MS) {
      return cached.tokenStr;
    }
    if (!this.mint) {
      hilog.warn(0x0, TAG, 'getPoToken: BotGuard WebView not attached, video=%{public}s', videoId);
      return undefined;
    }
    if (Date.now() < this.mintBrokenUntilMs) {
      hilog.warn(0x0, TAG, 'getPoToken: mint breaker open video=%{public}s remaining=%{public}dms',
        videoId, this.mintBrokenUntilMs - Date.now());
      return undefined;
    }
    if (!this.mintPromise) {
      hilog.info(0x0, TAG, 'mint start video=%{public}s', videoId);
      this.mintVideoId = videoId;
      const tracked = this.awaitMint(this.mint('', videoId, false), videoId);
      this.mintPromise = tracked;
      try {
        return await tracked;
      } finally {
        if (this.mintPromise === tracked) {
          this.mintPromise = undefined;
          this.mintVideoId = '';
        }
      }
    }
    if (this.mintVideoId === videoId) {
      // 同一 content 绑定：join 在途铸币。
      return await this.mintPromise;
    }
    // 异视频：为其他视频铸的 content 绑定 token 对本视频无效，排队等在途
    // 铸币结束后重入（受其自身超时与熔断约束）。
    hilog.info(0x0, TAG, 'mint queued video=%{public}s behind in-flight video=%{public}s',
      videoId, this.mintVideoId);
    await this.mintPromise;
    return this.getPoToken(videoId);
  }

  /**
   * 带硬上限的铸币：超时丢弃共享 mintPromise（下次调用重新起铸，不再 await
   * 中毒 promise）；连续 2 次超时开 30s 熔断。每个铸币恰好一个 awaitMint 包裹，
   * 超时计数按铸币次数而非等待者数。结果缓存到发起铸币的 videoId 名下。
   */
  private async awaitMint(
    promise: Promise<Uint8Array | undefined>,
    videoId: string
  ): Promise<string | undefined> {
    let timerId: number = -1;
    try {
      const timeout = new Promise<never>((_resolve: (value: never) => void, reject: (reason: Error) => void) => {
        timerId = setTimeout(() => { reject(new Error('mint timeout')); }, PotTokenProvider.MINT_TIMEOUT_MS);
      });
      const token = await Promise.race([promise, timeout]);
      if (token && token.length > 0) {
        const tokenStr = potTokenBytesToString(token);
        this.tokenCache.set(videoId, { tokenStr: tokenStr, mintedAtMs: Date.now() });
        this.mintTimeoutStreak = 0;
        this.mintBrokenUntilMs = 0;
        hilog.info(0x0, TAG, 'mint success video=%{public}s bytes=%{public}d', videoId, token.length);
        return tokenStr;
      }
      hilog.warn(0x0, TAG, 'mint returned empty video=%{public}s', videoId);
      return undefined;
    } catch (e) {
      const err = e as Error;
      const isTimeout = err.message === 'mint timeout';
      if (isTimeout) {
        this.mintTimeoutStreak++;
        if (this.mintTimeoutStreak >= PotTokenProvider.MINT_BREAKER_STREAK) {
          this.mintBrokenUntilMs = Date.now() + PotTokenProvider.MINT_BREAKER_MS;
          hilog.error(0x0, TAG, 'mint breaker opened streak=%{public}d window=%{public}dms',
            this.mintTimeoutStreak, PotTokenProvider.MINT_BREAKER_MS);
        }
      }
      hilog.error(0x0, TAG, 'mint failed video=%{public}s timeout=%{public}s streak=%{public}d: %{public}s',
        videoId, isTimeout, this.mintTimeoutStreak, err.message ?? String(e));
      return undefined;
    } finally {
      clearTimeout(timerId);
    }
  }

  /**
   * 直链返回 403/被拒时调用：仅失效产出被拒 token 的那一代 minter
   * （PipePipe SabrAttestationRetryHandler 隔离语义），并清该视频缓存。
   */
  invalidateRejectedToken(tokenStr: string, videoId: string, generationOf: ((tokenStr: string) => number | undefined)): boolean {
    this.tokenCache.delete(videoId);
    const gen = generationOf(tokenStr);
    if (gen !== undefined) {
      this.mintTimeoutStreak = 0;
      this.mintBrokenUntilMs = 0;
      this.invalidateMinter?.(gen);
      hilog.info(0x0, TAG, 'invalidateRejectedToken video=%{public}s gen=%{public}d', videoId, gen);
      return true;
    }
    hilog.info(0x0, TAG, 'invalidateRejectedToken video=%{public}s: generation unknown, cleared cache', videoId);
    return false;
  }
}
