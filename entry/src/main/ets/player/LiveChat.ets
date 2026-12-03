/**
 * 直播实时聊天：复用隐藏 watch 页 WebView 的 YouTube 会话，
 * 通过 youtubei/v1/live_chat/get_live_chat 轮询实时评论，
 * 发送则借助同源 live_chat iframe 的输入框（登录后可用）。
 */

export interface LiveChatMessage {
  id: string;
  author: string;
  avatar: string;
  badge: string;
  badgeImage: string;
  badgeTooltip: string;
  message: string;
  amount: string;
  amountColor: string;
  time: string;
}

export interface LiveChatPage {
  status: string;
  messages: LiveChatMessage[];
  deletedIds: string[];
  continuation: string;
  reloadContinuation: string;
  timeoutMs: number;
}

/** 读取 ytInitialData 中直播聊天的初始 continuation（同步脚本，runJavaScript）。 */
export function readLiveChatContinuation(): string {
  return `(() => {
  const data = window.ytInitialData;
  const bar = data && data.contents && data.contents.twoColumnWatchNextResults &&
    data.contents.twoColumnWatchNextResults.conversationBar;
  if (!bar) return '';
  const find = (node, depth) => {
    if (!node || typeof node !== 'object' || depth > 7) return '';
    if (node.reloadContinuationData && node.reloadContinuationData.continuation) {
      return node.reloadContinuationData.continuation;
    }
    if (node.timedContinuationData && node.timedContinuationData.continuation) {
      return node.timedContinuationData.continuation;
    }
    for (const key of Object.keys(node)) {
      const found = find(node[key], depth + 1);
      if (found) return found;
    }
    return '';
  };
  return find(bar, 0);
})()`;
}

/** 在 watch 页上下文里轮询 get_live_chat（kick 脚本，结果写入 window 变量后由宿主轮询取回）。 */
export function fetchLiveChat(continuation: string): string {
  return `(() => {
  const token = 'liveChatResult';
  window[token] = '';
  const done = value => { window[token] = value; };
  const cfg = window.ytcfg;
  const key = cfg && cfg.get ? cfg.get('INNERTUBE_API_KEY') : '';
  const context = cfg && cfg.get ? cfg.get('INNERTUBE_CONTEXT') : null;
  if (!key || !context) { done('unavailable'); return 'kicked'; }
  const readText = part => {
    if (!part) return '';
    if (part.simpleText) return part.simpleText;
    return (part.runs || []).map(run => run.text || '').join('');
  };
  const readThumb = part => {
    const list = part && part.thumbnails;
    return list && list.length ? list[list.length - 1].url : '';
  };
  const readBadges = item => {
    let icon = '';
    let image = '';
    let tooltip = '';
    for (const badge of item.authorBadges || []) {
      const renderer = badge.liveChatAuthorBadgeRenderer;
      if (!renderer) continue;
      if (renderer.icon && renderer.icon.iconType) icon = renderer.icon.iconType;
      if (renderer.customThumbnail) image = readThumb(renderer.customThumbnail) || image;
      if (renderer.tooltip) tooltip = renderer.tooltip;
    }
    return { icon: icon, image: image, tooltip: tooltip };
  };
  const toColor = value => (typeof value === 'number'
    ? '#' + (value >>> 0).toString(16).padStart(8, '0') : '');
  const clock = us => {
    if (!us) return '';
    const date = new Date(Number(us) / 1000);
    const pad = n => (n < 10 ? '0' + n : '' + n);
    return pad(date.getHours()) + ':' + pad(date.getMinutes());
  };
  const parseItem = (item, out) => {
    if (!item || typeof item !== 'object') return;
    const text = item.liveChatTextMessageRenderer;
    if (text) {
      const badges = readBadges(text);
      out.push({ id: String(text.id || ''), author: readText(text.authorName),
        avatar: readThumb(text.authorPhoto), badge: badges.icon, badgeImage: badges.image,
        badgeTooltip: badges.tooltip, message: readText(text.message), amount: '', amountColor: '',
        time: clock(text.timestampUsec) });
      return;
    }
    const paid = item.liveChatPaidMessageRenderer;
    if (paid) {
      const badges = readBadges(paid);
      out.push({ id: String(paid.id || ''), author: readText(paid.authorName),
        avatar: readThumb(paid.authorPhoto), badge: badges.icon, badgeImage: badges.image,
        badgeTooltip: badges.tooltip, message: readText(paid.message),
        amount: readText(paid.purchaseAmountText), amountColor: toColor(paid.headerBackgroundColor),
        time: clock(paid.timestampUsec) });
      return;
    }
    const sticker = item.liveChatPaidStickerRenderer;
    if (sticker) {
      const badges = readBadges(sticker);
      const label = sticker.sticker && sticker.sticker.accessibility
        ? readText(sticker.sticker.accessibility) : '';
      out.push({ id: String(sticker.id || ''), author: readText(sticker.authorName),
        avatar: readThumb(sticker.authorPhoto), badge: badges.icon, badgeImage: badges.image,
        badgeTooltip: badges.tooltip, message: label,
        amount: readText(sticker.purchaseAmountText), amountColor: toColor(sticker.backgroundColor),
        time: clock(sticker.timestampUsec) });
      return;
    }
    const member = item.liveChatMembershipItemRenderer;
    if (member) {
      const badges = readBadges(member);
      const extra = readText(member.message);
      out.push({ id: String(member.id || ''), author: readText(member.authorName),
        avatar: readThumb(member.authorPhoto), badge: badges.icon, badgeImage: badges.image,
        badgeTooltip: badges.tooltip,
        message: readText(member.headerSubtext) + (extra ? ' · ' + extra : ''),
        amount: '', amountColor: '', time: clock(member.timestampUsec) });
      return;
    }
    const gift = item.liveChatSponsorshipsGiftPurchaseAnnouncementRenderer ||
      item.liveChatSponsorshipsGiftRedemptionAnnouncementRenderer;
    if (gift) {
      const header = gift.header && gift.header.liveChatSponsorshipsHeaderRenderer;
      const inner = gift.message && gift.message.liveChatTextMessageRenderer;
      out.push({ id: String(gift.id || ''), author: inner ? readText(inner.authorName) : '',
        avatar: inner ? readThumb(inner.authorPhoto) : '', badge: '', badgeImage: '',
        badgeTooltip: '', message: readText(header && header.primaryText) || readText(gift.message),
        amount: '', amountColor: '', time: clock(gift.timestampUsec) });
    }
  };
  const compute = raw => {
    let data;
    try {
      data = JSON.parse(raw);
    } catch (_) {
      return 'invalid';
    }
    const live = data && data.continuationContents && data.continuationContents.liveChatContinuation;
    if (!live) return 'invalid';
    const messages = [];
    const deletedIds = [];
    for (const action of live.actions || []) {
      if (action.addChatItemAction) {
        parseItem(action.addChatItemAction.item, messages);
      } else if (action.markChatItemAsDeletedAction && action.markChatItemAsDeletedAction.targetChatId) {
        deletedIds.push(String(action.markChatItemAsDeletedAction.targetChatId));
      }
    }
    let continuation = '';
    let reload = '';
    let timeoutMs = 2000;
    for (const entry of live.continuations || []) {
      if (entry.timedContinuationData && entry.timedContinuationData.continuation) {
        continuation = entry.timedContinuationData.continuation;
        timeoutMs = Number(entry.timedContinuationData.timeoutMs) || timeoutMs;
      } else if (entry.ticklingContinuationData && entry.ticklingContinuationData.continuation) {
        continuation = entry.ticklingContinuationData.continuation;
        timeoutMs = Number(entry.ticklingContinuationData.timeoutMs) || timeoutMs;
      } else if (entry.reloadContinuationData && entry.reloadContinuationData.continuation) {
        reload = entry.reloadContinuationData.continuation;
      }
    }
    return JSON.stringify({ status: 'ok', messages: messages, deletedIds: deletedIds,
      continuation: continuation || reload, reloadContinuation: reload, timeoutMs: timeoutMs });
  };
  const seq = window.appLiveChatSeq = (window.appLiveChatSeq || 0) + 1;
  const abort = typeof AbortController === 'function' ? new AbortController() : null;
  const abortTimer = abort ? setTimeout(() => { try { abort.abort(); } catch (_) {} }, 10000) : 0;
  fetch('/youtubei/v1/live_chat/get_live_chat?key=' + encodeURIComponent(key) +
      '&prettyPrint=false', {
    method: 'POST',
    credentials: 'include',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ context: context, continuation: ${JSON.stringify(continuation)} }),
    signal: abort ? abort.signal : undefined
  }).then(response => response.text())
    .then(raw => { if (window.appLiveChatSeq === seq) done(compute(raw)); })
    .catch(() => { if (window.appLiveChatSeq === seq) done('unavailable'); })
    .finally(() => { if (abortTimer) clearTimeout(abortTimer); });
  return 'kicked';
})()`;
}

/** 读取直播实时在线人数（同步脚本，DOM 优先、ytInitialData 兜底，runJavaScript 直接返回）。 */
export function readLiveViewerCount(): string {
  return `(() => {
  const node = document.querySelector('.view-count');
  if (node && node.textContent && node.textContent.trim()) {
    return node.textContent.trim();
  }
  const data = window.ytInitialData;
  const columns = data && data.contents && data.contents.twoColumnWatchNextResults;
  const primary = columns && columns.results && columns.results.results &&
    columns.results.results.contents && columns.results.results.contents[0] &&
    columns.results.results.contents[0].videoPrimaryInfoRenderer;
  const count = primary && primary.viewCount && primary.viewCount.videoViewCountRenderer;
  const text = count && count.viewCount && count.viewCount.simpleText;
  return text ? String(text).trim() : '';
})()`;
}

/**
 * 在独立 live_chat 页面输入框中代发消息（kick 脚本，结果写入 window 变量）。
 * 登录判定用 ytcfg.LOGGED_IN（配置未就绪时最多等 3 秒）。
 * 文本注入优先用合成 paste 事件：隐藏 WebView 里文档可能没有焦点，
 * execCommand('insertText') 常常失效或 Polymer 不感知，导致发送按钮一直禁用；
 * paste 事件由输入框自身的 onPaste 处理器消费，不依赖文档焦点。
 * 失败再回退 execCommand / textContent；发送后校验输入框已被清空才报 'sent'。
 */
export function sendLiveChatMessage(message: string): string {
  return `(() => {
  const token = 'liveSendResult';
  window[token] = '';
  const seq = window.appLiveSendSeq = (window.appLiveSendSeq || 0) + 1;
  const guard = value => { if (window.appLiveSendSeq === seq) window[token] = value; };
  const text = ${JSON.stringify(message)};
  const findInput = () => document.querySelector('yt-live-chat-message-input-renderer #input[contenteditable], '
    + 'yt-live-chat-text-input-field-renderer #input[contenteditable], div#input[contenteditable="true"]');
  const readText = input => (input.innerText || input.textContent || '').replace(/\\u200b/g, '').trim();
  const attemptSend = attempt => {
    if (window.appLiveSendSeq !== seq) return;
    const cfg = window.ytcfg;
    if (!cfg || !cfg.get || cfg.get('LOGGED_IN') !== true) {
      if (!cfg && attempt < 6) {
        setTimeout(() => attemptSend(attempt + 1), 500);
        return;
      }
      guard('sign-in');
      return;
    }
    const input = findInput();
    if (!input) {
      if (attempt >= 12) {
        guard(document.querySelector('a[href*="accounts.google.com"]') ? 'sign-in' : 'unavailable');
        return;
      }
      setTimeout(() => attemptSend(attempt + 1), 500);
      return;
    }
    const pressSend = tryCount => {
      if (window.appLiveSendSeq !== seq) return;
      const send = document.querySelector('yt-live-chat-message-input-renderer #send-button button, #send-button button');
      if (send && !send.disabled && send.getAttribute('aria-disabled') !== 'true') {
        send.click();
      } else if (tryCount === 10) {
        // 框架未响应合成文本时，回退用回车键触发发送。
        const press = type => input.dispatchEvent(new KeyboardEvent(type,
          { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true }));
        press('keydown');
        press('keypress');
        press('keyup');
      }
      setTimeout(() => {
        if (window.appLiveSendSeq !== seq) return;
        if (!readText(input)) {
          guard('sent');
          return;
        }
        if (tryCount >= 14) {
          try { input.textContent = ''; } catch (_) {}
          guard('unavailable');
          return;
        }
        pressSend(tryCount + 1);
      }, 350);
    };
    const fallback = () => {
      if (window.appLiveSendSeq !== seq) return;
      if (readText(input) !== text) {
        try {
          input.focus();
          const selection = window.getSelection();
          if (selection) selection.selectAllChildren(input);
          try {
            if (!document.execCommand('insertText', false, text)) {
              input.textContent = text;
            }
          } catch (_) {
            input.textContent = text;
          }
          input.dispatchEvent(new InputEvent('input', { bubbles: true, cancelable: false,
            inputType: 'insertText', data: text }));
        } catch (_) {}
      }
      setTimeout(() => pressSend(0), 200);
    };
    try {
      input.focus();
      const data = new DataTransfer();
      data.setData('text/plain', text);
      input.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
    } catch (_) {}
    setTimeout(() => fallback(), 250);
  };
  attemptSend(0);
  return 'kicked';
})()`;
}

/** runJavaScript 返回值统一 JSON 解码（可能带引号前缀）。 */
function decodeJsString(raw: string): string {
  if (raw.startsWith('"')) {
    try {
      return JSON.parse(raw) as string;
    } catch (_) {
      return '';
    }
  }
  return raw;
}

export function decodeLiveChatToken(raw: string): string {
  return decodeJsString(raw).trim();
}

export function decodeLiveViewerCount(raw: string): string {
  const text = decodeJsString(raw).trim();
  if (!/[0-9]/.test(text)) {
    return '';
  }
  const match = text.match(/[0-9][0-9,.\u00A0 ]*[0-9KMB万萬亿億]?/);
  return match ? match[0].trim() : text;
}

export function decodeLiveChatResult(raw: string): LiveChatPage | undefined {
  const text = decodeJsString(raw);
  if (text === 'unavailable' || text === 'invalid') {
    return { status: text, messages: [], deletedIds: [], continuation: '', reloadContinuation: '', timeoutMs: 0 };
  }
  if (!text.startsWith('{')) {
    return undefined;
  }
  try {
    return JSON.parse(text) as LiveChatPage;
  } catch (_) {
    return undefined;
  }
}
