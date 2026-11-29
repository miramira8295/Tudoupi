import { http } from '@kit.NetworkKit';
import { ProxyHttp } from '../network/ProxyHttp';

const GTX_URL = 'https://translate.googleapis.com/translate_a/single';
const MAX_TEXT_LENGTH = 4800;
const MAX_CACHE_ENTRIES = 400;

const translationCache: Map<string, string> = new Map<string, string>();

export interface GoogleTranslateResult {
  text: string;
  sourceLanguage: string;
}

/** App UI locale (zh-Hans / zh-Hant / en-US / fr-FR ...) → Google Translate target code. */
export function googleLanguageOf(uiLocale: string): string {
  if (uiLocale.startsWith('zh-Hant')) {
    return 'zh-TW';
  }
  if (uiLocale.startsWith('zh')) {
    return 'zh-CN';
  }
  const dash = uiLocale.indexOf('-');
  const primary = dash > 0 ? uiLocale.substring(0, dash) : uiLocale;
  return primary.toLowerCase();
}

/**
 * Google 免费翻译（gtx 端点）。POST 表单提交 q，避免长评论拼入 GET URL；
 * 目标语言检测为与应用语言一致时返回空文本（应用语言的评论不翻译）。
 */
export async function googleTranslate(text: string, target: string): Promise<GoogleTranslateResult> {
  const trimmed = text.trim();
  if (!trimmed || trimmed.length > MAX_TEXT_LENGTH) {
    return { text: '', sourceLanguage: target };
  }
  const key = target + '|' + text;
  const hit = translationCache.get(key);
  if (hit !== undefined) {
    return { text: hit, sourceLanguage: '' };
  }
  const request = http.createHttp();
  try {
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/x-www-form-urlencoded; charset=utf-8',
        'User-Agent': 'Qtube-Translation'
      },
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 10000,
      readTimeout: 15000,
      extraData: 'q=' + encodeURIComponent(text)
    };
    ProxyHttp.applyProxyToOptions(options, GTX_URL);
    const response = await request.request(
      GTX_URL + '?client=gtx&sl=auto&dt=t&tl=' + encodeURIComponent(target), options);
    if (response.responseCode !== 200) {
      throw new Error('gtx http ' + response.responseCode);
    }
    const parsed = parseGtxResponse(response.result as string);
    // 评论已是应用语言（或译文与原文一致）时不展示翻译。
    if (parsed.sourceLanguage === target || parsed.text.trim() === trimmed) {
      rememberTranslation(key, '');
      return { text: '', sourceLanguage: parsed.sourceLanguage };
    }
    rememberTranslation(key, parsed.text);
    return parsed;
  } finally {
    request.destroy();
  }
}

function rememberTranslation(key: string, translated: string): void {
  if (translationCache.size >= MAX_CACHE_ENTRIES) {
    let dropped = 0;
    for (const cached of translationCache.keys()) {
      translationCache.delete(cached);
      if (++dropped >= MAX_CACHE_ENTRIES / 2) {
        break;
      }
    }
  }
  translationCache.set(key, translated);
}

/** gtx returns [[[译文,原文,...], ...], null, "detectedLang", ...]. */
function parseGtxResponse(body: string): GoogleTranslateResult {
  const raw = JSON.parse(body) as Array<Object>;
  const segments = raw.length > 0 ? raw[0] as Array<Array<string>> : [];
  let text = '';
  if (Array.isArray(segments)) {
    for (const segment of segments) {
      if (Array.isArray(segment) && typeof segment[0] === 'string') {
        text += segment[0];
      }
    }
  }
  let sourceLanguage = '';
  if (raw.length > 2 && typeof raw[2] === 'string') {
    sourceLanguage = raw[2] as string;
  }
  return { text, sourceLanguage };
}
