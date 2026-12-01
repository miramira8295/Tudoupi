import { webview } from '@kit.ArkWeb';
import { media } from '@kit.MediaKit';
import { hilog } from '../utils/AppHilog';
import { image } from '@kit.ImageKit';
import { common } from '@kit.AbilityKit';
import { BackgroundPlayback } from './BackgroundPlayback';
import { BusinessError } from '@kit.BasicServicesKit';

const TAG = 'QtubeTakeover';
const CONTROL = 'http://127.0.0.1:39334/qtube-bg-control.mp4';
export const FRAGMENT_SOURCE = 'https://com.cex.qtube/qtube-fragment-probe.mp4';
export const FRAGMENT_FIXTURE = 'http://127.0.0.1:39334/qtube-mse-control.html';
export const FRAGMENT_VIDEO_ID = 'aqz-KE-bpKQ';

export function probeNativeTakeover(handler: webview.NativeMediaPlayerHandler,
  info: webview.MediaInfo, context: common.UIAbilityContext, fragments?: Uint8Array, streamUrl?: string, background?: BackgroundPlayback): NativeControlPlayer {
  const inputs = info.mediaSrcList;
  const mse = inputs.filter(source => source.type === webview.SourceType.MSE || source.source.startsWith('blob:')).length;
  const direct = inputs.filter(source => source.type === webview.SourceType.URL &&
    (source.source.startsWith('https://') || source.source.startsWith('http://'))).length;
  hilog.info(0x0, TAG, 'ArkWeb callback media=%{public}d sources=%{public}d mse=%{public}d direct=%{public}d',
    info.mediaType, inputs.length, mse, direct);
  if ((fragments || streamUrl) && inputs.some(source => source.type === webview.SourceType.URL && source.source === FRAGMENT_SOURCE)) {
    return new NativeControlPlayer(handler, info.surfaceInfo.id, info.muted, context, fragments, streamUrl, background);
  }
  if (inputs.some(source => source.type === webview.SourceType.URL && source.source === CONTROL)) {
    return new NativeControlPlayer(handler, info.surfaceInfo.id, info.muted, context, undefined, undefined, background);
  }
  // The probe uses the native player only for its own direct MP4. Other media stays with ArkWeb.
  return null!;
}

export class NativeControlPlayer implements webview.NativeMediaPlayerBridge {
  private handler?: webview.NativeMediaPlayerHandler;
  private surfaceId: string;
  private player?: media.AVPlayer;
  private released: boolean = false;
  private wantsPlay: boolean = false;
  private muted: boolean;
  private volume: number = 1;
  private lastLoggedSeconds: number = -3;
  private lastTickAt: number = 0;
  private lastTickPosition: number = 0;
  private backgroundSession: BackgroundPlayback;
  private ownsBackgroundSession: boolean;
  private pageInBackground: boolean = false;
  private pauseTimer: number = -1;
  private fragments?: Uint8Array;
  private streamUrl?: string;
  private hasStarted: boolean = false;
  private hasVideoFrame: boolean = false;
  private renderTimer: number = -1;
  private relayPlaying: boolean = false;
  private clock: number = 0;
  private timelineBase: number = 0;
  private onCompleted?: () => void;
  private onStarted?: () => void;
  private onFailure?: () => void;
  private title: string = 'Tudoupi MP4';

  constructor(handler: webview.NativeMediaPlayerHandler | undefined, surfaceId: string, muted: boolean,
    context: common.UIAbilityContext, fragments?: Uint8Array, streamUrl?: string, background?: BackgroundPlayback, autoplay: boolean = true) {
    this.handler = handler;
    this.surfaceId = surfaceId;
    this.muted = muted;
    this.fragments = fragments;
    this.streamUrl = streamUrl;
    this.wantsPlay = streamUrl !== undefined && autoplay;
    this.ownsBackgroundSession = !background;
    this.backgroundSession = background ?? new BackgroundPlayback(context, 'qtube-owns-background-control',
      playing => this.setPlayingFromSession(playing));
    this.open().catch((error: BusinessError) => this.reportError(error));
  }

  private async preparePlayer(player: media.AVPlayer): Promise<void> {
    if (this.streamUrl) {
      const delay = this.handler ? 1 : 3;
      await player.setPlaybackStrategy({ preferredBufferDuration: delay, preferredBufferDurationForPlaying: delay })
        .catch(() => {});
    }
    if (!this.released) {
      await player.prepare().catch((error: BusinessError) => Promise.reject(error));
    }
  }

  private async open(): Promise<void> {
    // @SuppressWarnings syscap
    const player = await media.createAVPlayer().catch((error: BusinessError) => Promise.reject(error));
    if (this.released) {
      await player.release().catch((error: BusinessError) => Promise.reject(error));
      return;
    }
    this.player = player;
    player.on('error', error => this.reportError(error));
    player.on('startRenderFrame', () => {
      if (!this.released) {
        this.hasVideoFrame = true;
        this.notifyStarted();
      }
    });
    player.on('audioInterrupt', event => {
      hilog.info(0x0, TAG, 'AVPlayer audio interrupt type=%{public}d hint=%{public}d',
        event.eventType, event.hintType);
    });
    player.on('stateChange', state => {
      if (this.released) {
        return;
      }
      hilog.info(0x0, TAG, 'AVPlayer %{public}s', state);
      if (state === 'initialized') {
        player.surfaceId = this.surfaceId;
        this.preparePlayer(player).catch((error: BusinessError) => this.reportError(error));
      } else if (state === 'prepared') {
        if (!this.streamUrl) {
          player.loop = AppStorage.get<string>('qtubeMseSource') !== 'youtube';
        }
        hilog.info(0x0, TAG, 'Native media %{public}dx%{public}d durationMs=%{public}d source=%{public}s',
          player.width, player.height, player.duration, this.streamUrl ? 'live-relay' : (this.fragments ? 'merged-fragments' : 'MP4'));
        player.setVolume(this.muted ? 0 : this.volume);
        if (player.duration >= 0) {
          this.handler?.handleDurationChanged(player.duration / 1000);
        }
        this.handler?.handleVideoSizeChanged(player.width, player.height);
        this.handler?.handleReadyStateChanged(webview.ReadyState.HAVE_ENOUGH_DATA);
        if (this.wantsPlay) {
          this.play();
        }
      } else if (state === 'playing' || state === 'paused') {
        this.relayPlaying = state === 'playing';
        if (this.relayPlaying) {
          this.notifyStarted();
          if (!this.hasStarted && !this.handler && this.streamUrl) {
            clearTimeout(this.renderTimer);
            this.renderTimer = setTimeout(() => {
              if (!this.released && !this.hasStarted && this.relayPlaying) {
                this.notifyStarted();
              }
              if (!this.released && !this.hasStarted && this.relayPlaying) {
                hilog.warn(0x0, TAG, 'Native surface did not receive a first frame');
                this.onFailure?.();
              }
            }, 3500);
          }
          this.backgroundSession.confirmPlayback();
        }
        this.handler?.handleStatusChanged(state === 'playing' ? webview.PlaybackStatus.PLAYING :
          webview.PlaybackStatus.PAUSED);
        if (state === 'paused') {
          this.backgroundSession.update(false, this.title);
        }
      } else if (state === 'completed') {
        this.relayPlaying = false;
        this.backgroundSession.reportEnd();
        this.backgroundSession.update(false, this.title);
        this.handler?.handleEnded();
        this.onCompleted?.();
      }
    });
    if (this.streamUrl && !this.handler) {
      player.onMetricsEvent(events => {
        for (const event of events) {
          // @SuppressWarnings syscap
          if (event.event === media.AVMetricsEventType.AV_METRICS_EVENT_LIP_ASYNC ||
            event.event === media.AVMetricsEventType.AV_METRICS_EVENT_STALLING) {
            hilog.warn(0x0, TAG, 'AVPlayer metric=%{public}d at %{public}d ms',
              event.event, Math.round(event.playbackPosition));
          }
        }
      });
      player.on('bufferingUpdate', (type, value) => {
        // @SuppressWarnings syscap
        if (this.hasStarted && (type === media.BufferingInfoType.BUFFERING_START || type === media.BufferingInfoType.BUFFERING_END)) {
          hilog.info(0x0, TAG, 'AVPlayer buffering %{public}d at %{public}d ms value=%{public}d', type,
            Math.round(this.currentTime() * 1000), value);
        }
      });
    }
    player.on('timeUpdate', milliseconds => {
      if (this.hasStarted && this.relayPlaying && this.streamUrl && !this.handler) {
        const now = Date.now();
        const progress = milliseconds - this.lastTickPosition;
        const elapsed = now - this.lastTickAt;
        if (this.lastTickAt && (progress - elapsed > 500 || progress < -50)) {
          hilog.warn(0x0, TAG, 'AVPlayer clock jump at %{public}d ms, advanced=%{public}d ms in %{public}d ms',
            milliseconds, progress, elapsed);
        }
        this.lastTickAt = now;
        this.lastTickPosition = milliseconds;
      } else {
        this.lastTickAt = 0;
      }
      const seconds = milliseconds / 1000 + this.timelineBase;
      this.clock = seconds;
      if (this.hasStarted || this.handler || !this.streamUrl) {
        this.backgroundSession.reportTimeline(seconds, this.streamUrl ? 0 : player.duration / 1000);
      }
      this.handler?.handleTimeUpdate(seconds);
      if (seconds < this.lastLoggedSeconds || seconds - this.lastLoggedSeconds >= 3) {
        this.lastLoggedSeconds = seconds;
        hilog.info(0x0, TAG, 'AVPlayer seconds=%{public}d', Math.floor(seconds));
      }
    });
    player.on('seekDone', () => this.handler?.handleSeekFinished());
    const fragments = this.fragments;
    if (fragments) {
      player.dataSrc = {
        fileSize: fragments.length,
        callback: (buffer: ArrayBuffer, length: number, pos?: number): number => {
          if (pos === undefined || pos < 0 || pos >= fragments.length) {
            return -1;
          }
          const size = Math.min(length, buffer.byteLength, fragments.length - pos);
          new Uint8Array(buffer).set(fragments.subarray(pos, pos + size));
          return size;
        }
      };
    } else {
      player.url = this.streamUrl ?? CONTROL;
    }
  }

  private notifyStarted(): void {
    const awaitingFrame = !this.handler && this.streamUrl && !this.hasVideoFrame &&
      AppStorage.get<boolean>('qtubeInBackground') !== true;
    if (this.hasStarted || !this.relayPlaying || awaitingFrame) {
      return;
    }
    this.hasStarted = true;
    clearTimeout(this.renderTimer);
    this.onStarted?.();
  }

  private reportError(error: BusinessError): void {
    if (!this.released) {
      hilog.warn(0x0, TAG, 'AVPlayer error=%{public}d', error.code);
      this.onFailure?.();
      try {
        this.handler?.handleError(webview.MediaError.DECODE_ERROR, 'Native control playback failed');
      } catch (bridgeError) {
        hilog.warn(0x0, TAG, 'Native media bridge error report could not be delivered');
      }
    }
  }

  updateRect(_x: number, _y: number, _width: number, _height: number): void {}

  setTimelineBase(seconds: number): void {
    this.timelineBase = seconds;
    this.clock = seconds;
  }

  setFailureHandler(onFailure: () => void): void {
    this.onFailure = onFailure;
  }

  setStartHandler(onStarted: () => void): void {
    this.onStarted = onStarted;
  }

  setCompletionHandler(onCompleted: () => void): void {
    this.onCompleted = onCompleted;
  }

  setPresentation(title: string, artist: string, artwork?: image.PixelMap | string): void {
    this.title = title || this.title;
    this.backgroundSession.setPresentation(this.title, artist, artwork);
  }

  setPlayingFromSession(playing: boolean): void {
    if (playing) {
      this.play();
    } else {
      this.pauseNative();
    }
  }

  shouldPlay(): boolean {
    return this.wantsPlay;
  }

  isPlaying(): boolean {
    return this.relayPlaying;
  }

  currentTime(): number {
    return this.clock;
  }

  isActive(): boolean {
    return !this.released;
  }

  play(): void {
    clearTimeout(this.pauseTimer);
    this.wantsPlay = true;
    this.startPlayback().catch((error: BusinessError) => this.reportError(error));
  }

  private async startPlayback(): Promise<void> {
    const player = this.player;
    if (player?.state !== 'prepared' && player?.state !== 'paused' && player?.state !== 'completed') {
      return;
    }
    await this.backgroundSession.update(true, this.title);
    if (!this.released && this.wantsPlay &&
      (player.state === 'prepared' || player.state === 'paused' || player.state === 'completed')) {
      await player.play().catch((error: BusinessError) => Promise.reject(error));
    }
  }

  pause(): void {
    if (this.released || (this.streamUrl && !this.hasStarted)) {
      return;
    }
    // ArkWeb reports its automatic pause separately from the background transition.
    clearTimeout(this.pauseTimer);
    this.pauseTimer = setTimeout(() => {
      const inBackground = this.pageInBackground || AppStorage.get<boolean>('qtubeInBackground') === true;
      hilog.info(0x0, TAG, 'ArkWeb pause background=%{public}d', inBackground ? 1 : 0);
      if (!inBackground) {
        this.pauseNative();
      }
    }, 150);
  }

  private pauseNative(): void {
    if (this.released) {
      return;
    }
    this.wantsPlay = false;
    this.backgroundSession.update(false, this.title);
    if (this.player?.state === 'playing') {
      this.player.pause().catch((error: BusinessError) => this.reportError(error));
    }
  }

  seek(seconds: number): void {
    if (this.streamUrl) {
      // ArkWeb seeks the surface-backed element when restoring visibility.
      // The live playlist is repositioned by WatchPage for explicit user seeks.
      this.handler?.handleTimeUpdate(this.clock);
      this.handler?.handleSeekFinished();
      return;
    }
    const player = this.player;
    if (player && (player.state === 'prepared' || player.state === 'playing' || player.state === 'paused')) {
      this.handler?.handleSeeking();
      player.seek(Math.round(seconds * 1000));
    }
  }

  setVolume(volume: number): void {
    this.volume = volume;
    if (this.player?.state === 'playing' || this.player?.state === 'paused' || this.player?.state === 'prepared') {
      this.player.setVolume(this.muted ? 0 : volume);
    }
    this.handler?.handleVolumeChanged(volume);
  }

  setMuted(muted: boolean): void {
    this.muted = muted;
    this.setVolume(this.volume);
    this.handler?.handleMutedChanged(muted);
  }

  setPlaybackRate(rate: number): void {
    if (rate === 1 && (this.player?.state === 'playing' || this.player?.state === 'paused')) {
      try {
        // @SuppressWarnings syscap
        this.player.setSpeed(media.PlaybackSpeed.SPEED_FORWARD_1_00_X);
      } catch (error) {
        const err = error as BusinessError;
        this.reportError(err);
      }
      this.handler?.handlePlaybackRateChanged(rate);
    }
  }

  enterFullscreen(): void {}
  exitFullscreen(): void {}

  suspendPlayer(type: webview.SuspendType): void {
    hilog.info(0x0, TAG, 'ArkWeb suspend type=%{public}d', type);
    if (type === webview.SuspendType.ENTER_BACKGROUND) {
      this.pageInBackground = true;
    } else {
      this.pauseNative();
    }
  }

  resumePlayer(): void {
    this.pageInBackground = false;
  }

  release(): void {
    if (this.released) {
      return;
    }
    this.released = true;
    clearTimeout(this.pauseTimer);
    clearTimeout(this.renderTimer);
    if (this.ownsBackgroundSession) {
      this.backgroundSession.close();
    }
    this.fragments = undefined;
    this.player?.release().catch(() => {});
    this.player = undefined;
  }
}

