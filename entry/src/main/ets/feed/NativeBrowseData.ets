import { HomeCard, READ_HOME_CARDS } from './HomeSnapshot';
import { SUB_API, SUB_PRESS, SUB_STATE } from './SubscribeScript';

export interface BrowseLink {
  title: string;
  path: string;
  avatar: string;
  selected?: boolean;
}

export interface BrowseSnapshot {
  title: string;
  subtitle: string;
  description: string;
  avatar: string;
  signedIn: boolean;
  ready: boolean;
  cards: HomeCard[];
  links: BrowseLink[];
  tabs?: BrowseLink[];
  guideChannels?: BrowseLink[];
  subscribed?: boolean;
}

export function isNativeBrowsePath(path: string): boolean {
  return /^\/(?:feed\/(?:you|library|history|playlists|channels|subscriptions|watch_later|liked_videos)|(?:@[^/?#\s]+|(?:channel|c|user)\/[A-Za-z0-9_.%-]+)(?:\/(?:videos|shorts|streams|playlists|featured|releases|podcasts))?|playlist\?list=[A-Za-z0-9_-]+)$/.test(path);
}

const BROWSE_CARDS = READ_HOME_CARDS
  .replace("  if (path !== '/' && path !== '/@youtube/videos') return '';", '')
  .replace("|| document.querySelector('ytd-browse:not([hidden])');",
    "|| document.querySelector('ytd-browse:not([hidden]), ytm-playlist, ytd-playlist-panel-renderer, ytd-search, ytm-search');")
  .replace("'ytm-shorts-lockup-view-model, shorts-lockup-view-model'",
    "'ytm-shorts-lockup-view-model, shorts-lockup-view-model, yt-lockup-view-model, ytm-reel-item-renderer, ' +" +
    "'ytd-playlist-video-renderer, ytm-playlist-video-renderer, ytd-grid-video-renderer'")
  .trim().replace(/;$/, '');

export const READ_NATIVE_BROWSE = `
(() => {
  if (!['www.youtube.com', 'm.youtube.com'].includes(location.hostname)) return '';
  const search = location.pathname === '/results';
  const root = search ? document.querySelector('ytd-search, ytm-search, ytm-search-page') :
    document.querySelector('ytd-browse:not([hidden]), ytm-browse:not([hidden]), ytm-playlist');
  if (!root) return '';
  const text = (node, limit = 180) => (node?.getAttribute?.('aria-label') || node?.innerText || node?.textContent || '')
    .trim().replace(/\\s+/g, ' ').slice(0, limit);
  const image = node => {
    const url = node?.currentSrc || node?.src || node?.url || '';
    if (/^https:\\/\\/(?:i\\.ytimg\\.com|yt3\\.googleusercontent\\.com|yt3\\.ggpht\\.com|lh3\\.googleusercontent\\.com)\\//.test(url)) {
      return url;
    }
    return /^\\/\\/(?:i\\.ytimg\\.com|yt3\\.googleusercontent\\.com|yt3\\.ggpht\\.com|lh3\\.googleusercontent\\.com)\\//
      .test(url) ? 'https:' + url : '';
  };
  const getPath = link => {
    const href = link?.href;
    if (!href) return '';
    const url = new URL(href, location.href);
    if (!['www.youtube.com', 'm.youtube.com', 'youtube.com'].includes(url.hostname)) return '';
    if (url.pathname === '/playlist') {
      const id = url.searchParams.get('list');
      return id && /^[A-Za-z0-9_-]+$/.test(id) ? '/playlist?list=' + id : '';
    }
    return /^\\/(?:feed\\/(?:you|library|history|playlists|channels|subscriptions|watch_later|liked_videos)|(?:@[^/?#\\s]+|(?:channel|c|user)\\/[A-Za-z0-9_.%-]+)(?:\\/(?:videos|shorts|streams|playlists|featured|releases|podcasts))?)$/
      .test(url.pathname) ? url.pathname : '';
  };
  const initial = window.ytInitialData;
  const channel = initial?.metadata?.channelMetadataRenderer;
  const header = root.querySelector('yt-page-header-renderer, ytd-page-header-renderer, ytm-page-header-renderer, '
    + 'ytm-profile-column-renderer, ytd-c4-tabbed-header-renderer, ytm-c4-tabbed-header-renderer, ytm-channel-header-renderer');
  const profileName = root.querySelector('ytm-profile-column-renderer h1, ytm-profile-column-renderer h2, '
    + 'ytd-account-item-renderer #account-name, ytd-tabbed-page-header #channel-title');
  const pageTitle = channel?.title || text(header?.querySelector('h1, #channel-title, .yt-page-header-view-model__page-header-title'))
    || text(profileName) || '';
  const avatar = image(channel?.avatar?.thumbnails?.at(-1)) || image(header?.querySelector('img')) ||
    (/^\\/feed\\/(?:you|library)$/.test(location.pathname)
      ? image(document.querySelector('#avatar-btn img, ytm-topbar-menu-button-renderer img')) : '');
  const subtitle = text(header?.querySelector('#subscriber-count, .yt-content-metadata-view-model__metadata-text, .yt-page-header-view-model__page-header-subtitle'));
  const description = channel?.description?.slice(0, 1200) || '';
  const raw = (${BROWSE_CARDS});
  const cards = raw ? JSON.parse(raw) : [];
  const seenLists = new Set();
  for (const node of root.querySelectorAll('yt-lockup-view-model, ytd-grid-playlist-renderer, ytd-playlist-renderer, '
    + 'ytm-playlist-renderer, ytm-grid-playlist-renderer, ytm-compact-playlist-renderer')) {
    const link = node.querySelector('a[href^="/playlist?list="]');
    const path = getPath(link);
    if (!path || seenLists.has(path)) continue;
    const title = text(node.querySelector('.ytLockupMetadataViewModelTitle, #video-title, .compact-media-item-headline, h3')) || text(link);
    if (!title) continue;
    seenLists.add(path);
    cards.push({ id: path, title, author: '', stats: '', duration: '播放列表', shorts: false, avatar: '',
      image: image(node.querySelector('img')), browsePath: path });
  }
  if (search) {
    const seenChannels = new Set();
    for (const node of root.querySelectorAll('ytd-channel-renderer, ytm-channel-renderer, ytm-compact-channel-renderer')) {
      const link = node.querySelector('a[href^="/@"], a[href^="/channel/"], a[href^="/c/"], a[href^="/user/"]');
      const path = getPath(link);
      const title = text(node.querySelector('#channel-title, #channel-name, .channel-title, h3, h4')) || text(link);
      if (!path || !title || seenChannels.has(path)) continue;
      seenChannels.add(path);
      cards.push({ id: path, title, author: '', stats: text(node.querySelector('#subscribers, #metadata, .secondary-text')),
        image: image(node.querySelector('img')), avatar: '', duration: '频道', shorts: false, browsePath: path });
    }
  }
  const links = [];
  const seen = new Set();
  const channelsPage = location.pathname === '/feed/channels';
  const avatarNear = link => {
    const avatarUrl = url => {
      const value = String(url || '');
      if (/^https:\\/\\/(?:yt3\\.googleusercontent\\.com|yt3\\.ggpht\\.com|lh3\\.googleusercontent\\.com)\\//.test(value)) {
        return value;
      }
      return /^\\/\\/(?:yt3\\.googleusercontent\\.com|yt3\\.ggpht\\.com|lh3\\.googleusercontent\\.com)\\//
        .test(value) ? 'https:' + value : '';
    };
    const fromImg = img => {
      if (!img) return '';
      const direct = avatarUrl(img.currentSrc || img.src || '');
      if (direct) return direct;
      const viaThumb = avatarUrl(img.getAttribute('data-thumb') || '');
      if (viaThumb) return viaThumb;
      const srcset = (img.getAttribute('srcset') || '').split(',').map(part => part.trim().split(/\\s+/)[0])
        .filter(Boolean);
      return avatarUrl(srcset[srcset.length - 1] || '');
    };
    let scope = link;
    for (let level = 0; level < 4 && scope; level++) {
      const img = scope.querySelector('img');
      if (img) {
        const url = fromImg(img);
        if (url) return url;
        break;
      }
      scope = scope.parentElement;
    }
    const model = link.closest('ytd-channel-renderer, ytm-channel-renderer, ytd-channel-list-item-renderer, '
      + 'ytm-channel-list-item-renderer');
    const modelData = model ? (model.data || model.__data?.data) : null;
    const thumbs = modelData?.avatar?.thumbnails || modelData?.thumbnail?.thumbnails
      || modelData?.thumbnailDetails?.thumbnails || [];
    let best = '';
    let bestWidth = -1;
    for (const thumb of thumbs) {
      const url = avatarUrl(thumb?.url || '');
      if (!url) continue;
      if ((thumb?.width || 0) >= bestWidth) {
        best = url;
        bestWidth = thumb?.width || 0;
      }
    }
    return best;
  };
  for (const link of root.querySelectorAll('a[href]')) {
    const path = getPath(link);
    if (!path || seen.has(path) || path === location.pathname || path.startsWith('/playlist?')) continue;
    if (channelsPage) {
      const title = text(link, 60);
      if (!title) continue;
      links.push({ title, path, avatar: avatarNear(link) });
      seen.add(path);
      if (links.length >= 200) break;
      continue;
    }
    if (!path.startsWith('/feed/')) {
      const channelItem = link.closest('ytm-channel-renderer, ytd-channel-renderer, ytm-channel-list-item-renderer, '
        + 'ytd-channel-list-item-renderer, ytm-channel-thumbnail-with-link-renderer, ytm-channel-list-sub-menu-renderer');
      if (!channelItem &&
        !header?.contains(link) && !link.closest('[role="tablist"], [role="tab"], tp-yt-paper-tab, yt-tab-shape')) continue;
    }
    const title = text(link, 60) || text(link.closest('ytm-channel-renderer, ytd-channel-renderer, ytm-channel-list-item-renderer, '
      + 'ytd-channel-list-item-renderer, ytm-channel-thumbnail-with-link-renderer, ytm-channel-list-sub-menu-renderer')
      ?.querySelector('#channel-title, .channel-title, h3'), 60);
    if (!title) continue;
    links.push({ title, path, avatar: image(link.closest('ytm-channel-renderer, ytd-channel-renderer, ytm-channel-list-item-renderer, '
      + 'ytd-channel-list-item-renderer, ytm-channel-thumbnail-with-link-renderer, ytm-channel-list-sub-menu-renderer, ytm-channel-list-item-renderer')?.querySelector('img')) || image(link.querySelector('img')) });
    seen.add(path);
    if (links.length >= 40) break;
  }
  const tabs = [];
  const tabPaths = new Set();
  const appendTab = (title, path, selected) => {
    if (!title || !path || tabPaths.has(path)) return;
    tabs.push({ title, path, avatar: '', selected: Boolean(selected || location.pathname === path) });
    tabPaths.add(path);
  };
  if (/^\\/(?:@|channel\\/|c\\/|user\\/)/.test(location.pathname)) {
    const serverTabs = initial?.contents?.twoColumnBrowseResultsRenderer?.tabs ||
      initial?.contents?.singleColumnBrowseResultsRenderer?.tabs || [];
    for (const item of serverTabs) {
      const tab = item.tabRenderer || item.expandableTabRenderer;
      const href = tab?.endpoint?.commandMetadata?.webCommandMetadata?.url ||
        tab?.endpoint?.browseEndpoint?.canonicalBaseUrl;
      appendTab(tab?.title, getPath(href ? {href} : null), tab?.selected);
    }
    for (const link of root.querySelectorAll('yt-tab-shape a, yt-tab-group-shape a, [role="tablist"] a, a[role="tab"]')) {
      appendTab(text(link, 32), getPath(link),
        link.getAttribute('aria-selected') === 'true' || Boolean(link.closest('[aria-selected="true"]')));
    }
  }
  let guideChannels = [];
  if (location.pathname === '/feed/subscriptions') {
    const guide = document.querySelector('ytd-guide-renderer, #guide');
    if (guide && !window.__subsExpanded) {
      window.__subsExpanded = true;
      for (const more of guide.querySelectorAll('ytd-guide-collapsible-section-entry-renderer a')) more.click();
    }
    const collectGuide = sections => {
      const found = [];
      const seenGuide = new Set();
      for (const section of sections) {
        for (const entry of section.querySelectorAll('ytd-guide-entry-renderer')) {
          const link = entry.querySelector('a#endpoint, a[href]');
          const path = getPath(link);
          if (!path || !/^\\/(?:@|channel\\/|c\\/|user\\/)/.test(path) || seenGuide.has(path)) continue;
          const title = text(entry.querySelector('yt-formatted-string'), 60) || text(link, 60);
          const avatar = image(entry.querySelector('img'));
          if (!title || !avatar) continue;
          seenGuide.add(path);
          found.push({ title, path, avatar });
        }
      }
      return found;
    };
    const sections = guide ? [...guide.querySelectorAll('ytd-guide-section-renderer, ytd-guide-subscriptions-section-renderer')] : [];
    const subsLabel = text(guide?.querySelector('a[href="/feed/subscriptions"]')).toLowerCase();
    const subsSections = sections.filter(section => section.tagName === 'YTD-GUIDE-SUBSCRIPTIONS-SECTION-RENDERER' ||
      (Boolean(subsLabel) && text(section.querySelector('#guide-section-title')).toLowerCase() === subsLabel));
    guideChannels = collectGuide(subsSections);
    if (!guideChannels.length) {
      const mainSection = guide?.querySelector('a[href="/feed/subscriptions"]')?.closest('ytd-guide-section-renderer');
      guideChannels = collectGuide(sections.filter(section => section !== mainSection));
    }
  }
  const authenticated = window.ytcfg?.get?.('LOGGED_IN');
  const signedIn = authenticated === true || (authenticated === undefined &&
    !!document.querySelector('#avatar-btn img, ytm-topbar-menu-button-renderer img'));
  let subscribed = null;
  if (/^\\/(?:@|channel\\/|c\\/|user\\/)/.test(location.pathname)) {
    const subHost = root.querySelector('ytm-subscribe-button-renderer, ytd-subscribe-button-renderer, '
      + 'yt-subscribe-button-view-model, .ytSubscribeButtonViewModelHost');
    if (subHost) {
      const btn = subHost.querySelector('button, tp-yt-paper-button') || subHost;
      const label = ((btn.getAttribute('aria-label') || '') + ' ' + (subHost.innerText || '')).trim();
      subscribed = Boolean(subHost.hasAttribute('subscribed') || subHost.querySelector('[subscribed]')
        || String(btn.className || '').includes('tonal')
        || /已订阅|已訂閱|subscribed|購読済み|구독 중|abonné|abonniert|abonnato|suscrito|подписка оформлена|подписан|subskrybowano|geabonneerd/i.test(label));
    }
  }
  const ready = !search || cards.length > 0 ||
    !!root.querySelector('ytd-background-promo-renderer, ytm-background-promo-renderer');
  const payload = { title: pageTitle, subtitle, description, avatar, signedIn, ready, cards,
    links: search ? [] : links, tabs, guideChannels };
  if (subscribed !== null) payload.subscribed = subscribed;
  return JSON.stringify(payload);
})();
`;

export const SUBSCRIBE_CHANNEL = `
(() => {
${SUB_PRESS}
${SUB_STATE}
${SUB_API}
  const statusKey = '__tdSubStatus';
  if (window[statusKey] === 'ok') { window[statusKey] = ''; window.__tdDomStale = 1; return 'api-ok'; }
  if (window[statusKey] === 'pending') return 'api-pending';
  window.__tdSubTries = (window.__tdSubTries || 0) + 1;
  if (String(window[statusKey] || '').indexOf('error') === 0 && window.__tdSubTries >= 5) return 'api-error:dead';
  if (window.__tdSubTries <= 2 && !window.__tdDomStale) {
    const subscribed = isSubscribed();
    if (subscribed === true) return 'already-subscribed';
    const host = subHost();
    if (!host) return 'no-button';
    press(host.querySelector('button') || host);
    return 'clicked';
  }
  return tdApi('subscribe', statusKey);
})();
`;

export const UNSUBSCRIBE_CHANNEL = `
(() => {
${SUB_PRESS}
${SUB_STATE}
${SUB_API}
  const unsubscribeWords = /unsubscrib|取消订阅|取消訂閱|退订|退訂|登録解除|구독 취소|구독취소|désabonner|abbestellen|отменить подписку|anular suscripción|cancelar suscripción|anular subscrição/i;
  const statusKey = '__tdUnsubStatus';
  if (window[statusKey] === 'ok') { window[statusKey] = ''; window.__tdDomStale = 1; return 'api-ok'; }
  if (window[statusKey] === 'pending') return 'api-pending';
  window.__tdUnsubTries = (window.__tdUnsubTries || 0) + 1;
  if (String(window[statusKey] || '').indexOf('error') === 0 && window.__tdUnsubTries >= 5) return 'api-error:dead';
  if (window.__tdUnsubTries <= 2 && !window.__tdDomStale) {
    const menus = document.querySelectorAll('yt-contextual-sheet-renderer, ytd-popup-container, tp-yt-iron-dropdown, '
      + 'yt-confirm-dialog-renderer, [role="menu"], [role="listbox"], ytd-menu-popup-renderer, tp-yt-paper-listbox, '
      + 'ytd-modal-with-title-and-button-renderer, ytm-bottom-sheet-renderer');
    for (const menu of menus) {
      if (!menu.getClientRects().length) continue;
      for (const item of menu.querySelectorAll('button, [role="menuitem"], [role="option"], ytd-menu-service-item-renderer, '
        + 'yt-list-item-view-model, yt-button-shape, tp-yt-paper-item')) {
        const label = (item.getAttribute('aria-label') || item.innerText || item.textContent || '').trim();
        if (!label || label.length > 80 || !unsubscribeWords.test(label)) continue;
        press(item.querySelector('button') || item);
        return 'confirmed:' + label.slice(0, 12) + '@' + menu.tagName.toLowerCase().slice(0, 24);
      }
    }
    const subscribed = isSubscribed();
    if (subscribed === null) return 'no-button';
    if (subscribed === false) return 'not-subscribed';
    press(subHost().querySelector('button') || subHost());
    return 'menu-opened';
  }
  return tdApi('unsubscribe', statusKey);
})();
`;

export const ADVANCE_NATIVE_BROWSE = `
(() => {
  const root = location.pathname === '/results' ? document.querySelector('ytd-search, ytm-search, ytm-search-page') :
    document.querySelector('ytd-browse:not([hidden]), ytm-browse:not([hidden]), ytm-playlist');
  if (!root) return 'pending';
  const nodes = [...root.querySelectorAll('ytd-continuation-item-renderer, ytm-continuation-item-renderer')]
    .filter(node => !node.closest('[hidden], ytd-rich-shelf-renderer, ytm-horizontal-list-renderer'));
  const last = nodes.at(-1);
  if (last) {
    last.scrollIntoView({block:'center'});
    return 'available';
  }
  const tail = [...root.querySelectorAll('ytd-rich-item-renderer, ytd-playlist-video-renderer, ytm-rich-item-renderer, '
    + 'ytm-compact-video-renderer, ytd-video-renderer, ytd-channel-renderer, ytd-playlist-renderer, yt-lockup-view-model')].at(-1);
  tail?.scrollIntoView({block:'end'});
  window.scrollTo(0, document.scrollingElement?.scrollHeight || document.body.scrollHeight);
  return document.readyState === 'complete' && tail ? 'no-continuation' : 'pending';
})();
`;

export function decodeNativeBrowse(reply: string): BrowseSnapshot | undefined {
  try {
    const decoded = reply.startsWith('"') ? JSON.parse(reply) as string : reply;
    return decoded ? JSON.parse(decoded) as BrowseSnapshot : undefined;
  } catch (_) {
    return undefined;
  }
}
