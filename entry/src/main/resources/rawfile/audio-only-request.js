// Clear-audio transport experiment. Request fields match the googlevideo project's
// VideoPlaybackAbrRequest and ClientAbrState schemas (LuanRT/googlevideo, MIT).
(() => {
  if (location.origin !== 'https://www.youtube.com' || parent === window ||
      !/^\/embed\/[A-Za-z0-9_-]{11}$/.test(location.pathname) ||
      new URLSearchParams(location.search).get('origin') !== 'https://com.cex.tudoupi') return;

  const app = 'https://com.cex.tudoupi';
  const fetchMedia = window.fetch.bind(window);
  let enabled = false;
  let audioRequests = 0;
  let rejected = 0;
  let diagnostics = '';
  let status = 0;
  let targetMs = 0;
  let transferred = 0;
  let template;
  let supplementalRequests = 0;
  let supplementInFlight = false;
  const seen = new Set();

  function fields(bytes) {
    let cursor = 0;
    function readVarint() {
      let result = 0;
      for (let factor = 1, count = 0; count < 10 && cursor < bytes.length; count++, factor *= 128) {
        const n = bytes[cursor++];
        result += (n & 127) * factor;
        if (!(n & 128)) return result;
      }
      throw Error('Incomplete protobuf varint');
    }
    const list = [];
    while (cursor < bytes.length) {
      const start = cursor;
      const key = readVarint();
      const tag = Math.floor(key / 8), wire = key & 7;
      let data;
      let value;
      if (wire === 0) value = readVarint();
      else if (wire === 1) cursor += 8;
      else if (wire === 5) cursor += 4;
      else if (wire === 2) {
        const length = readVarint();
        data = bytes.subarray(cursor, cursor + length);
        cursor += length;
      } else throw Error('Unsupported protobuf wire type');
      if (!tag || cursor > bytes.length) throw Error('Invalid protobuf field');
      list.push({ tag, wire, data, value, raw: bytes.subarray(start, cursor) });
    }
    return list;
  }

  function combine(parts) {
    const result = new Uint8Array(parts.reduce((n, part) => n + part.length, 0));
    let offset = 0;
    for (const part of parts) {
      result.set(part, offset);
      offset += part.length;
    }
    return result;
  }

  function integer(n) {
    const result = [];
    while (n >= 128) {
      result.push((n % 128) + 128);
      n = Math.floor(n / 128);
    }
    return Uint8Array.of(...result, n);
  }

  const itag = bytes => bytes ? fields(bytes).find(item => item.tag === 1 && item.wire === 0)?.value : undefined;
  const packed = (tag, bytes) => [integer(tag * 8 + 2), integer(bytes.length), bytes];
  function makeAudioOnly(bytes, position = targetMs, resetBuffer = false) {
    const message = fields(bytes);
    diagnostics = 'fields:' + message.map(item => item.tag).join(',');
    const requested = message.filter(item => item.tag === 16 && item.data);
    const audio = new Set(requested.map(item => itag(item.data)).filter(Boolean));
    const profile = message.find(item => item.tag === 1 && item.data)?.data;
    const extra = [];
    if (!audio.size) {
      const response = document.getElementById('movie_player')?.getPlayerResponse?.();
      const format = response?.streamingData?.adaptiveFormats?.find(item => /^audio\/mp4/.test(item.mimeType || ''));
      const formatId = Number(format?.itag);
      if (!Number.isInteger(formatId) || formatId <= 0) throw Error('Audio selection unavailable');
      audio.add(formatId);
      const known = message.find(item => item.tag === 2 && itag(item.data) === formatId)?.data;
      const lastModified = Number(format.lastModified);
      const fallback = combine([Uint8Array.of(8), integer(formatId),
        ...(Number.isSafeInteger(lastModified) && lastModified > 0 ? [Uint8Array.of(16), integer(lastModified)] : [])]);
      extra.push(...packed(16, known || fallback));
    }
    const state = combine([...(profile ? fields(profile) : [])
      .filter(item => item.tag !== 40 && (!position || item.tag !== 28)).map(item => item.raw),
      Uint8Array.of(0xc0, 0x02, 1), ...(position ? [integer(28 * 8), integer(position)] : [])]);
    const body = combine([...packed(1, state), ...message.flatMap(item => {
      if (item.tag === 1 || item.tag === 17 || item.tag === 22 || (position && item.tag === 4)) return [];
      if (item.tag === 2 && !audio.has(itag(item.data))) return [];
      if (item.tag === 3 && (resetBuffer || (item.data && !audio.has(itag(fields(item.data).find(field => field.tag === 1)?.data))))) return [];
      return [item.raw];
    }), ...extra, ...(position ? [integer(4 * 8), integer(position)] : [])]);
    return { body, audio };
  }

  function umpInteger(bytes, offset) {
    const first = bytes[offset];
    const width = first < 128 ? 1 : first < 192 ? 2 : first < 224 ? 3 : first < 240 ? 4 : 5;
    if (offset + width > bytes.length) throw Error('Truncated media envelope');
    if (width === 1) return [first, offset + 1];
    if (width === 5) return [new DataView(bytes.buffer, bytes.byteOffset + offset + 1, 4).getUint32(0, true), offset + 5];
    let value = first & (255 >> width);
    for (let n = 1; n < width; n++) value += bytes[offset + n] * 2 ** (8 - width + 8 * (n - 1));
    return [value, offset + width];
  }

  async function readAudio(response, wanted) {
    const reader = response.body?.getReader();
    if (!reader) return;
    const chunks = [];
    let total = 0;
    try {
      for (;;) {
        const part = await reader.read();
        if (part.done) break;
        total += part.value.length;
        if (total > 3 * 1024 * 1024) {
          reader.cancel().catch(() => {});
          return;
        }
        chunks.push(part.value);
      }
    } finally {
      reader.releaseLock();
    }
    const bytes = combine(chunks);
    const media = new Map();
    const id = location.pathname.slice('/embed/'.length);
    const decoder = new TextDecoder();
    for (let i = 0; i < bytes.length;) {
      const [tag, lengthAt] = umpInteger(bytes, i);
      const [length, begin] = umpInteger(bytes, lengthAt);
      const end = begin + length;
      if (end > bytes.length) break;
      const part = bytes.subarray(begin, end);
      i = end;
      if (tag === 20) {
        const header = fields(part);
        const value = key => header.find(field => field.tag === key);
        const number = value(1)?.value;
        if (number !== undefined) media.delete(number);
        const source = value(2)?.data;
        const format = value(3)?.value ?? itag(value(13)?.data);
        const segment = value(9)?.value;
        const key = format + ':' + segment;
        if (number === undefined || !source || decoder.decode(source) !== id || !wanted.has(format) ||
            value(8)?.value || value(17)?.value || !Number.isInteger(segment) || seen.has(key)) continue;
        media.set(number, { key, chunks: [], size: 0, expected: value(14)?.value });
      } else if ((tag === 21 || tag === 22) && part.length) {
        const item = media.get(part[0]);
        if (!item) continue;
        if (tag === 21) {
          item.chunks.push(part.subarray(1));
          item.size += part.length - 1;
        } else {
          media.delete(part[0]);
          if (!item.size || (item.expected && item.expected !== item.size) || !document.hidden) continue;
          const data = combine(item.chunks).buffer;
          seen.add(item.key);
          if (seen.size > 120) seen.delete(seen.values().next().value);
          transferred++;
          parent.postMessage({ appTestTrack: 'audio', bytes: data }, app, [data]);
        }
      }
    }
  }

  function publishStats(reason) {
    parent.postMessage({ appAudioOnlyStats: { audioRequests, rejected, diagnostics, status, transferred, supplementalRequests, reason } }, app);
  }

  async function sourceBody(input, options) {
    const body = options?.body;
    if (ArrayBuffer.isView(body)) return new Uint8Array(body.buffer, body.byteOffset, body.byteLength);
    if (body instanceof ArrayBuffer) return new Uint8Array(body);
    if (body instanceof Blob) return new Uint8Array(await body.arrayBuffer());
    const request = input instanceof Request ? input.clone() : input;
    return new Uint8Array(await new Request(request, options).arrayBuffer());
  }

  async function recoverTail(position) {
    if (!template || supplementInFlight || !document.hidden || !position) return;
    supplementInFlight = true;
    try {
      const { body, audio } = makeAudioOnly(template.bytes, Math.max(1, position - 300), true);
      const url = new URL(template.url);
      const signed = (url.searchParams.get('sparams') || '').split(',');
      if (url.searchParams.has('rn') && !signed.includes('rn')) {
        const initial = Number(url.searchParams.get('rn'));
        if (Number.isSafeInteger(initial)) url.searchParams.set('rn', String(initial + 100 + supplementalRequests));
      }
      supplementalRequests++;
      const options = { ...template.options, method: 'POST', body };
      delete options.signal;
      const response = await fetchMedia(url.href, options);
      status = response.status;
      if (response.ok) await readAudio(response, audio);
      publishStats();
    } catch (_) {
      publishStats('tail-request');
    } finally {
      supplementInFlight = false;
    }
  }

  addEventListener('message', event => {
    if (event.origin === app && event.source === parent && event.data?.appAudioOnly === true) {
      enabled = true;
      const ms = Number(event.data.targetMs);
      targetMs = Number.isSafeInteger(ms) && ms > 0 ? ms : targetMs;
      if (event.data.nearEnd === true) recoverTail(targetMs);
    }
  });

  window.fetch = function(input, options) {
    if (!enabled || !document.hidden || document.getElementById('movie_player')?.classList.contains('ad-showing')) {
      return fetchMedia(input, options);
    }
    let url;
    try { url = new URL(input instanceof Request ? input.url : input, location.href); }
    catch (_) { return fetchMedia(input, options); }
    const method = (options?.method || (input instanceof Request ? input.method : 'GET')).toUpperCase();
    if (method !== 'POST' || url.protocol !== 'https:' || !url.hostname.endsWith('.googlevideo.com') ||
        url.pathname !== '/videoplayback' || url.searchParams.get('sabr') !== '1') {
      return fetchMedia(input, options);
    }
    return (async () => {
      try {
        diagnostics = 'body:' + (options?.body?.constructor?.name || 'Request');
        const bytes = await sourceBody(input, options);
        const requestOptions = input instanceof Request ? {
          credentials: input.credentials, headers: input.headers, mode: input.mode,
          cache: input.cache, redirect: input.redirect, referrerPolicy: input.referrerPolicy, ...options
        } : options;
        template = { url: url.href, options: requestOptions, bytes };
        const { body, audio } = makeAudioOnly(bytes);
        audioRequests++;
        publishStats();
        const response = await fetchMedia(input, { ...options, body });
        status = response.status;
        publishStats();
        if (response.ok && response.body) {
          readAudio(response.clone(), audio).then(() => publishStats()).catch(() => publishStats('media-envelope'));
        }
        return response;
      } catch (error) {
        rejected++;
        const reason = ['Incomplete protobuf varint', 'Unsupported protobuf wire type', 'Invalid protobuf field',
          'Audio selection unavailable'].includes(error.message) ? error.message : error.name;
        publishStats(reason);
        throw new TypeError('Audio-only request unavailable');
      }
    })();
  };
})();
