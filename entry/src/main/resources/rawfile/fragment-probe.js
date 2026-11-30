(() => {
  const appOrigin = 'https://com.cex.qtube';
  const rolling = globalThis.qtubeRolling === true;
  const audioRelay = globalThis.qtubeAudioRelay === true;
  const clipPath = '/embed/aqz-KE-bpKQ';
  const testPage = 'http://127.0.0.1:39334/qtube-mse-control.html';
  const isEmbed = path => rolling ? /^\/embed\/[A-Za-z0-9_-]{11}$/.test(path) : path === clipPath;
  const isClip = location.origin === 'https://www.youtube.com' && isEmbed(location.pathname) &&
    parent !== window && new URLSearchParams(location.search).get('origin') === appOrigin;
  const isPlayer = parent === window && (location.href === testPage ||
    (location.origin === appOrigin && location.pathname === '/watch-player'));
  const isWatchSource = parent === window && location.origin === 'https://www.youtube.com' &&
    location.pathname === '/watch' && globalThis.qtubeWatchSource === true;
  if (!isClip && !isPlayer && !isWatchSource) return;

  if (isWatchSource) {
    // The desktop watch page replaces the blocked /embed/ source. Narrow the
    // advertised formats to AVC video + AAC audio and expose the same control
    // surface the embed player page used to provide.
    const params = new URLSearchParams(location.search);
    const isOtherVideoCodec = type => typeof type === 'string' &&
      (/^video\/webm(?:\s*;|\s*$)/i.test(type) ||
        /(?:^|[\s,="'])(?:vp0?[89]|av01|av1)(?=[.\s,"';]|$)/i.test(type));
    const isOtherAudioCodec = type => typeof type === 'string' &&
      (/^audio\/webm/i.test(type) || /^audio\/mp4;[^]*opus/i.test(type));
    const blocked = type => isOtherVideoCodec(type) || isOtherAudioCodec(type);
    const mediaSource = window.MediaSource;
    const isTypeSupported = mediaSource?.isTypeSupported;
    if (typeof isTypeSupported === 'function') {
      mediaSource.isTypeSupported = function(type) {
        return !blocked(type) && isTypeSupported.apply(this, arguments);
      };
    }
    const media = HTMLMediaElement.prototype;
    const canPlayType = media.canPlayType;
    media.canPlayType = function(type) {
      return blocked(type) ? '' : canPlayType.apply(this, arguments);
    };
    const capabilities = navigator.mediaCapabilities;
    const decodingInfo = capabilities?.decodingInfo;
    if (typeof decodingInfo === 'function') {
      capabilities.decodingInfo = function(config) {
        if (blocked(config?.video?.contentType) || blocked(config?.audio?.contentType)) {
          return Promise.resolve({ supported: false, smooth: false, powerEfficient: false,
            keySystemAccess: null, configuration: config });
        }
        return decodingInfo.apply(this, arguments);
      };
    }
    const play = media.play;
    media.play = function() {
      if (this.tagName === 'VIDEO' && typeof this.closest === 'function' && this.closest('#movie_player')) {
        this.muted = true;
      }
      return play.apply(this, arguments);
    };
    window.qtubeRequestedVideoStart = Number(params.get('qtubeStart')) || 0;
    window.qtubeRequestedVideoHeight = Number(params.get('qtubeHeight')) || 0;
    const playerOf = () => document.getElementById('movie_player');
    const adShowing = () => playerOf()?.classList.contains('ad-showing') === true;
    const seekSource = seconds => {
      const player = playerOf();
      if (player && typeof player.seekTo === 'function' && Number.isFinite(seconds)) {
        try { player.seekTo(seconds, true); } catch (_) {}
      }
    };
    let refillTimer;
    window.qtubeRequestMore = (seconds, refill = false) => {
      const player = playerOf();
      if (!player || typeof player.seekTo !== 'function' || !Number.isFinite(seconds)) return;
      seekSource(seconds);
      if (refill) {
        try { player.playVideo(); } catch (_) {}
        clearTimeout(refillTimer);
        refillTimer = setTimeout(() => {
          const current = playerOf();
          if (current && !adShowing()) {
            try { current.pauseVideo(); } catch (_) {}
          }
        }, 1800);
      }
    };
    window.qtubeSeekSourceForQuality = seconds => seekSource(seconds);
    window.qtubeIdleSource = () => {
      const player = playerOf();
      if (player) {
        try { player.pauseVideo(); } catch (_) {}
      }
    };
    window.qtubeCommitBackground = () => {
      window.qtubeIdleSource();
      return true;
    };
    const qualityTokens = ['highres', 'hd2160', 'hd1440', 'hd1080', 'hd720',
      'large', 'medium', 'small', 'tiny'];
    const qualityHeights = [4320, 2160, 1440, 1080, 720, 480, 360, 240, 144];
    const preferredQuality = params.get('qtubeQuality') || globalThis.qtubePreferredQuality || '';
    let selectedQuality = '';
    let qualities = [];
    const selectQuality = () => {
      const player = playerOf();
      if (!player || typeof player.getAvailableQualityLevels !== 'function') return;
      const available = player.getAvailableQualityLevels();
      if (!Array.isArray(available) || !available.length) return;
      const allowed = qualityTokens.filter(level => available.includes(level));
      if (allowed.length && allowed.join(',') !== qualities.join(',')) {
        qualities = allowed;
      }
      if (!preferredQuality || preferredQuality === 'auto') return;
      const index = qualityTokens.indexOf(preferredQuality);
      if (index < 0) return;
      const selected = qualityTokens.slice(index).find(level => available.includes(level));
      if (selected && selected !== selectedQuality && typeof player.setPlaybackQualityRange === 'function') {
        try {
          player.setPlaybackQualityRange(selected, selected);
          selectedQuality = selected;
          const appliedHeight = qualityHeights[qualityTokens.indexOf(selected)];
          // 目标档位不可用时会回退到最近的较低档；同步采集高度，避免滚动采集一直等待而卡死。
          if (window.qtubeRequestedVideoHeight > 0 && window.qtubeRequestedVideoHeight !== appliedHeight) {
            window.qtubeRequestedVideoHeight = appliedHeight;
          }
        } catch (_) {}
      }
    };
    addEventListener('loadedmetadata', selectQuality, true);
    addEventListener('canplay', selectQuality, true);
    addEventListener('playing', selectQuality, true);
    let autoplayStarted = false;
    const autoplayTimer = setInterval(() => {
      const player = playerOf();
      if (!player || typeof player.getPlayerState !== 'function') return;
      const video = document.querySelector('#movie_player video');
      if (video) video.muted = true;
      if (!player.getPlayerResponse?.()?.videoDetails) return;
      const state = player.getPlayerState();
      if (state === 1 || state === 3) autoplayStarted = true;
      if (autoplayStarted) {
        clearInterval(autoplayTimer);
        return;
      }
      try { player.playVideo(); } catch (_) {}
    }, 400);
    let videoError = 0;
    addEventListener('error', event => {
      const target = event.target;
      if (target instanceof HTMLVideoElement && target.closest('#movie_player') && !adShowing()) {
        videoError = target.error?.code || 0;
      }
    }, true);
    window.videoLinkPlayer = {
      state() {
        const player = playerOf();
        const ready = !!(player && typeof player.getPlayerState === 'function' &&
          player.getPlayerResponse?.()?.videoDetails);
        if (ready) selectQuality();
        let error = videoError;
        if (ready && !error) {
          const status = player.getPlayerResponse?.()?.playabilityStatus?.status;
          if (status === 'ERROR' || status === 'LOGIN_REQUIRED') error = 150;
          else if (status === 'UNPLAYABLE' || status === 'LIVE_STREAM_OFFLINE') error = 100;
        }
        return { ready, state: ready ? player.getPlayerState() ?? -1 : -1,
          seconds: ready ? player.getCurrentTime?.() || 0 : 0,
          duration: ready ? player.getDuration?.() || 0 : 0,
          error, rate: ready ? player.getPlaybackRate?.() || 1 : 1,
          rates: ready ? player.getAvailablePlaybackRates?.() || [1] : [1],
          captionSize: -9, qualities, pipReady: false, videoCodec: 'avc',
          pipStatus: '', pipDetail: '', pipSequence: 0 };
      },
      toggle() {
        const player = playerOf();
        if (!player) return false;
        const state = player.getPlayerState?.();
        if (state === 1 || state === 3) player.pauseVideo();
        else player.playVideo();
        return true;
      },
      setPlaying(playing) {
        const player = playerOf();
        if (!player) return false;
        const state = player.getPlayerState?.();
        if (playing && state !== 1 && state !== 3) player.playVideo();
        if (!playing && (state === 1 || state === 3)) player.pauseVideo();
        return true;
      },
      setRate(rate) {
        const player = playerOf();
        if (!player || !(player.getAvailablePlaybackRates?.() || []).includes(rate)) return false;
        player.setPlaybackRate(rate);
        return true;
      },
      seek(seconds) { seekSource(seconds); return true; },
      setCaptionSize() { return false; },
      requestPip() {}
    };
  }

  const limit = 12 * 1024 * 1024;
  const tracks = { audio: [], video: [] };
  const sizes = { audio: 0, video: 0 };
  let stopped = false;

  function stopCapture() {
    stopped = true;
    tracks.audio = [];
    tracks.video = [];
  }

  function accept(kind, bytes) {
    if (stopped || (kind !== 'audio' && kind !== 'video') || !(bytes instanceof ArrayBuffer) ||
        bytes.byteLength === 0) return;
    if (bytes.byteLength >= 8 && ascii(new Uint8Array(bytes), 4) === 'ftyp') {
      tracks[kind] = [];
      sizes[kind] = 0;
    }
    if (sizes[kind] + bytes.byteLength > limit) return;
    tracks[kind].push(new Uint8Array(bytes));
    sizes[kind] += bytes.byteLength;
  }

  function installCapture() {
    const kinds = new WeakMap();
    const source = MediaSource.prototype;
    const sourceBuffer = SourceBuffer.prototype;
    const add = source.addSourceBuffer;
    const append = sourceBuffer.appendBuffer;
    const changeType = sourceBuffer.changeType;
    const kind = type => /^video\/mp4;.*avc[13]/i.test(type) ? 'video' :
      /^audio\/mp4;.*mp4a/i.test(type) ? 'audio' : undefined;

    // Keep both test tracks in ISO BMFF. This runs only in the diagnostic clip.
    if (isClip) {
      const otherAudio = type => /^audio\/webm/i.test(type) || /^audio\/mp4;[^]*opus/i.test(type);
      const isTypeSupported = MediaSource.isTypeSupported;
      MediaSource.isTypeSupported = function(type) {
        return !otherAudio(type) && isTypeSupported.call(this, type);
      };
      const canPlayType = HTMLMediaElement.prototype.canPlayType;
      HTMLMediaElement.prototype.canPlayType = function(type) {
        return otherAudio(type) ? '' : canPlayType.call(this, type);
      };
    }
    source.addSourceBuffer = function(type) {
      const track = add.call(this, type);
      kinds.set(track, kind(type));
      return track;
    };
    if (changeType) {
      sourceBuffer.changeType = function(type) {
        changeType.call(this, type);
        kinds.set(this, kind(type));
      };
    }
    sourceBuffer.appendBuffer = function(data) {
      append.call(this, data);
      const part = kinds.get(this);
      if ((isClip || isWatchSource) && rolling &&
          document.getElementById('movie_player')?.classList.contains('ad-showing')) return;
      if (!part || (audioRelay && part !== 'audio') || stopped || data.byteLength === 0 || data.byteLength > limit) return;
      const view = ArrayBuffer.isView(data) ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength) :
        new Uint8Array(data);
      const bytes = view.slice().buffer;
      if (isClip) parent.postMessage({ qtubeTestTrack: part, bytes }, appOrigin, [bytes]);
      else accept(part, bytes);
    };
  }

  if (isClip || isWatchSource || location.href === testPage) {
    installCapture();
    addEventListener('encrypted', () => {
      stopCapture();
      if (isClip) parent.postMessage({ qtubeEncryptedProbe: true }, appOrigin);
    }, true);
  }
  if (!isPlayer && !isWatchSource) return;
  if (isPlayer) {
    addEventListener('message', event => {
      const frame = document.querySelector('#player');
      if (event.origin !== 'https://www.youtube.com' || !frame || event.source !== frame.contentWindow ||
          !isEmbed(new URL(frame.src).pathname)) return;
      if (event.data?.qtubeEncryptedProbe) stopCapture();
      if (event.data?.qtubeTestTrack) accept(event.data.qtubeTestTrack, event.data.bytes);
    });
  }

  function ascii(bytes, start) {
    return String.fromCharCode(...bytes.subarray(start, start + 4));
  }
  function view(bytes) {
    return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  }
  function concat(parts) {
    const result = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0));
    let offset = 0;
    for (const part of parts) {
      result.set(part, offset);
      offset += part.length;
    }
    return result;
  }
  function box(type, parts) {
    const data = concat([new Uint8Array(8), ...parts]);
    view(data).setUint32(0, data.length);
    for (let n = 0; n < 4; n++) data[4 + n] = type.charCodeAt(n);
    return data;
  }
  function parse(bytes, start = 0, allowPartial = false) {
    const result = [];
    for (let offset = start; offset < bytes.length;) {
      if (bytes.length - offset < 8 && allowPartial) break;
      const size = view(bytes).getUint32(offset);
      if (size < 8) throw Error('Unsupported box size');
      if (offset + size > bytes.length) {
        if (allowPartial) break;
        throw Error('Incomplete box');
      }
      result.push({ type: ascii(bytes, offset + 4), data: bytes.subarray(offset, offset + size) });
      offset += size;
    }
    return result;
  }
  function one(boxes, type) {
    const matches = boxes.filter(item => item.type === type);
    if (matches.length !== 1) throw Error('Expected one ' + type);
    return matches[0].data;
  }
  function children(data) { return parse(data, 8); }
  function setDuration(data, shortOffset, longOffset, ticks) {
    if (!Number.isSafeInteger(ticks) || ticks < 0) throw Error('Invalid media duration');
    if (data[8] === 1) {
      view(data).setBigUint64(longOffset, BigInt(ticks));
    } else {
      if (ticks > 0xffffffff) throw Error('Duration needs a 64-bit box');
      view(data).setUint32(shortOffset, ticks);
    }
  }

  function fragmentDuration(frag, tfhd, trex) {
    const fields = view(tfhd).getUint32(8);
    const defaultDuration = fields & 8 ? view(tfhd).getUint32(16 + (fields & 2 ? 4 : 0)) :
      view(trex).getUint32(20);
    let duration = 0;
    for (const { type, data } of frag) {
      if (type !== 'trun') continue;
      const entries = view(data);
      const flags = entries.getUint32(8);
      const count = entries.getUint32(12);
      if (count > 65536) throw Error('Too many samples in a fragment');
      if (!(flags & 0x100)) {
        duration += count * defaultDuration;
        continue;
      }
      const start = 16 + ((flags & 1) ? 4 : 0) + ((flags & 4) ? 4 : 0);
      const size = 4 + ((flags & 0x200) ? 4 : 0) + ((flags & 0x400) ? 4 : 0) + ((flags & 0x800) ? 4 : 0);
      if (start + count * size > data.length) throw Error('Invalid sample duration table');
      for (let n = 0; n < count; n++) duration += entries.getUint32(start + n * size);
    }
    if (!duration) throw Error('Missing sample duration');
    return duration;
  }

  function setTrackDuration(track, seconds, movieTicks) {
    setDuration(track.clock, 24, 32, Math.ceil(seconds * track.scale));
    setDuration(track.header, 28, 36, movieTicks);
    const edit = children(track.trak).find(item => item.type === 'edts');
    if (edit) {
      const list = one(children(edit.data), 'elst');
      const data = view(list);
      const count = data.getUint32(12);
      const long = list[8] === 1;
      const stride = long ? 20 : 12;
      if (!count || 16 + count * stride > list.length) throw Error('Invalid edit list');
      let remaining = movieTicks;
      for (let n = 0; n < count; n++) {
        const offset = 16 + n * stride;
        const previous = long ? Number(data.getBigUint64(offset)) : data.getUint32(offset);
        const duration = n === count - 1 ? remaining : Math.min(remaining, previous);
        setDuration(list, offset, offset, duration);
        remaining -= duration;
      }
    }
  }

  function readTrack(bytes, id, kind) {
    const stream = parse(bytes, 0, true);
    const init = children(one(stream, 'moov'));
    if (init.some(item => item.type === 'pssh')) throw Error('Encrypted initialization');
    const trak = one(init, 'trak').slice();
    const header = one(children(trak), 'tkhd');
    const idOffset = header[8] === 1 ? 28 : 20;
    const oldId = view(header).getUint32(idOffset);
    view(header).setUint32(idOffset, id);
    const media = children(one(children(trak), 'mdia'));
    const handler = one(media, 'hdlr');
    if (ascii(handler, 16) !== (kind === 'video' ? 'vide' : 'soun')) throw Error('Wrong track type');
    const table = children(one(children(one(media, 'minf')), 'stbl'));
    const description = parse(one(table, 'stsd'), 16);
    if (!description.length || description.some(entry =>
        !(kind === 'video' ? ['avc1', 'avc3'] : ['mp4a']).includes(entry.type))) throw Error('Unsupported sample format');
    const clock = one(media, 'mdhd');
    const scale = view(clock).getUint32(clock[8] === 1 ? 28 : 20);
    if (!scale) throw Error('Missing track time scale');
    const trex = one(children(one(init, 'mvex')), 'trex').slice();
    if (view(trex).getUint32(12) !== oldId) throw Error('Invalid fragment defaults');
    view(trex).setUint32(12, id);
    const parts = [];
    for (let n = 0; n + 1 < stream.length; n++) {
      if (stream[n].type !== 'moof') continue;
      if (stream[n + 1].type !== 'mdat') throw Error('Missing fragment payload');
      const moof = stream[n].data.slice();
      const frag = children(one(children(moof), 'traf'));
      if (frag.some(item => ['senc', 'saiz', 'saio'].includes(item.type))) throw Error('Encrypted media fragment');
      const head = one(frag, 'tfhd');
      if ((view(head).getUint32(8) & 1) !== 0 || view(head).getUint32(12) !== oldId ||
          !frag.some(item => item.type === 'trun' && (view(item.data).getUint32(8) & 1) !== 0)) {
        throw Error('Unsupported sample offsets');
      }
      view(head).setUint32(12, id);
      const tfdt = one(frag, 'tfdt');
      const time = tfdt[8] === 1 ? Number(view(tfdt).getBigUint64(12)) : view(tfdt).getUint32(12);
      if (!Number.isSafeInteger(time)) throw Error('Invalid fragment timestamp');
      const at = time / scale;
      if (!rolling && parts.length && parts[parts.length - 1].at >= at) throw Error('Discontinuous fragment timestamps');
      const end = (time + fragmentDuration(frag, head, trex)) / scale;
      parts.push({ at, end, moof, mdat: stream[n + 1].data,
        offset: stream[n].data.byteOffset - bytes.byteOffset });
      n++;
    }
    if (rolling) parts.sort((left, right) => left.at - right.at);
    const ordered = rolling ? parts.filter((part, index) => !index || part.at !== parts[index - 1].at) : parts;
    return { stream, init, trak, trex, parts: ordered, clock, header, scale, bytes };
  }

  window.qtubeFragmentProbe = {
    state() { return { audioBytes: sizes.audio, videoBytes: sizes.video, stopped, error: this.error || '' }; },
    prepare() {
      if (this.output) return this.output.length;
      if (stopped || !sizes.audio || !sizes.video) return 0;
      try {
        const video = readTrack(concat(tracks.video), 1, 'video');
        const audio = readTrack(concat(tracks.audio), 2, 'audio');
        if (!video.parts.length || !audio.parts.length) return 0;
        const end = Math.min(video.parts[video.parts.length - 1].end, audio.parts[audio.parts.length - 1].end);
        if (end < 20 || video.parts[0].at > 1 || audio.parts[0].at > 1) return 0;
        const mvhd = one(video.init, 'mvhd').slice();
        const movieScale = view(mvhd).getUint32(mvhd[8] === 1 ? 28 : 20);
        if (!movieScale) throw Error('Missing movie time scale');
        const ticks = Math.ceil(end * movieScale);
        setDuration(mvhd, 24, 32, ticks);
        setTrackDuration(video, end, ticks);
        setTrackDuration(audio, end, ticks);
        view(mvhd).setUint32(mvhd.length - 4, 3);
        const duration = new Uint8Array(8);
        view(duration).setUint32(4, ticks);
        const mvex = box('mvex', [box('mehd', [duration]), video.trex, audio.trex]);
        const moov = box('moov', [mvhd, video.trak, audio.trak, mvex]);
        const fragments = [...video.parts, ...audio.parts].filter(part => part.at < end).sort((a, b) => a.at - b.at);
        const result = [one(video.stream, 'ftyp'), moov];
        fragments.forEach((part, index) => {
          view(one(children(part.moof), 'mfhd')).setUint32(12, index + 1);
          result.push(part.moof, part.mdat);
        });
        this.output = concat(result);
        stopCapture();
        this.error = '';
        return this.output.length;
      } catch (error) {
        this.error = String(error.message);
        return 0;
      }
    },
    read(offset, length) { return this.output?.slice(offset, offset + length).buffer; }
  };
  if (!rolling) return;
  let sequence = 0;
  let moofSequence = 1;
  let videoEnd = 0;
  let audioEnd = 0;
  let lastDemand = 0;
  let lastDemandAt = 0;
  let initial = true;
  let packet;
  let done = false;
  let audioStats;
  let audioSegments = 0;
  let qualitySeekAt = 0;
  let qualityWait = "";

  if (audioRelay) {
    addEventListener('message', event => {
      const frame = document.querySelector('#player');
      if (frame && event.source === frame.contentWindow && event.origin === 'https://www.youtube.com' &&
          event.data?.qtubeAudioOnlyStats) audioStats = event.data.qtubeAudioOnlyStats;
    });
  }

  function trimTrack(track, kind, previousEnd) {
    const remaining = track.parts.filter(part => part.end > previousEnd + 0.001);
    const next = remaining.reduce((offset, part) => Math.min(offset, part.offset), Infinity);
    const movie = one(track.stream, 'moov');
    const last = track.stream[track.stream.length - 1];
    const unprocessed = last.data.byteOffset - track.bytes.byteOffset + (last.type === 'moof' ? 0 : last.data.length);
    const offset = Number.isFinite(next) ? next : unprocessed;
    const keep = [one(track.stream, 'ftyp'), movie, track.bytes.subarray(offset),
      ...tracks[kind].slice(track.chunkCount)];
    tracks[kind] = keep;
    sizes[kind] = keep.reduce((total, bytes) => total + bytes.length, 0);
  }

  function makeAudioPacket(duration) {
    const audio = readTrack(concat(tracks.audio), 2, 'audio');
    audio.chunkCount = tracks.audio.length;
    if (initial) {
      if (!audio.parts.length) return;
      audioEnd = audio.parts[0].at;
      const mvhd = one(audio.init, 'mvhd').slice();
      setDuration(mvhd, 24, 32, 0);
      view(mvhd).setUint32(mvhd.length - 4, 3);
      setDuration(audio.header, 28, 36, 0);
      setDuration(audio.clock, 24, 32, 0);
      const trak = box('trak', children(audio.trak).filter(item => item.type !== 'edts').map(item => item.data));
      packet = { init: true, seconds: 0, end: false, timelineStart: audioEnd, bytes: concat([one(audio.stream, 'ftyp'),
        box('moov', [mvhd, trak, box('mvex', [audio.trex])])]) };
      return;
    }
    const parts = audio.parts.filter(part => part.at >= audioEnd - 0.045 && part.end > audioEnd + 0.02);
    const first = parts[0];
    if (!first || first.at > audioEnd + 0.18 || first.end - audioEnd > 20) return;
    view(one(children(first.moof), 'mfhd')).setUint32(12, moofSequence++);
    packet = {init:false, seconds:first.end - audioEnd, end:first.end >= duration - 0.25,
      bytes:concat([first.moof, first.mdat]), cut:first.end, audioCursor:first.end, audio };
  }

  function makePacket(duration) {
    if (packet || stopped || done || !sizes.audio) return;
    if (audioRelay) {
      makeAudioPacket(duration);
      return;
    }
    if (!sizes.video) return;
    if (!initial && duration > 0 && videoEnd >= duration - 0.65 && audioEnd >= duration - 0.65) {
      // IFrame duration may be rounded upward relative to both encoded tracks.
      packet = { finish:true, init:false, seconds:0, end:true, bytes:new Uint8Array(0) };
      return;
    }
    const video = readTrack(concat(tracks.video), 1, 'video');
    const audio = readTrack(concat(tracks.audio), 2, 'audio');
    // The embed can append a low-resolution startup representation before the
    // quality request takes effect. Publish only the requested representation.
    const requestedHeight = window.qtubeRequestedVideoHeight;
    if (requestedHeight > 0) {
      const header = view(video.header);
      const width = header.getUint32(header.byteLength - 8) / 65536;
      const height = header.getUint32(header.byteLength - 4) / 65536;
      const shortSide = Math.min(width, height);
      const longSide = Math.max(width, height);
      const nominalHeight = Math.max(shortSide, longSide * 9 / 16);
      const quality = [4320, 2160, 1440, 1080, 720, 480, 360, 240, 144]
        .find(level => nominalHeight >= level * 0.96);
      if (quality !== requestedHeight) {
        qualityWait = 'capture=' + (quality || 0);
        return;
      }
    }
    video.chunkCount = tracks.video.length;
    audio.chunkCount = tracks.audio.length;
    if (initial) {
      if (!video.parts.length || !audio.parts.length) return;
      const target = window.qtubeRequestedVideoStart;
      if (requestedHeight > 0 && target >= 0 &&
          (video.parts[0].at > target + 0.35 || audio.parts[0].at > target + 0.35)) {
        if (Date.now() - qualitySeekAt >= 6000) {
          qualitySeekAt = Date.now();
          window.qtubeSeekSourceForQuality?.(Math.max(0, target - 12));
        }
        qualityWait = 'capture begins at ' + Math.round(video.parts[0].at) + '/' + Math.round(audio.parts[0].at);
        return;
      }
      qualityWait = '';
      videoEnd = video.parts[0].at;
      audioEnd = audio.parts[0].at;
      const mvhd = one(video.init, 'mvhd').slice();
      if (window.qtubeFileDownload && (videoEnd > 0.3 || audioEnd > 0.3)) return;
      setDuration(mvhd, 24, 32, 0);
      view(mvhd).setUint32(mvhd.length - 4, 3);
      for (const track of [video, audio]) {
        setDuration(track.header, 28, 36, 0);
        setDuration(track.clock, 24, 32, 0);
        track.trak = box('trak', children(track.trak).filter(item => item.type !== 'edts').map(item => item.data));
      }
      packet = { init: true, seconds: 0, end: false, timelineStart: videoEnd, bytes: concat([one(video.stream, 'ftyp'),
        box('moov', [mvhd, video.trak, audio.trak, box('mvex', [video.trex, audio.trex])])]) };
      return;
    }

    const nextVideo = video.parts.filter(part => part.at >= videoEnd - 0.035 && part.end > videoEnd + 0.02);
    const nextAudio = audio.parts.filter(part => part.at >= audioEnd - 0.045 && part.end > audioEnd + 0.02);
    if (!nextVideo.length || nextVideo[0].at > videoEnd + 0.14) return;
    const audioAvailable = Math.max(audioEnd, nextAudio[nextAudio.length - 1]?.end ?? 0);
    const videoGroup = [];
    for (const part of nextVideo) {
      if (videoGroup.length && part.end - nextVideo[0].at > 8) break;
      if (part.end - nextVideo[0].at > 19 || part.end > audioAvailable + 0.2) break;
      if (videoGroup.length && part.at > videoGroup[videoGroup.length - 1].end + 0.14) break;
      videoGroup.push(part);
      if (part.end - nextVideo[0].at >= 4) break;
    }
    if (!videoGroup.length) return;
    const cut = videoGroup[videoGroup.length - 1].end;
    const audioGroup = [];
    let audioCursor = audioEnd;
    for (const part of nextAudio) {
      if (part.at >= cut || part.at > audioCursor + 0.14) break;
      audioGroup.push(part);
      audioCursor = part.end;
    }
    if (audioCursor + 0.2 < cut) return;
    const ordered = [...videoGroup, ...audioGroup].sort((a, b) => a.at - b.at);
    const bytes = [];
    for (const part of ordered) {
      view(one(children(part.moof), 'mfhd')).setUint32(12, moofSequence++);
      bytes.push(part.moof, part.mdat);
    }
    const finished = Number.isFinite(duration) && duration > 0 && cut >= duration - 0.3;
    packet = {init:false, seconds:cut - videoEnd, end:finished, bytes:concat(bytes),
      cut, audioCursor, video, audio, videoGap:videoGroup[0].at - videoEnd,
      audioGap:audioGroup.length ? audioGroup[0].at - audioEnd : 0 };
  }

  window.qtubeRollingProbe = {
    restart(seconds) {
      if (stopped) return;
      // Keep the initialization boxes and the data collected around the resumed playhead.
      for (const kind of ['video', 'audio']) {
        if (!sizes[kind]) continue;
        try {
          const track = readTrack(concat(tracks[kind]), kind === 'video' ? 1 : 2, kind);
          track.chunkCount = tracks[kind].length;
          trimTrack(track, kind, Math.max(0, seconds - 3));
        } catch (_) {
          // A new initialization segment can still arrive from the embed.
        }
      }
      initial = true;
      done = false;
      packet = undefined;
      lastDemand = 0;
      lastDemandAt = 0;
    },
    state() { return { videoEnd, audioEnd, lastDemand, sequence, done, audioStats, audioSegments, qualityWait, error: this.error || '' }; },
    next(duration) {
      try {
        makePacket(duration);
        this.error = '';
        return packet ? [packet.bytes.length, packet.seconds, packet.init, packet.end,
          !packet.init && !packet.finish && !packet.video, packet.timelineStart || 0,
          packet.videoGap || 0, packet.audioGap || 0] : [];
      } catch (error) {
        this.error = String(error.message);
        return [];
      }
    },
    read(offset, length) { return packet?.bytes.slice(offset, offset + length).buffer; },
    commit() {
      if (!packet) return;
      if (packet.finish) {
        done = true;
      } else if (packet.init) {
        initial = false;
      } else {
        videoEnd = packet.cut;
        audioEnd = packet.audioCursor;
        if (packet.video) trimTrack(packet.video, 'video', videoEnd);
        else audioSegments++;
        trimTrack(packet.audio, 'audio', audioEnd);
        sequence++;
        done = packet.end;
      }
      packet = undefined;
    },
    requestMore(nativeTime, duration) {
      const backgroundAudio = audioRelay && document.hidden;
      const lead = audioRelay && !backgroundAudio ? 13 : 46;
      const bufferedEnd = backgroundAudio ? Math.max(videoEnd, audioEnd) : videoEnd;
      if (stopped || done || bufferedEnd - nativeTime > lead || !duration || bufferedEnd >= duration - 0.12) return;
      if (Date.now() - lastDemandAt < (lastDemand === bufferedEnd ? 6900 : 2500)) return;
      lastDemand = bufferedEnd;
      lastDemandAt = Date.now();
      const target = Math.min(duration - 0.12, bufferedEnd + 0.16);
      if (backgroundAudio) {
        document.querySelector('#player')?.contentWindow?.postMessage(
          { qtubeAudioOnly:true, targetMs:Math.round(target * 1000), nearEnd:duration - bufferedEnd < 25 }, 'https://www.youtube.com');
      }
      window.qtubeRequestMore?.(target, !audioRelay && bufferedEnd - nativeTime <= 14);
    }
  };

})();
