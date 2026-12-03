/**
 * 订阅切换注入脚本共享片段：合成指针事件序列、订阅状态探测、Innertube API 降级。
 * 由 NativeBrowseData（频道页 WebView）与 WatchDetails（观看页 WebView）复用；
 * 片段须注入 IIFE 内部，禁止顶层 const（runJavaScript 重复求值会因全局词法绑定冲突抛 SyntaxError）。
 */

/** Polymer/view-model 组件可接受的完整指针事件序列（含 tap 手势与 elementFromPoint 深层目标）。 */
export const SUB_PRESS: string = `
  const press = (el) => {
    const r = el.getBoundingClientRect();
    const x = r.left + Math.max(1, r.width / 2);
    const y = r.top + Math.max(1, r.height / 2);
    const deep = document.elementFromPoint(x, y);
    if (deep && el !== deep && el.contains(deep)) {
      el = deep;
    }
    const base = {bubbles: true, cancelable: true, composed: true, view: window,
      clientX: x, clientY: y, screenX: x, screenY: y, button: 0, buttons: 1};
    if (window.PointerEvent) {
      const ptr = Object.assign({pointerId: 1, pointerType: 'mouse', isPrimary: true, width: 1, height: 1, pressure: 0.5}, base);
      el.dispatchEvent(new PointerEvent('pointerdown', ptr));
      el.dispatchEvent(new MouseEvent('mousedown', base));
      el.dispatchEvent(new PointerEvent('pointerup', Object.assign({}, ptr, {buttons: 0, pressure: 0})));
      el.dispatchEvent(new MouseEvent('mouseup', Object.assign({}, base, {buttons: 0})));
    } else {
      el.dispatchEvent(new MouseEvent('mousedown', base));
      el.dispatchEvent(new MouseEvent('mouseup', Object.assign({}, base, {buttons: 0})));
    }
    el.dispatchEvent(new MouseEvent('click', base));
    el.dispatchEvent(new CustomEvent('tap', {bubbles: true, composed: true, detail: {x: x, y: y}}));
  };
`;

/** 订阅按钮宿主定位与订阅状态探测（频道页/观看页通用选择器）。 */
export const SUB_STATE: string = `
  const subHost = () => document.querySelector('ytm-subscribe-button-renderer, ytd-subscribe-button-renderer, '
    + 'yt-subscribe-button-view-model, .ytSubscribeButtonViewModelHost');
  const isSubscribed = () => {
    const host = subHost();
    if (!host) return null;
    const btn = host.querySelector('button') || host;
    const label = ((btn.getAttribute('aria-label') || '') + ' ' + (btn.innerText || '')).trim();
    return host.hasAttribute('subscribed') || String(btn.className || '').includes('tonal')
      || /已订阅|已訂閱|subscribed|購読済み|구독 중|подписка оформлена/i.test(label);
  };
`;

/**
 * Innertube subscription API 降级：在页面上下文同源 POST /youtubei/v1/subscription/{mode}，
 * SAPISIDHASH 鉴权（与 YouTube 自身 UI 相同的端点），频道 ID 兼容频道页与观看页两种来源。
 * 异步 fetch 经 window[statusKey] 中转：'pending' → 'ok' / 'error:*'。
 */
export const SUB_API: string = `
  const tdApi = (mode, statusKey) => {
    const cfg = window.ytcfg;
    const ctx = cfg && cfg.get && cfg.get('INNERTUBE_CONTEXT');
    const key = cfg && cfg.get && cfg.get('INNERTUBE_API_KEY');
    const meta = window.ytInitialData && window.ytInitialData.metadata
      && window.ytInitialData.metadata.channelMetadataRenderer;
    let cid = (meta && meta.externalId)
      || (window.ytInitialPlayerResponse && window.ytInitialPlayerResponse.videoDetails
        && window.ytInitialPlayerResponse.videoDetails.channelId) || '';
    if (!cid) {
      const canonical = document.querySelector('link[rel="canonical"]');
      const matched = canonical && String(canonical.href || '').match(/channel\\/(UC[\\w-]+)/);
      if (matched) cid = matched[1];
    }
    if (!ctx || !key || !cid) { window[statusKey] = 'error:no-ctx'; return 'api-error:no-ctx'; }
    window[statusKey] = 'pending';
    const origin = location.origin;
    const cookieMatch = document.cookie.match(/(?:^|;\\s*)(?:__Secure-3PAPISID|SAPISID)=([^;]+)/);
    const sapisid = cookieMatch ? cookieMatch[1] : '';
    const ts = Math.floor(Date.now() / 1000);
    const headers = {'Content-Type': 'application/json', 'X-Origin': origin};
    const authPromise = sapisid
      ? crypto.subtle.digest('SHA-1', new TextEncoder().encode(ts + ' ' + sapisid + ' ' + origin)).then(buf => {
          const hex = Array.from(new Uint8Array(buf)).map(b => b.toString(16).padStart(2, '0')).join('');
          return 'SAPISIDHASH ' + ts + '_' + hex;
        })
      : Promise.resolve('');
    authPromise.then(auth => {
      if (auth) headers['Authorization'] = auth;
      return fetch('/youtubei/v1/subscription/' + mode + '?key=' + encodeURIComponent(key) + '&prettyPrint=false', {
        method: 'POST', credentials: 'include', headers: headers,
        body: JSON.stringify({context: ctx, channelIds: [cid]})
      });
    }).then(resp => { window[statusKey] = resp.ok ? 'ok' : 'error:http' + resp.status; })
      .catch(() => { window[statusKey] = 'error:network'; });
    return 'api-started';
  };
`;
