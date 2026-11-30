import bridge from 'libqtube_player.so';
import { hilog } from '../utils/AppHilog';
import { image } from '@kit.ImageKit';
import { BackgroundPlayback } from './BackgroundPlayback';

const TAG = 'QtubeMpv';

export class MpvControlPlayer {
  private id: number;
  private timer: number;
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
  private onStarted?: () => void;
  private onCompleted?: () => void;
  private onFailure?: () => void;

  constructor(url: string, surfaceId: string, autoplay: boolean, base: number,
    start: number, width: number, height: number, background?: BackgroundPlayback) {
    this.base = base;
    this.background = background;
    this.surfaceWidth = width;
    this.surfaceHeight = height;
    this.id = bridge.create(url, surfaceId, autoplay, Math.max(0, start - base), width, height);
    this.wantsPlay = autoplay;
    this.clock = base;
    this.timer = setInterval(() => this.poll(), 150);
  }

  private poll(): void {
    const sample = bridge.poll(this.id);
    if (sample.error < 0) {
      hilog.error(0, TAG, 'Native engine error %{public}d', sample.error);
      this.release();
      this.onFailure?.();
      return;
    }
    if (sample.height > 0) {
      this.height = sample.height;
    }
    if (sample.aspect > 0) {
      this.aspect = sample.aspect;
    }
    this.cacheSec = sample.cacheDuration;
    this.speedBps = sample.downloadSpeed;
    this.bitrateBps = sample.videoBitrate;
    this.fpsValue = sample.fps;
    if (sample.videoWidth > 0) {
      this.widthPx = sample.videoWidth;
    }
    this.droppedCount = sample.droppedFrames;
    this.decoderName = sample.decoder;
    this.formatName = sample.videoFormat;
    if (sample.completed) {
      clearInterval(this.timer);
      this.playing = false;
      this.onCompleted?.();
      return;
    }
    if (!sample.started) {
      return;
    }
    this.clock = this.base + sample.position;
    this.playing = !sample.paused && !sample.buffering;
    if (this.playing) {
      const now = Date.now();
      const mediaDelta = (sample.position - this.lastTickPosition) * 1000;
      if (this.lastTickAt && mediaDelta - (now - this.lastTickAt) > 500) {
        hilog.warn(0, TAG, 'Playback clock jumped at %{public}d ms by %{public}d ms',
          Math.round(this.clock * 1000), Math.round(mediaDelta));
      }
      this.lastTickAt = now;
      this.lastTickPosition = sample.position;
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
      hilog.info(0, TAG, 'Position %{public}d ms, dropped frames %{public}d',
        Math.round(this.clock * 1000), sample.droppedFrames);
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
    if (this.id > 0 && bridge.setPlaying(this.id, playing)) {
      this.wantsPlay = playing;
      this.background?.update(playing, this.title);
    }
  }

  shouldPlay(): boolean {
    return this.wantsPlay;
  }

  isPlaying(): boolean {
    return this.playing;
  }

  isActive(): boolean {
    return this.id > 0;
  }

  resize(width: number, height: number): void {
    if (this.id > 0 && (width !== this.surfaceWidth || height !== this.surfaceHeight) &&
      bridge.resize(this.id, width, height)) {
      this.surfaceWidth = width;
      this.surfaceHeight = height;
    }
  }

  videoAspect(): number {
    return this.aspect;
  }

  setCover(enabled: boolean): void {
    if (this.id > 0 && this.cover !== enabled && bridge.setCover(this.id, enabled)) {
      this.cover = enabled;
    }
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

  currentTime(): number {
    return this.clock;
  }

  setPresentation(title: string, artist: string, artwork?: image.PixelMap | string): void {
    this.title = title || this.title;
    this.background?.setPresentation(this.title, artist, artwork);
  }

  release(): void {
    clearInterval(this.timer);
    if (this.id > 0) {
      bridge.release(this.id);
      this.id = 0;
    }
  }
}
