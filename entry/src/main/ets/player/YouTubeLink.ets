import { url } from '@kit.ArkTS';

export const TEST_LINK: string = 'https://www.youtube.com/watch?v=aqz-KE-bpKQ';
export const EMBED_ORIGIN: string = 'https://www.youtube.com';
const VIDEO_ID: RegExp = /^[A-Za-z0-9_-]{11}$/;
const YOUTUBE_HOSTS: string[] = ['youtube.com', 'www.youtube.com', 'm.youtube.com', 'music.youtube.com'];
const EMBED_HOSTS: string[] = ['youtube-nocookie.com', 'www.youtube-nocookie.com'];

export function parseVideoId(input: string): string | undefined {
  const text = input.trim();
  if (VIDEO_ID.test(text)) {
    return text;
  }
  try {
    const link = url.URL.parseURL(/^https?:\/\//i.test(text) ? text : 'https://' + text);
    if ((link.protocol !== 'https:' && link.protocol !== 'http:') || link.username || link.password || link.port) {
      return undefined;
    }
    const segments = link.pathname.split('/').filter(segment => segment.length > 0);
    let id: string | null | undefined;
    if (link.hostname === 'youtu.be' && segments.length === 1) {
      id = segments[0];
    } else if (YOUTUBE_HOSTS.includes(link.hostname) && link.pathname === '/watch') {
      id = link.params.get('v');
    } else if (segments.length === 2 &&
      ((YOUTUBE_HOSTS.includes(link.hostname) && ['embed', 'shorts', 'live'].includes(segments[0])) ||
      (EMBED_HOSTS.includes(link.hostname) && segments[0] === 'embed'))) {
      id = segments[1];
    }
    return id && VIDEO_ID.test(id) ? id : undefined;
  } catch (_) {
    return undefined;
  }
}
