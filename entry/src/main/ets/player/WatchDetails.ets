import { HomeCard } from '../feed/HomeSnapshot';
import { SUB_API, SUB_PRESS, SUB_STATE } from '../feed/SubscribeScript';

export interface WebComment {
  id: string;
  avatar: string;
  repliesLabel: string;
  liked: boolean;
  disliked: boolean;
  author: string;
  message: string;
  date: string;
  likes: string;
}

export interface RelatedVideo extends HomeCard {}

export interface WatchDetails {
  title: string;
  channel: string;
  channelAvatar: string;
  channelPath: string;
  description: string;
  subscribed: boolean;
  disliked: boolean;
  liveChat: boolean;
  related: RelatedVideo[];
  views: string;
  likes: string;
  liked: boolean;
  videoAspect: number;
  commentCount: string;
  commentNotice: string;
  comments: WebComment[];
  storyboard: string;
}

const WATCH_DOM = `
(() => {
  const videoId = VIDEO_ID;
  if (location.origin !== 'https://www.youtube.com' || location.pathname !== '/watch'
      || new URLSearchParams(location.search).get('v') !== videoId) return '';
  const label = (node, limit = 240) => (node?.innerText || node?.textContent || '').trim().slice(0, limit);
  const visibleButton = selector => {
    const buttons = [...document.querySelectorAll(selector)];
    return buttons.find(button => button.getBoundingClientRect().width > 0) || buttons[0];
  };
  const like = visibleButton('ytd-watch-metadata #top-level-buttons-computed like-button-view-model button')
    || visibleButton('ytd-watch-metadata like-button-view-model button');
  const dislike = visibleButton('ytd-watch-metadata #top-level-buttons-computed dislike-button-view-model button')
    || visibleButton('ytd-watch-metadata dislike-button-view-model button');
  const subscribe = document.querySelector('ytd-watch-metadata ytd-subscribe-button-renderer');
  const subscribeButton = subscribe?.querySelector('button, [role="button"]');
  const subscribed = subscribe?.hasAttribute('subscribed') || Boolean(subscribe?.querySelector('[subscribed]'));
  const avatar = image => {
    const src = image?.currentSrc || image?.src || '';
    return ['https://yt3.googleusercontent.com/', 'https://yt3.ggpht.com/'].some(prefix => src.startsWith(prefix)) ? src : '';
  };
  const signedIn = window.ytcfg?.get?.('LOGGED_IN') === true;
  COMMENT_TOOLS
  SUB_TOOLS
  ACTION
})();
`;

const COMMENT_TOOLS = `
  const commentId = row => {
    const link = row?.querySelector('#published-time-text a')?.href;
    return row?.data?.commentId || (link ? new URL(link).searchParams.get('lc') : '') || '';
  };
  const rootComment = thread => thread.querySelector('#comment, ytd-comment-view-model, ytd-comment-renderer');
  const repliesFor = thread => thread.querySelector('ytd-comment-replies-renderer');
  const replyButton = replies => replies?.querySelector('#more-replies button, #more-replies-sub-thread button');
  const readComment = (row, replies) => ({
    id: commentId(row),
    author: label(row?.querySelector('#author-text')),
    avatar: avatar(row?.querySelector('#author-thumbnail img, #author-avatar img')),
    message: label(row?.querySelector('#content-text'), 4500),
    date: label(row?.querySelector('#published-time-text')),
    likes: label(row?.querySelector('#vote-count-middle')),
    liked: row?.querySelector('#like-button button')?.getAttribute('aria-pressed') === 'true',
    disliked: row?.querySelector('#dislike-button button')?.getAttribute('aria-pressed') === 'true',
    repliesLabel: label(replyButton(replies))
  });
  const readRows = (rows, threads) => {
    const seen = new Set();
    const data = [];
    for (const row of rows) {
      const comment = readComment(threads ? rootComment(row) : row, threads ? repliesFor(row) : undefined);
      if (!comment.id || !comment.message || seen.has(comment.id)) continue;
      seen.add(comment.id);
      data.push(comment);
    }
    return data;
  };
`;

function watchScript(id: string, action: string, subTools: string = ''): string {
  const encoded = JSON.stringify(id);
  return WATCH_DOM.replace('VIDEO_ID', () => encoded).replace('COMMENT_TOOLS', () => COMMENT_TOOLS)
    .replace('SUB_TOOLS', () => subTools).replace('ACTION', () => action);
}

export function readWatchDetails(id: string): string {
  return watchScript(id, `
    const comments = document.querySelector('ytd-watch-flexy ytd-comments#comments');
    const title = label(document.querySelector('ytd-watch-metadata #title h1'))
      || document.querySelector('meta[property="og:title"]')?.content || '';
    const related = [];
    const seen = new Set([videoId]);
    for (const card of document.querySelectorAll('ytd-watch-next-secondary-results-renderer yt-lockup-view-model, '
        + 'ytd-watch-next-secondary-results-renderer ytd-compact-video-renderer')) {
      const link = card.querySelector('a[href^="/watch?"]');
      const id = link && new URL(link.href, location.href).searchParams.get('v');
      const name = label(card.querySelector('.ytLockupMetadataViewModelTitle, #video-title'));
      if (!/^[A-Za-z0-9_-]{11}$/.test(id || '') || !name || seen.has(id)) continue;
      const author = label(card.querySelector('#channel-name, .ytContentMetadataViewModelMetadataText a, '
        + '.ytContentMetadataViewModelMetadataText'));
      const poster = card.querySelector('img[src*="i.ytimg.com/"]');
      const image = poster?.currentSrc || poster?.src || '';
      const fields = [...card.querySelectorAll('.ytContentMetadataViewModelMetadataText, #metadata-line span')];
      const stats = label(fields.find(field => /观看|觀看|views?/i.test(label(field))));
      const duration = label(card.querySelector('yt-thumbnail-overlay-time-status-renderer, .ytThumbnailOverlayBadgeViewModelBadge'), 22);
      related.push({ id, title: name, author, avatar: avatar(card.querySelector('yt-avatar-shape img, #avatar img')),
        stats, image: image.startsWith('https://i.ytimg.com/') ? image : 'https://i.ytimg.com/vi/' + id + '/mqdefault.jpg',
        duration, shorts: false });
      seen.add(id);
      if (related.length >= 12) break;
    }
    const video = document.querySelector('ytd-watch-flexy #movie_player video');
    const count = text => text?.match(/[0-9]+(?:[.,，][0-9]+)*(?:\\s*[万萬亿億KMB])?/i)?.[0] || '';
    const commentCount = label(comments?.querySelector('ytd-comments-header-renderer #count')) ||
      label(document.querySelector('ytd-comments-entry-point-header-renderer #comment-count, ' +
        'ytd-comments-entry-point-header-renderer #count'));
    const owner = document.querySelector('ytd-watch-metadata ytd-video-owner-renderer');
    const initialOwner = window.ytInitialData?.contents?.twoColumnWatchNextResults?.results?.results?.contents
      ?.find(row => row.videoSecondaryInfoRenderer?.owner)?.videoSecondaryInfoRenderer?.owner?.videoOwnerRenderer;
    const publishedAvatar = [...(initialOwner?.thumbnail?.thumbnails || [])]
      .reverse().map(thumb => avatar({src: thumb.url})).find(Boolean) || '';
    const ownerLink = owner?.querySelector('#channel-name a, a[href^="/@"], a[href^="/channel/"]')?.href;
    const ownerPath = ownerLink ? new URL(ownerLink, location.href).pathname :
      initialOwner?.navigationEndpoint?.browseEndpoint?.canonicalBaseUrl ||
      (initialOwner?.navigationEndpoint?.browseEndpoint?.browseId
        ? '/channel/' + initialOwner.navigationEndpoint.browseEndpoint.browseId : '') ||
      (window.ytInitialPlayerResponse?.videoDetails?.channelId
        ? '/channel/' + window.ytInitialPlayerResponse.videoDetails.channelId : '');
    const ownerImage = [...(owner?.querySelectorAll('img') || [])].map(avatar).find(Boolean) || publishedAvatar;
    return JSON.stringify({
      title,
      storyboard: window.ytInitialPlayerResponse?.storyboards?.playerStoryboardSpecRenderer?.spec || '',
      videoAspect: video?.videoWidth && video?.videoHeight ? video.videoWidth / video.videoHeight : 0,
      related,
      channelAvatar: ownerImage,
      channelPath: ownerPath,
      description: label(document.querySelector('ytd-watch-metadata #description-inline-expander #expanded '
        + 'yt-attributed-string, ytd-watch-metadata #description-inline-expander #description, '
        + 'ytd-watch-metadata #description-inline-expander #snippet yt-attributed-string'), 6000)
        || (window.ytInitialPlayerResponse?.videoDetails?.shortDescription || '').slice(0, 6000),
      subscribed: Boolean(subscribed),
      disliked: dislike?.getAttribute('aria-pressed') === 'true',
      liveChat: Boolean(document.querySelector('ytd-live-chat-frame:not([hidden])')),
      channel: label(document.querySelector('ytd-watch-metadata ytd-video-owner-renderer #channel-name')),
      views: label(document.querySelector('ytd-watch-metadata ytd-watch-info-text'))
        || label(document.querySelector('ytd-watch-info-text'))
        || (window.ytInitialPlayerResponse?.videoDetails?.viewCount
          ? Number(window.ytInitialPlayerResponse.videoDetails.viewCount).toLocaleString() : ''),
      likes: count(label(like)) || count(like?.getAttribute('aria-label')),
      liked: like?.getAttribute('aria-pressed') === 'true',
      commentCount: count(commentCount) ? commentCount : '',
      commentNotice: label(comments?.querySelector('ytd-message-renderer #message, ytd-message-renderer #text')),
      comments: readRows(comments?.querySelectorAll('ytd-comment-thread-renderer') || [], true).slice(0, 1)
    });
  `);
}

export function requestWatchComments(id: string): string {
  return watchScript(id, `
    const comments = document.querySelector('ytd-watch-flexy ytd-comments#comments');
    if (!comments) return false;
    comments.scrollIntoView({ block: 'start' });
    return true;
  `);
}

export interface WatchCommentsPage {
  comments: WebComment[];
  hasMore: boolean;
}

export function readWatchComments(id: string, limit: number, requestMore: boolean): string {
  return watchScript(id, `
    const comments = document.querySelector('ytd-watch-flexy ytd-comments#comments');
    if (!comments) return '';
    const section = comments.querySelector('ytd-item-section-renderer#sections');
    const next = section?.querySelector('#contents > ytd-continuation-item-renderer');
    const rows = [...(section || comments).querySelectorAll('ytd-comment-thread-renderer')];
    const parsed = readRows(rows, true);
    const hasMore = parsed.length > ${limit} || Boolean(next);
    if (${requestMore} && parsed.length < ${limit}) {
      if (next) next.scrollIntoView({ block: 'center' });
      else if (!parsed.length) comments.scrollIntoView({ block: 'start' });
    }
    return JSON.stringify({ comments: parsed.slice(0, ${limit}), hasMore });
  `);
}

export function readWatchReplies(id: string, parent: WebComment, limit: number, requestMore: boolean): string {
  return watchScript(id, `
    const thread = [...document.querySelectorAll('ytd-comments#comments ytd-comment-thread-renderer')]
      .find(row => commentId(rootComment(row)) === ${JSON.stringify(parent.id)});
    const replies = thread && repliesFor(thread);
    if (!replies) return '';
    const nodes = replies.querySelectorAll('ytd-comment-view-model, ytd-comment-renderer');
    const parsed = readRows(nodes, false);
    const next = [...replies.querySelectorAll('ytd-continuation-item-renderer')]
      .find(item => item.getClientRects().length && (item.data?.continuationEndpoint || item.querySelector('button')));
    const labelText = ${JSON.stringify(parent.repliesLabel)}.replace(/[,.，]/g, '');
    const advertised = /^[^0-9]*([0-9]+)[^0-9]*$/.exec(labelText);
    const total = advertised ? Number(advertised[1]) : 0;
    if (${requestMore} && parsed.length < ${limit}) {
      if (next && (!total || parsed.length < total)) {
        next.scrollIntoView({ block: 'center' });
        next.querySelector('button')?.click();
      } else if (!parsed.length) {
        (replyButton(replies) || replies.querySelector('#more-replies-sub-thread button'))?.click();
      }
    }
    return JSON.stringify({ comments: parsed.slice(0, ${limit}),
      hasMore: !parsed.length || parsed.length > ${limit} || Boolean(next && (!total || parsed.length < total)) });
  `);
}

export function decodeWatchComments(result: string): WatchCommentsPage | undefined {
  try {
    const text = result.startsWith('"') ? JSON.parse(result) as string : result;
    return text ? JSON.parse(text) as WatchCommentsPage : undefined;
  } catch (_) {
    return undefined;
  }
}

export function watchCommentAction(id: string, commentIdValue: string, action: string): string {
  return watchScript(id, `
    if (!signedIn) return 'sign-in';
    const row = [...document.querySelectorAll('ytd-comments#comments ytd-comment-view-model, '
      + 'ytd-comments#comments ytd-comment-renderer')].find(item => commentId(item) === ${JSON.stringify(commentIdValue)});
    const button = row?.querySelector(${JSON.stringify(action === 'like' ? '#like-button button' : '#dislike-button button')});
    if (!button || button.disabled) return 'unavailable';
    button.click();
    return 'sent';
  `);
}

export function postWatchReply(id: string, commentIdValue: string, message: string): string {
  return watchScript(id, `
    if (!signedIn) return 'sign-in';
    const row = [...document.querySelectorAll('ytd-comments#comments ytd-comment-view-model, '
      + 'ytd-comments#comments ytd-comment-renderer')].find(item => commentId(item) === ${JSON.stringify(commentIdValue)});
    if (!row) return 'unavailable';
    const edit = () => row.querySelector('#reply-dialog [contenteditable="true"], ytd-commentbox [contenteditable="true"]');
    if (!edit()) row.querySelector('#reply-button-end button, #reply-button button')?.click();
    return new Promise(resolve => setTimeout(() => {
      const input = edit();
      if (!input) return resolve('unavailable');
      input.focus();
      const selection = getSelection();
      selection?.selectAllChildren(input);
      if (!document.execCommand('insertText', false, ${JSON.stringify(message)})) return resolve('unavailable');
      setTimeout(() => {
        const button = row.querySelector('ytd-commentbox #submit-button button, #reply-dialog #submit-button button');
        if (!button || button.disabled || button.getAttribute('aria-disabled') === 'true') return resolve('unavailable');
        button.click();
        resolve('sent');
      }, 180);
    }, 250));
  `);
}

export function toggleWatchAction(id: string, action: string): string {
  const target = action === 'subscribe' ? 'subscribeButton' : (action === 'dislike' ? 'dislike' : 'like');
  return watchScript(id, `
    if (!signedIn) return 'sign-in';
    const target = ${target};
    if (!target || target.disabled || (${target === 'subscribeButton'} && subscribed)) return 'unavailable';
    target.click();
    return 'sent';
  `);
}

/** 观看页订阅双向切换：先 DOM 按压（含完整指针事件序列），失败后降级 Innertube API，与频道页同一套方案。 */
export function toggleWatchSubscribe(id: string, subscribe: boolean): string {
  return watchScript(id, `
    if (!signedIn) return 'sign-in';
    const wantSub = ${String(subscribe)};
    const statusKey = '__tdSubStatus';
    if (window[statusKey] === 'ok') { window[statusKey] = ''; window.__tdDomStale = 1; return 'api-ok'; }
    if (window[statusKey] === 'pending') return 'api-pending';
    window.__tdSubTries = (window.__tdSubTries || 0) + 1;
    if (String(window[statusKey] || '').indexOf('error') === 0 && window.__tdSubTries >= 5) return 'api-error:dead';
    if (window.__tdSubTries <= 2 && !window.__tdDomStale) {
      const current = Boolean(subscribed) || isSubscribed() === true;
      if (current === wantSub) return wantSub ? 'already-subscribed' : 'not-subscribed';
      const host = document.querySelector('ytd-watch-metadata ytd-subscribe-button-renderer, '
        + 'ytd-watch-metadata yt-subscribe-button-view-model, ytd-watch-metadata .ytSubscribeButtonViewModelHost')
        || subHost();
      if (!host) return 'no-button';
      press(host.querySelector('button') || host);
      return 'clicked';
    }
    return tdApi(wantSub ? 'subscribe' : 'unsubscribe', statusKey);
  `, SUB_PRESS + SUB_STATE + SUB_API);
}

export function decodeWatchDetails(result: string): WatchDetails | undefined {
  try {
    const text = result.startsWith('"') ? JSON.parse(result) as string : result;
    return text ? JSON.parse(text) as WatchDetails : undefined;
  } catch (_) {
    return undefined;
  }
}
