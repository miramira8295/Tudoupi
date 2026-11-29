import { connection, http } from '@kit.NetworkKit';
import { AppHttpProxySnapshot, HttpProxyOptions, ProxyUnavailableError } from './HttpProxyOptions';

/**
 * 把应用代理注入 http 模块请求选项。复制自 YourPipe HttpDownloader.applyProxyToOptions，
 * SDK 26 起可静态引用 usingSocks5Proxy / Socks5DnsStrategy。
 * Loopback / 排除列表一律直连。
 */
export class ProxyHttp {
  static applyProxyToOptions(options: http.HttpRequestOptions, url: string): void {
    const snap: AppHttpProxySnapshot = HttpProxyOptions.getSnapshot();
    HttpProxyOptions.assertAvailable(url, snap, false);
    if (!HttpProxyOptions.isActive(snap) || HttpProxyOptions.shouldBypass(url, snap)) {
      options.usingProxy = false;
      return;
    }
    if (snap.kind === 'http') {
      const proxy: connection.HttpProxy = {
        host: snap.host.trim(),
        port: snap.port,
        exclusionList: snap.exclusionList && snap.exclusionList.length > 0
          ? snap.exclusionList
          : HttpProxyOptions.defaultExclusions()
      };
      if (snap.username && snap.username.length > 0) {
        proxy.username = snap.username;
        proxy.password = snap.password || '';
      }
      options.usingProxy = proxy;
      return;
    }
    if (snap.kind === 'socks5') {
      const socks5: connection.Socks5Proxy = {
        host: snap.host.trim(),
        port: snap.port,
        // 让代理解析 DNS，避免本地 DNS 泄漏。
        dnsStrategy: connection.Socks5DnsStrategy.PROXY_MODE,
        exclusionList: HttpProxyOptions.defaultExclusions()
      };
      if (snap.username && snap.username.length > 0) {
        socks5.username = snap.username;
        socks5.password = snap.password || '';
      }
      options.usingSocks5Proxy = socks5;
      return;
    }
    options.usingProxy = false;
  }
}

export { ProxyUnavailableError };
