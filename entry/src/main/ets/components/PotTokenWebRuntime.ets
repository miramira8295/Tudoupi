/*
 * PoToken 隐藏 BotGuard 运行时（1x1 WebView）。
 * 移植自 YourPipe SabrPoTokenWebRuntime：onControllerAttached 解析引擎 UA
 * （去 wv）、setCustomUserAgent、loadData 以 https://www.youtube.com/ 为
 * baseUrl 的本地空页（保留 #interaction 挂载点）；onPageEnd 建 generator 并
 * setMinter 到 PotTokenProvider，触发排队的启动预热。
 */

import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '../utils/AppHilog';
import { FALLBACK_POT_USER_AGENT, resolvePotWebViewUserAgent, PotTokenGenerator } from '../player/PotTokenGenerator';
import { PotTokenProvider } from '../player/PotTokenProvider';

const TAG = 'PotTokenWebRuntime';

@Component
export struct PotTokenWebRuntime {
  private controller: webview.WebviewController = new webview.WebviewController();
  private provider: PotTokenProvider = PotTokenProvider.getInstance();
  private generator?: PotTokenGenerator;
  private resolvedUserAgent: string = FALLBACK_POT_USER_AGENT;
  private runtimeReady: boolean = false;

  aboutToDisappear(): void {
    this.provider.setMinter(undefined, undefined, undefined, undefined, undefined);
    this.generator = undefined;
  }

  build() {
    Web({ src: '', controller: this.controller })
      .javaScriptAccess(true)
      .domStorageAccess(true)
      .width(1)
      .height(1)
      .opacity(0.01)
      .hitTestBehavior(HitTestMode.None)
      .onControllerAttached(() => {
        // 首页/GenerateIT 请求头对齐底层 WebView 引擎 UA（去 "; wv"），
        // BotGuard 校验请求头与 JS 运行时引擎一致。
        this.resolvedUserAgent = resolvePotWebViewUserAgent(this.controller);
        try {
          this.controller.setCustomUserAgent(this.resolvedUserAgent);
          hilog.info(0x0, TAG, 'resolved WebView UA len=%{public}d', this.resolvedUserAgent.length);
          this.controller.loadData(
            '<!doctype html><html><head><title></title></head><body><div id="interaction"></div></body></html>',
            'text/html', 'UTF-8', 'https://www.youtube.com/', 'about:blank');
        } catch (e) {
          const err = e as BusinessError;
          hilog.warn(0x0, TAG, 'WebRuntime setup failed: %{public}s', err.message ?? `${err.code}`);
        }
      })
      .onPageEnd(() => {
        if (this.runtimeReady) {
          return;
        }
        this.runtimeReady = true;
        this.generator = new PotTokenGenerator(
          this.controller, getContext(this).resourceManager, this.resolvedUserAgent);
        this.provider.setMinter(
          (visitorData: string, videoId: string, forceRefresh: boolean): Promise<Uint8Array | undefined> => {
            if (this.generator) {
              return this.generator.mint(visitorData, videoId, forceRefresh);
            }
            return Promise.resolve<Uint8Array | undefined>(undefined);
          },
          (expectedGeneration?: number): void => {
            this.generator?.invalidate(expectedGeneration);
          },
          (): string => this.generator?.getVisitorData() ?? '',
          (): string => this.generator?.getWebClientVersion() ?? '',
          (): string => this.generator?.getUserAgent() ?? ''
        );
        hilog.info(0x0, TAG, 'runtime ready, minter installed');
      })
  }
}
