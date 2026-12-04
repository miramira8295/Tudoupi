import { MpvPlayerController, MediaStatus, PlaybackState, probeVideoSuperResolution } from '@yourpipe/libmpv-napi';
import { hilog, recordNativeDiagLog } from '../utils/AppHilog';
import { image } from '@kit.ImageKit';
import { BackgroundPlayback } from './BackgroundPlayback';
import { HdrSupport } from './HdrSupport';

const TAG = 'MpvPlayer';

// 原生诊断日志桥接只需安装一次（进程级 listener）；多次创建播放器时复用。
let nativeDiagListenerInstalled = false;

function installNativeDiagListener(): void {
  if (nativeDiagListenerInstalled) {
    return;
  }
  nativeDiagListenerInstalled = true;
  try {
    MpvPlayerController.setDiagLogListener((line: string): void => {
      recordNativeDiagLog(line);
    });
  } catch (_) {
    // 原生桥不可用时静默跳过，日志导出仅缺 native 段。
  }
}

function isPrivateDownload(url: string): boolean {
  if (!url.startsWith('/data/storage/') || url.includes('/../')) {
    return false;
  }
  const folder = '/files/downloads/';
  const offset = url.lastIndexOf(folder);
  if (offset < 0) {
    return false;
  }
  const name = url.substring(offset + folder.length);
  if (name.length !== 15 || name.substring(11) !== '.mp4') {
    return false;
  }
  const id = name.substring(0, 11);
  for (let i = 0; i < id.length; i++) {
    const c = id.charAt(i);
    const allowed = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c === '_' || c === '-';
    if (!allowed) {
      return false;
    }
  }
  return true;
}

export class MpvControlPlayer {
  private controller: MpvPlayerController;
  private timer: number;
  private active: boolean = false;
  private failed: boolean = false;
  private playing: boolean = false;
  private wantsPlay: boolean;
  private clock: number;
  private lastLog: number = -3;
  private height: number = 0;
  private aspect: number = 0;
  private cover: boolean = false;
  private surfaceWidth: number = 0;
  private surfaceHeight: number = 0;
  private lastTickAt: number = 0;
  private lastTickPosition: number = 0;
  private started: boolean = false;
  private ended: boolean = false;
  private rateValue: number = 1;
  private base: number;
  private background?: BackgroundPlayback;
  private title: string = 'Tudoupi';
  private cacheSec: number = 0;
  private speedBps: number = 0;
  private bitrateBps: number = 0;
  private fpsValue: number = 0;
  private widthPx: number = 0;
  private droppedCount: number = 0;
  private decoderName: string = '';
  private formatName: string = '';
  private sourceGammaName: string = '';
  private sourcePrimariesName: string = '';
  private targetGammaName: string = '';
  private srSupported: boolean = false;
  private srWanted: boolean = false;
  private srEngaged: boolean = false;
  private onStarted?: () => void;
  private onCompleted?: () => void;
  private onFailure?: () => void;

  constructor(url: string, surfaceId: string, autoplay: boolean, base: number,
    start: number, width: number, height: number, background?: BackgroundPlayback, startPaused?: boolean,
    audioUrl?: string) {
    this.base = base;
    this.background = background;
    this.surfaceWidth = width;
    this.surfaceHeight = height;
    this.wantsPlay = autoplay;
    this.clock = base;
    this.controller = new MpvPlayerController();
    installNativeDiagListener();
    const allowed = surfaceId.length > 0 &&
      (url.startsWith('http://127.0.0.1:') || isPrivateDownload(url));
    if (allowed) {
      this.active = true;
      this.controller.setVideoSurfaceId(surfaceId);
      if (width > 0 && height > 0) {
        this.controller.setVideoSurfaceSize(width, height);
      }
      this.controller.setProperty('pause', autoplay && startPaused !== true ? 'no' : 'yes');
      const hwdecOnly = AppStorage.get<boolean>('hwdecEnabled') !== false;
      // 仅硬解模式与自动模式均优先启用 ohcodec 零拷贝硬解（并兼容 ohcodec-copy）；自动模式下由画质列表
      // 放开 VP9/AV1，遇到本机无硬解的编码时 libmpv 会自动无缝回退软解。
      this.controller.setProperty('hwdec', 'ohcodec,ohcodec-copy');
      this.controller.setProperty('hr-seek', 'yes');
      this.controller.setProperty('hr-seek-demuxer-offset', '7');
      this.controller.setProperty('demuxer-readahead-secs', '12');
      this.controller.setProperty('demuxer-lavf-o', 'live_start_index=0');
      if (audioUrl && audioUrl.startsWith('http://127.0.0.1:')) {
        this.controller.setProperty('audio-file', audioUrl);
      }
      this.controller.setStatsObservationEnabled(true);
      // 华为超分（VPE 细节增强）：设备支持且用户开启时接入链路（硬解/软解均放开），
      // 不支持机型与 HDR 片源静默回退直连渲染。
      this.srSupported = probeVideoSuperResolution();
      this.srWanted = this.srSupported && AppStorage.get<boolean>('srEnabled') !== false;
      if (this.srWanted) {
        this.srEngaged = true;
        this.controller.setSuperResolutionEnabled(true);
      }
      this.controller.setMedia(url, Math.max(0, Math.round((start - base) * 1000)));
      hilog.info(0, TAG, 'Starting libmpv bridge, hwdec %{public}s, super resolution %{public}s',
        hwdecOnly ? 'hw-only' : 'auto(hw-first)',
        this.srWanted ? 'wanted' : 'off');
    } else {
      this.failed = true;
      hilog.error(0, TAG, 'Rejected playback source');
    }
    this.timer = setInterval(() => this.poll(), 150);
  }

  private poll(): void {
    if (this.failed || !this.active) {
      this.release();
      this.onFailure?.();
      return;
    }
    const status = this.controller.getMediaStatus();
    if ((status & MediaStatus.Invalid) !== 0) {
      hilog.error(0, TAG, 'Native engine entered invalid state');
      this.release();
      this.onFailure?.();
      return;
    }
    const heightPx = parseInt(this.controller.getProperty('height'));
    if (heightPx > 0) {
      this.height = heightPx;
    }
    const widthPx = parseInt(this.controller.getProperty('width'));
    if (widthPx > 0) {
      this.widthPx = widthPx;
      if (this.height > 0) {
        this.aspect = widthPx / this.height;
      }
    }
    this.cacheSec = parseFloat(this.controller.getProperty('demuxer-cache-duration')) || 0;
    this.speedBps = parseInt(this.controller.getProperty('cache-speed')) || 0;
    this.bitrateBps = parseInt(this.controller.getProperty('video-bitrate')) || 0;
    this.fpsValue = parseFloat(this.controller.getProperty('container-fps')) || 0;
    this.droppedCount = parseInt(this.controller.getProperty('frame-drop-count')) || 0;
    this.decoderName = this.controller.getProperty('hwdec-current');
    this.formatName = this.controller.getProperty('video-format');
    // HDR 检测：源传递函数（video-params/gamma）、源色域（primaries）、
    // 实际渲染目标传递函数（video-target-params/gamma，外部参数路径下为
    // vo_ohos 打 HDR 标签后的 PQ/HLG；属性缺失时为空串）。
    this.sourceGammaName = this.controller.getProperty('video-params/gamma');
    this.sourcePrimariesName = this.controller.getProperty('video-params/primaries');
    this.targetGammaName = this.controller.getProperty('video-target-params/gamma');
    // 华为超分门控：HDR 片源经 VPE 链路会丢失 HDR 送显标签；软解（hwdec-current === 'no'，
    // 如无 AV1/VP9 硬解的机型播高分辨率）经 VPE 会不出画面；两者均自动停用，回到硬解 SDR 自动恢复。
    const softDecode = this.decoderName === 'no';
    const srEffective = this.srWanted && !softDecode && !HdrSupport.isHdrTransfer(this.sourceGammaName);
    if (srEffective !== this.srEngaged) {
      this.srEngaged = srEffective;
      this.controller.setSuperResolutionEnabled(srEffective);
      hilog.info(0, TAG, 'Super resolution %{public}s, source gamma %{public}s, hwdec %{public}s',
        srEffective ? 'engaged' : 'released', this.sourceGammaName, this.decoderName);
    }
    if ((status & MediaStatus.End) !== 0) {
      if (!this.ended) {
        this.ended = true;
        this.playing = false;
        this.onCompleted?.();
      }
      return;
    }
    this.ended = false;
    const buffering = (status & MediaStatus.Buffering) !== 0;
    const outputReady = (status & MediaStatus.Prepared) !== 0 && (status & MediaStatus.Buffered) !== 0 &&
      (status & MediaStatus.Stalled) === 0 && !buffering;
    if (!outputReady && !this.started) {
      return;
    }
    const position = this.controller.getPosition() / 1000;
    const paused = this.controller.getState() === PlaybackState.Paused;
    this.clock = this.base + position;
    this.playing = !paused && !buffering;
    if (this.playing) {
      const now = Date.now();
      const mediaDelta = (position - this.lastTickPosition) * 1000;
      if (this.lastTickAt && mediaDelta - (now - this.lastTickAt) > 500) {
        hilog.warn(0, TAG, 'Playback clock jumped at %{public}d ms by %{public}d ms',
          Math.round(this.clock * 1000), Math.round(mediaDelta));
      }
      this.lastTickAt = now;
      this.lastTickPosition = position;
    } else {
      this.lastTickAt = 0;
    }
    if (!this.started) {
      this.started = true;
      this.background?.update(this.wantsPlay, this.title);
      this.background?.confirmPlayback();
      this.onStarted?.();
    }
    this.background?.reportTimeline(this.clock);
    if (this.clock - this.lastLog >= 3) {
      this.lastLog = this.clock;
      // 帧计数诊断（原始字符串，空串=属性不支持，'0'=无帧）：displayed 攀升说明 mpv 持续
      // 向（VPE 输入/显示）surface 送帧，黑屏瓶颈在 VPE 侧；恒为 '0' 则 VO 首帧未呈现。
      const displayedFrames = this.controller.getProperty('displayed-frame-count');
      const decodedFrames = this.controller.getProperty('decoded-frame-count');
      const voName = this.controller.getProperty('current-vo');
      const gpuContext = this.controller.getProperty('current-gpu-context');
      hilog.info(0, TAG,
        'Position %{public}d ms, displayed %{public}s, decoded %{public}s, dropped %{public}d, vo %{public}s/%{public}s, hwdec %{public}s',
        Math.round(this.clock * 1000), displayedFrames, decodedFrames, this.droppedCount, voName,
        gpuContext, this.decoderName);
    }
  }

  setStartHandler(handler: () => void): void {
    this.onStarted = handler;
  }

  setCompletionHandler(handler: () => void): void {
    this.onCompleted = handler;
  }

  setFailureHandler(handler: () => void): void {
    this.onFailure = handler;
  }

  setBackgroundPlayback(background?: BackgroundPlayback): void {
    this.background = background;
  }

  setPlayingFromSession(playing: boolean): void {
    if (!this.active) {
      return;
    }
    if (playing) {
      this.controller.play();
    } else {
      this.controller.pause();
    }
    this.wantsPlay = playing;
    this.background?.update(playing, this.title);
  }

  shouldPlay(): boolean {
    return this.wantsPlay;
  }

  seekTo(target: number, resume: boolean): boolean {
    if (!this.active || !this.started) {
      return false;
    }
    const positionMs = (target - this.base) * 1000;
    if (!Number.isFinite(positionMs) || positionMs < 0) {
      return false;
    }
    this.controller.seek(positionMs);
    if (resume) {
      this.controller.play();
      this.wantsPlay = true;
    }
    this.ended = false;
    this.lastTickAt = 0;
    return true;
  }

  setRate(rate: number): void {
    if (!this.active || !Number.isFinite(rate) || rate <= 0) {
      return;
    }
    this.rateValue = rate;
    this.controller.setPlaybackRate(rate);
  }

  rate(): number {
    return this.rateValue;
  }

  isPlaying(): boolean {
    return this.playing;
  }

  isActive(): boolean {
    return this.active;
  }

  resize(width: number, height: number): void {
    if (!this.active || width <= 0 || height <= 0 ||
      (width === this.surfaceWidth && height === this.surfaceHeight)) {
      return;
    }
    this.controller.setVideoSurfaceSize(width, height);
    this.surfaceWidth = width;
    this.surfaceHeight = height;
  }

  videoAspect(): number {
    return this.aspect;
  }

  setCover(enabled: boolean): void {
    if (!this.active || this.cover === enabled) {
      return;
    }
    this.controller.setProperty('panscan', enabled ? '1' : '0');
    this.cover = enabled;
  }

  videoHeight(): number {
    return this.height;
  }

  videoWidth(): number {
    return this.widthPx;
  }

  cacheDuration(): number {
    return this.cacheSec;
  }

  downloadSpeed(): number {
    return this.speedBps;
  }

  videoBitrate(): number {
    return this.bitrateBps;
  }

  fps(): number {
    return this.fpsValue;
  }

  droppedFrames(): number {
    return this.droppedCount;
  }

  decoder(): string {
    return this.decoderName;
  }

  videoFormat(): string {
    return this.formatName;
  }

  sourceGamma(): string {
    return this.sourceGammaName;
  }

  sourcePrimaries(): string {
    return this.sourcePrimariesName;
  }

  targetGamma(): string {
    return this.targetGammaName;
  }

  /** 华为超分链路当前是否实际生效（读 native 虚拟属性，失败回退后为 false）。 */
  superResolutionEngaged(): boolean {
    return this.active && this.controller.getProperty('super-resolution') === 'on';
  }

  currentTime(): number {
    return this.clock;
  }

  setPresentation(title: string, artist: string, artwork?: image.PixelMap | string): void {
    this.title = title || this.title;
    this.background?.setPresentation(this.title, artist, artwork);
  }

  release(): void {
    clearInterval(this.timer);
    if (this.active) {
      this.controller.dispose();
      this.active = false;
    }
  }
}
