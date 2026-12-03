/*
 * 本地 DOM PoToken 生成器（匿名-only）。
 * 移植自 PipePipe 5.3.0 LocalDomPoTokenProvider（经 YourPipe 适配）。
 *
 * BotGuard attestation bootstrap 从 YouTube 首页 HTML 解析（ytcfg.set /
 * window.ytAtN）：内嵌挑战绑定页面会话的 EVENT_ID，注入隐藏 WebView 后再跑
 * BotGuard。带外 /att/get 挑战铸出的 token 会在 ~60s 边界被 SABR 拒。
 * 铸币绑定跟随首页实验开关：content -> 按 identifier（videoId）逐个铸；
 * session -> 对匿名 visitorData 铸一次复用。
 */

import { webview } from '@kit.ArkWeb';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { resourceManager } from '@kit.LocalizationKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '../utils/AppHilog';
import { ProxyHttp } from '../network/ProxyHttp';
import { PotChallengeData, parsePotPageBootstrap, PotPageBootstrap } from './PotTokenBootstrap';

const TAG = 'PotToken';
const REQUEST_KEY = 'O43z0dpjhgX20SCx4KAo';
// 隐藏 WebView 的 UA 是移动端；app=desktop 保持 WEB 首页与 WEB attestation。
const YOUTUBE_HOME = 'https://www.youtube.com/?app=desktop&persist_app=1';
const ANONYMOUS_COOKIE = 'PREF=hl=en&gl=US&app=desktop';
/** WebView 引擎 UA 查询失败时的兜底。 */
export const FALLBACK_POT_USER_AGENT: string = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
  + 'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/154.0.0.0 Safari/537.36';
/** GenerateIT 到期前 60s 视为 minter 已过期（PipePipe EXPIRY_MARGIN_MS）。 */
const EXPIRY_MARGIN_SECONDS = 60;
const MAX_TRACKED_TOKENS = 64;

/**
 * 取隐藏 WebView 引擎 UA 并去掉 `; wv` 标记。BotGuard 校验首页/WAA 请求头
 * 与 JS 运行时引擎一致（PipePipe SharedWebViewRuntime.getUserAgent 对齐）。
 */
export function resolvePotWebViewUserAgent(controller: webview.WebviewController): string {
  try {
    const raw = controller.getUserAgent();
    if (raw && raw.trim().length > 0) {
      const cleaned = raw.replace(/;\s*wv\b/g, '').trim();
      if (cleaned.length > 0) {
        return cleaned;
      }
    }
  } catch (e) {
    const err = e as BusinessError;
    hilog.warn(0x0, TAG, 'resolvePotWebViewUserAgent fallback: %{public}s', err.message ?? `${err.code}`);
  }
  return FALLBACK_POT_USER_AGENT;
}

export class PotTokenGenerator {
  private controller: webview.WebviewController;
  private resourceManager: resourceManager.ResourceManager;
  private readonly userAgent: string;
  private bootstrap?: PotPageBootstrap;
  private sessionPoToken?: Uint8Array;
  private expiresAtMs: number = 0;
  /** in-flight initialize() 守卫：并发铸币共享一次 bootstrap。 */
  private initPromise?: Promise<void>;
  /** 失效纪元：invalidate() 递增；跨纪元完成的 initialize 不得安装旧 bootstrap。 */
  private epoch: number = 0;
  private generationCounter: number = 0;
  private currentGeneration: number = 0;
  private mintedTokenGenerations: Map<string, number> = new Map<string, number>();

  constructor(
    controller: webview.WebviewController,
    resourceManager: resourceManager.ResourceManager,
    userAgent: string
  ) {
    this.controller = controller;
    this.resourceManager = resourceManager;
    this.userAgent = userAgent && userAgent.length > 0 ? userAgent : FALLBACK_POT_USER_AGENT;
  }

  getVisitorData(): string {
    return this.bootstrap?.visitorData ?? '';
  }

  getWebClientVersion(): string {
    return this.bootstrap?.clientVersion ?? '';
  }

  getUserAgent(): string {
    return this.userAgent;
  }

  async mint(_visitorData: string, identifier: string, forceRefresh: boolean): Promise<Uint8Array | undefined> {
    if (forceRefresh || !this.bootstrap || Date.now() >= this.expiresAtMs) {
      const epoch = this.epoch;
      await this.initialize();
      if (epoch !== this.epoch) {
        throw new Error('attestation bootstrap invalidated during initialize');
      }
    }
    const bootstrap = this.bootstrap!;
    if (bootstrap.binding === 'session') {
      if (this.sessionPoToken && this.currentGeneration > 0) {
        this.trackMintedToken(this.sessionPoToken, this.currentGeneration);
      }
      return this.sessionPoToken;
    }
    const token = await this.mintIdentifier(identifier);
    if (token && token.length > 0 && this.currentGeneration > 0) {
      this.trackMintedToken(token, this.currentGeneration);
    }
    return token;
  }

  generationOf(token: Uint8Array): number | undefined {
    if (!token || token.length === 0) {
      return undefined;
    }
    return this.mintedTokenGenerations.get(potTokenBytesToString(token));
  }

  private trackMintedToken(token: Uint8Array, generation: number): void {
    const key = potTokenBytesToString(token);
    if (this.mintedTokenGenerations.has(key)) {
      this.mintedTokenGenerations.delete(key);
    }
    this.mintedTokenGenerations.set(key, generation);
    while (this.mintedTokenGenerations.size > MAX_TRACKED_TOKENS) {
      const oldest = this.mintedTokenGenerations.keys().next();
      if (oldest.done) {
        break;
      }
      this.mintedTokenGenerations.delete(oldest.value);
    }
  }

  /**
   * 丢弃当前 bootstrap/minter，下次铸币重新抓首页、开新 attestation 会话。
   * 传 expectedGeneration 时只失效对应代（保留更新的健康 minter）。
   */
  invalidate(expectedGeneration?: number): void {
    if (expectedGeneration !== undefined && this.currentGeneration !== expectedGeneration) {
      hilog.info(0x0, TAG, 'invalidate skipped: expectedGen=%{public}d currentGen=%{public}d',
        expectedGeneration, this.currentGeneration);
      return;
    }
    // 先递增纪元：在途 initialize 会因纪元不匹配拒绝安装旧 bootstrap。
    this.epoch++;
    this.bootstrap = undefined;
    this.sessionPoToken = undefined;
    this.expiresAtMs = 0;
    this.currentGeneration = 0;
  }

  /** 幂等 bootstrap：一次初始化在途时，后来者 await 同一个 promise。 */
  private initialize(): Promise<void> {
    if (this.initPromise) {
      return this.initPromise;
    }
    const pending = this.doInitialize();
    this.initPromise = pending;
    const clear = (): void => {
      if (this.initPromise === pending) {
        this.initPromise = undefined;
      }
    };
    pending.then(clear, clear);
    return pending;
  }

  private async doInitialize(): Promise<void> {
    const epoch = this.epoch;
    hilog.info(0x0, TAG, 'initialization start');
    const helperBytes: Uint8Array = this.resourceManager.getRawFileContentSync('pot_token.js');
    const helper = new util.TextDecoder('utf-8').decodeWithStream(helperBytes);
    await this.runJs(helper);

    const pageHtml = await requestText(
      YOUTUBE_HOME,
      http.RequestMethod.GET,
      this.userAgent,
      undefined,
      undefined,
      {
        'Accept-Language': 'en-US',
        'Cookie': ANONYMOUS_COOKIE
      });
    if (epoch !== this.epoch) {
      throw new Error('attestation bootstrap invalidated during home fetch');
    }
    const bootstrap = parsePotPageBootstrap(pageHtml);
    if (bootstrap.binding === 'none') {
      throw new Error('YouTube home does not enable a supported PO token binding');
    }
    hilog.info(0x0, TAG, 'bootstrap parsed client=%{public}s version=%{public}s binding=%{public}s',
      bootstrap.clientName, bootstrap.clientVersion, bootstrap.binding);

    let interpreter = bootstrap.challenge.interpreterJavascript;
    if (!interpreter) {
      interpreter = await requestText(
        bootstrap.challenge.interpreterUrl!, http.RequestMethod.GET, this.userAgent, undefined, undefined);
    }

    const runScript = `tudoupiRunBotGuard(${JSON.stringify(bootstrap.eventId)},`
      + `${JSON.stringify(buildChallengePayload(bootstrap.challenge, interpreter))});true`;
    await this.runJs(runScript);
    await this.waitForStatus('botguard-ready', 15000);
    const botguardResult = await this.runJs('window.__tudoupiPot.botguardResponse');
    const botguardResponse = decodeJsString(botguardResult);

    const integrityBody = await requestText(
      'https://jnn-pa.googleapis.com/$rpc/google.internal.waa.v1.Waa/GenerateIT',
      http.RequestMethod.POST,
      this.userAgent,
      JSON.stringify([REQUEST_KEY, botguardResponse]),
      'application/json+protobuf');
    const integrity = JSON.parse(integrityBody) as Object[];
    const integrityBase64 = String(integrity[0]);
    const expirationSeconds = Number(integrity[1]);
    const integrityBytes = decodeBase64Url(integrityBase64);
    const createResult = await this.runJs(
      `tudoupiCreateMinter(new Uint8Array([${bytesToCsv(integrityBytes)}]))`);
    const createStatus = decodeJsString(createResult);
    if (createStatus !== 'minter-ready') {
      const jsError = decodeJsString(
        await this.runJs('window.__tudoupiPot.error'));
      throw new Error(`Local DOM minter creation failed: ${jsError || createStatus}`);
    }

    let sessionPoToken: Uint8Array | undefined = undefined;
    if (bootstrap.binding === 'session') {
      // 匿名 session 绑定：对 bootstrap visitorData 铸一次复用。
      sessionPoToken = await this.mintIdentifier(bootstrap.visitorData);
    }

    if (epoch !== this.epoch) {
      throw new Error('attestation bootstrap invalidated during minter setup');
    }
    this.bootstrap = bootstrap;
    this.sessionPoToken = sessionPoToken;
    this.expiresAtMs = Date.now()
      + Math.max(EXPIRY_MARGIN_SECONDS, expirationSeconds - EXPIRY_MARGIN_SECONDS) * 1000;
    this.currentGeneration = ++this.generationCounter;
    if (sessionPoToken && sessionPoToken.length > 0) {
      this.trackMintedToken(sessionPoToken, this.currentGeneration);
    }
    hilog.info(0x0, TAG, 'initialization complete gen=%{public}d expiresIn=%{public}ds binding=%{public}s',
      this.currentGeneration, expirationSeconds, bootstrap.binding);
  }

  private async mintIdentifier(identifier: string): Promise<Uint8Array | undefined> {
    const result = await this.runJs(
      `tudoupiMintPoToken(${JSON.stringify(identifier)})`);
    const csv = decodeJsString(result);
    if (!csv) {
      return undefined;
    }
    const parts = csv.split(',');
    const bytes = new Uint8Array(parts.length);
    for (let i = 0; i < parts.length; i++) {
      bytes[i] = parseInt(parts[i], 10) & 0xff;
    }
    return bytes;
  }

  /**
   * runJavaScript 硬上限：卡死的 ArkWeb 桥必须快速失败，让上层铸币超时/
   * 熔断机制丢掉中毒 promise，而不是永远挂起。
   */
  private runJs(script: string, timeoutMs: number = 6000): Promise<string> {
    return Promise.race([
      this.controller.runJavaScript(script),
      new Promise<never>((_resolve: (value: never) => void, reject: (reason: Error) => void) => {
        setTimeout(() => { reject(new Error(`runJavaScript timeout ${timeoutMs}ms`)); }, timeoutMs);
      })
    ]);
  }

  private async waitForStatus(expected: string, timeoutMs: number): Promise<void> {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      const raw = await this.runJs('window.__tudoupiPot.status', 3000);
      const status = decodeJsString(raw);
      if (status === expected) {
        return;
      }
      if (status === 'error') {
        const error = decodeJsString(await this.runJs('window.__tudoupiPot.error', 3000));
        throw new Error(error || 'Local DOM BotGuard failed');
      }
      await sleep(50);
    }
    throw new Error(`Local DOM status timeout: ${expected}`);
  }
}

/** PipePipe buildSabrAttChallengeData：JS helper 读取包装形态。 */
function buildChallengePayload(
  challenge: PotChallengeData,
  interpreterJavascript: string
): Record<string, Object> {
  return {
    'interpreterJavascript': {
      'privateDoNotAccessOrElseSafeScriptWrappedValue': interpreterJavascript
    } as Record<string, Object>,
    'program': challenge.program,
    'globalName': challenge.globalName
  };
}

async function requestText(
  url: string,
  method: http.RequestMethod,
  userAgent: string,
  body?: string,
  contentType?: string,
  extraHeaders?: Record<string, string>
): Promise<string> {
  const request = http.createHttp();
  try {
    const headers: Record<string, string> = {
      'User-Agent': userAgent && userAgent.length > 0 ? userAgent : FALLBACK_POT_USER_AGENT,
      'Accept': contentType ? 'application/json' : '*/*'
    };
    if (contentType) {
      headers['Content-Type'] = contentType;
      headers['x-goog-api-key'] = 'AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw';
      headers['x-user-agent'] = 'grpc-web-javascript/0.1';
    }
    if (extraHeaders) {
      Object.keys(extraHeaders).forEach((key: string) => {
        headers[key] = extraHeaders[key];
      });
    }
    const options: http.HttpRequestOptions = {
      method: method,
      header: headers,
      extraData: body,
      connectTimeout: 15000,
      readTimeout: 30000
    };
    ProxyHttp.applyProxyToOptions(options, url);
    const response = await request.request(url, options);
    if (response.responseCode !== 200) {
      throw new Error(`HTTP ${response.responseCode} for ${url}`);
    }
    return typeof response.result === 'string' ? response.result : String(response.result);
  } finally {
    request.destroy();
  }
}

function decodeJsString(value: string): string {
  if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
    return JSON.parse(value) as string;
  }
  return value;
}

function decodeBase64Url(value: string): Uint8Array {
  // base64url（RFC 4648 §5，'.' 为 padding）归一化为标准 base64 后走平台解码。
  const normalized = value.replace(/-/g, '+').replace(/_/g, '/').replace(/\./g, '=');
  const match = normalized.match(/^[A-Za-z0-9+/]*/);
  let prefix = match ? match[0] : '';
  if (prefix.length % 4 === 1) {
    prefix = prefix.substring(0, prefix.length - 1);
  }
  while (prefix.length % 4 !== 0) {
    prefix += '=';
  }
  return new util.Base64Helper().decodeSync(prefix);
}

function bytesToCsv(bytes: Uint8Array): string {
  let result = '';
  for (let i = 0; i < bytes.length; i++) {
    if (i > 0) {
      result += ',';
    }
    result += bytes[i].toString();
  }
  return result;
}

function bytesToBase64Url(bytes: Uint8Array): string {
  // 平台标准 base64 再转 URL 安全形态（RFC 4648 §5）：+ -> -，/ -> _，去 = padding。
  const helper = new util.Base64Helper();
  const standard = helper.encodeToStringSync(bytes);
  let out = '';
  for (let i = 0; i < standard.length; i++) {
    const c = standard.charAt(i);
    if (c === '+') {
      out += '-';
    } else if (c === '/') {
      out += '_';
    } else if (c === '=') {
      break;
    } else {
      out += c;
    }
  }
  return out;
}

export function potTokenBytesToString(token: Uint8Array): string {
  return bytesToBase64Url(token);
}

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => { setTimeout(resolve, ms); });
}
