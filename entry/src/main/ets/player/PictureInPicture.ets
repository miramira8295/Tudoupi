export const PIP_ORIGINS: string[] = ['https://www.youtube.com', 'https://www.youtube-nocookie.com'];

export const PIP_FRAME_SCRIPT = `
(() => {
  const host = 'https://com.cex.qtube';
  if (window.parent === window || !location.pathname.startsWith('/embed/')) return;
  if (new URLSearchParams(location.search).get('origin') !== host) return;
  const send = (status, detail = '') => parent.postMessage({ qtubePip: status, detail }, host);
  const videoTypes = new Map();
  const isOtherVideoCodec = type => typeof type === 'string' &&
    (/^video\\/webm(?:\\s*;|\\s*$)/i.test(type) ||
      /(?:^|[\\s,="'])(?:vp0?[89]|av01|av1)(?=[.\\s,"';]|$)/i.test(type));
  const flags = new URLSearchParams(location.hash.slice(1));
  if (flags.has('qtube-avc')) {
    // Narrow the advertised formats for this embed; keep the engine's native AVC checks.
    const mediaSource = window.MediaSource;
    const isTypeSupported = mediaSource?.isTypeSupported;
    if (typeof isTypeSupported === 'function') {
      mediaSource.isTypeSupported = function(type) {
        return !isOtherVideoCodec(type) && isTypeSupported.apply(this, arguments);
      };
    }
    const media = HTMLMediaElement.prototype;
    const canPlayType = media.canPlayType;
    media.canPlayType = function(type) {
      return isOtherVideoCodec(type) ? '' : canPlayType.apply(this, arguments);
    };
    const capabilities = navigator.mediaCapabilities;
    const decodingInfo = capabilities?.decodingInfo;
    if (typeof decodingInfo === 'function') {
      capabilities.decodingInfo = function(config) {
        if (isOtherVideoCodec(config?.video?.contentType)) {
          return Promise.resolve({ supported: false, smooth: false, powerEfficient: false,
            keySystemAccess: null, configuration: config });
        }
        return decodingInfo.apply(this, arguments);
      };
    }
  }
  const reportCodec = () => {
    const avc = [...videoTypes.values()].some(type => /\\bavc[13]\\b/i.test(type));
    if (avc) send('codec', 'avc');
    else if ([...videoTypes.values()].some(type => /\\b(vp09|vp9)\\b/i.test(type))) send('codec', 'vp9');
    else if ([...videoTypes.values()].some(type => /\\b(av01|av1)\\b/i.test(type))) send('codec', 'av1');
    else if ([...videoTypes.values()].some(isOtherVideoCodec)) send('codec', 'other');
  };
  const observeSourceBuffer = (prototype) => {
    if (!prototype || typeof prototype.addSourceBuffer !== 'function') return;
    const add = prototype.addSourceBuffer;
    prototype.addSourceBuffer = function(type) {
      const buffer = add.call(this, type);
      if (/^video\\//i.test(type)) { videoTypes.set(buffer, type); reportCodec(); }
      return buffer;
    };
  };
  observeSourceBuffer(window.MediaSource?.prototype);
  const changeType = window.SourceBuffer?.prototype.changeType;
  if (typeof changeType === 'function') {
    SourceBuffer.prototype.changeType = function(type) {
      changeType.apply(this, arguments);
      if (videoTypes.has(this)) { videoTypes.set(this, type); reportCodec(); }
    };
  }

  const explicitQuality = flags.get('qtube-quality');
  const preferredQuality = explicitQuality || globalThis.qtubePreferredQuality;
  const qualities = ['highres', 'hd2160', 'hd1440', 'hd1080', 'hd720', 'large', 'medium', 'small', 'tiny'];
  let reportedLevels = '';
  let selectedQuality = '';
  function selectQuality() {
    const player = document.getElementById('movie_player');
    const available = player?.getAvailableQualityLevels?.();
    if (!Array.isArray(available)) return;
    const allowed = qualities.filter(level => available.includes(level));
    const report = allowed.join(',');
    if (!report) return;
    if (report !== reportedLevels) {
      reportedLevels = report;
      send('qualities', report);
    }
    if (!preferredQuality || preferredQuality === 'auto') return;
    const targetIndex = qualities.indexOf(preferredQuality);
    if (targetIndex < 0) return;
    // 目标档位不可用时回退到最近的较低档，避免画质请求静默失效。
    const selected = qualities.slice(targetIndex).find(level => allowed.includes(level));
    if (selected && selected !== selectedQuality && typeof player.setPlaybackQualityRange === 'function') {
      try {
        player.setPlaybackQualityRange(selected, selected);
        selectedQuality = selected;
        const start = Number(new URLSearchParams(location.search).get('start'));
        if (explicitQuality && start > 0) {
          player.seekTo?.(start, true);
        }
      } catch (_) {
        // A later media event can retry once the embed is ready.
      }
    }
  }
  addEventListener('loadedmetadata', selectQuality, true);
  addEventListener('canplay', selectQuality, true);
  addEventListener('playing', selectQuality, true);

  let armedUntil = 0;
  let starting = false;
  const request = async () => {
    if (starting || document.pictureInPictureElement) return;
    const video = document.querySelector('video');
    if (!video || !video.readyState || video.paused || !document.pictureInPictureEnabled ||
      video.disablePictureInPicture || typeof video.requestPictureInPicture !== 'function') {
      send('fallback', 'unavailable');
      return;
    }
    if (!videoTypes.size || ![...videoTypes.values()].every(type => /\\b(avc[13]|hvc1|hev1)\\b/i.test(type))) {
      send('fallback', videoTypes.size ? 'codec' : 'unknown-codec');
      return;
    }
    if (!navigator.userActivation?.isActive) {
      armedUntil = Date.now() + 5000;
      send('gesture-needed');
      return;
    }
    starting = true;
    try {
      await video.requestPictureInPicture();
      video.addEventListener('leavepictureinpicture', () => send('left'), { once: true });
      send('entered');
    } catch (error) {
      send('fallback', error.name || 'unavailable');
    } finally {
      starting = false;
    }
  };
  addEventListener('message', e => {
    if (e.origin === host && e.source === parent && e.data?.qtubePip === 'request') request();
  });
  addEventListener('click', e => {
    if (!(e.isTrusted && Date.now() <= armedUntil)) return;
    armedUntil = 0;
    e.preventDefault();
    e.stopImmediatePropagation();
    request();
  }, true);
  send('ready');
})();
`;
