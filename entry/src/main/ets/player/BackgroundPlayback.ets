import { common, wantAgent } from '@kit.AbilityKit';
import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';

export class BackgroundPlayback {
  private session?: avSession.AVSession;
  private taskId?: number;
  private queue: Promise<void> = Promise.resolve();
  private playing: boolean = false;
  private title: string = '';
  private artist: string = '';
  private artwork?: image.PixelMap | string;
  private durationMs: number = 0;
  private positionMs: number = 0;
  private speed: number = 1;
  private lastTimelineUpdate: number = 0;
  private timelineQueued: boolean = false;
  private refreshQueued: boolean = false;

  private context: common.UIAbilityContext;
  private assetId: string;
  private control: (playing: boolean) => void;
  private seekTo?: (seconds: number) => void;

  constructor(context: common.UIAbilityContext, assetId: string, control: (playing: boolean) => void,
    seekTo?: (seconds: number) => void) {
    this.context = context;
    this.assetId = assetId;
    this.control = control;
    this.seekTo = seekTo;
  }

  setPresentation(title: string, artist: string, artwork?: image.PixelMap | string): void {
    if (this.title === title && this.artist === artist && this.artwork === artwork) {
      return;
    }
    this.title = title;
    this.artist = artist;
    this.artwork = artwork;
    if (this.session && this.playing) {
      this.queue = this.queue.then(() => this.publishMetadata()).catch(() => {});
    }
  }

  reportTimeline(seconds: number, duration: number = 0, speed: number = 1): void {
    if (!Number.isFinite(seconds) || seconds < 0) {
      return;
    }
    const durationMs = Number.isFinite(duration) && duration > 0 ? Math.round(duration * 1000) : this.durationMs;
    const changed = durationMs !== this.durationMs || speed !== this.speed;
    const positionMs = Math.round(seconds * 1000);
    const jump = Math.abs(positionMs - this.positionMs) >= 2000;
    if (durationMs !== this.durationMs) {
      this.durationMs = durationMs;
      if (this.session) {
        this.queue = this.queue.then(() => this.publishMetadata()).catch(() => {});
      }
    }
    this.positionMs = durationMs > 0 ? Math.min(positionMs, durationMs) : positionMs;
    this.speed = Number.isFinite(speed) && speed > 0 ? speed : 1;
    if (!this.session || this.timelineQueued ||
      (!changed && !jump && Date.now() - this.lastTimelineUpdate < 1000)) {
      return;
    }
    this.timelineQueued = true;
    this.queue = this.queue.then(async () => {
      this.timelineQueued = false;
      await this.publishPlaybackState(this.playing);
    }).catch(() => { this.timelineQueued = false; });
  }

  reportEnd(): void {
    if (this.durationMs) {
      this.reportTimeline(this.durationMs / 1000);
    }
  }

  update(playing: boolean, title: string): Promise<void> {
    if (title && this.title !== title) {
      this.setPresentation(title, this.artist, this.artwork);
    }
    if (this.playing === playing) {
      return this.queue;
    }
    this.playing = playing;
    this.queue = this.queue.then(() => this.apply(playing)).catch((error: BusinessError) => {
      hilog.warn(0x0, 'VideoLink', 'Background audio registration error %{public}d', error.code);
    });
    return this.queue;
  }

  confirmPlayback(): void {
    if (!this.playing || this.taskId !== undefined || this.refreshQueued) {
      return;
    }
    this.refreshQueued = true;
    this.queue = this.queue.then(async () => {
      try {
        if (this.playing && this.taskId === undefined) {
          await this.apply(true);
        }
      } finally {
        this.refreshQueued = false;
      }
    }).catch((error: BusinessError) => {
      hilog.warn(0x0, 'QtubeRelay', 'Background playback retry failed code=%{public}d', error.code);
    });
  }

  close(): void {
    this.update(false, '');
    this.queue = this.queue.then(async () => {
      await this.session?.destroy();
      this.session = undefined;
    }).catch(() => {});
  }

  private async publishMetadata(): Promise<void> {
    if (!this.session) {
      return;
    }
    const metadata: avSession.AVMetadata = { assetId: this.assetId, title: this.title || 'Tudoupi' };
    if (this.artist) {
      metadata.artist = this.artist;
    }
    if (this.durationMs > 0) {
      metadata.duration = this.durationMs;
    }
    if (this.artwork) {
      metadata.mediaImage = this.artwork;
    }
    await this.session.setAVMetadata(metadata);
    if (this.artwork) {
      hilog.info(0x0, 'QtubeRelay', 'AVSession creator artwork published pixelMap=%{public}d',
        typeof this.artwork === 'string' ? 0 : 1);
    }
  }

  private async publishPlaybackState(playing: boolean): Promise<void> {
    const now = Date.now();
    this.lastTimelineUpdate = now;
    const state: avSession.AVPlaybackState = {
      state: playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY : avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
      position: { elapsedTime: this.positionMs, updateTime: now },
      speed: playing ? this.speed : 0
    };
    if (this.durationMs > 0) {
      state.duration = this.durationMs;
    }
    await this.session?.setAVPlaybackState(state);
  }

  private async apply(playing: boolean): Promise<void> {
    if (!playing) {
      if (this.taskId !== undefined) {
        const id = this.taskId;
        this.taskId = undefined;
        await backgroundTaskManager.stopBackgroundRunning(this.context, id).catch(() => {});
      }
      await this.publishPlaybackState(false);
      return;
    }
    if (!this.playing) {
      return;
    }
    if (!this.session) {
      const session = await avSession.createAVSession(this.context, 'Tudoupi', 'video');
      try {
        session.on('play', () => this.control(true));
        session.on('pause', () => this.control(false));
        session.on('stop', () => this.control(false));
        if (this.seekTo) {
          session.on('seek', (milliseconds: number) => this.seekTo?.(milliseconds / 1000));
        }
        await session.setBackgroundPlayMode(avSession.BackgroundPlayMode.ENABLE_BACKGROUND_PLAY);
        await session.activate();
        this.session = session;
      } catch (error) {
        await session.destroy().catch(() => {});
        throw new Error(String(error));
      }
    }
    await this.publishMetadata().catch((error: BusinessError) => {
      hilog.warn(0x0, 'QtubeRelay', 'Media metadata update failed code=%{public}d', error.code);
    });
    await this.publishPlaybackState(true).catch((error: BusinessError) => {
      hilog.warn(0x0, 'QtubeRelay', 'Media playback state update failed code=%{public}d', error.code);
    });
    if (!this.playing || this.taskId !== undefined) {
      return;
    }
    const agent = await wantAgent.getWantAgent({
      wants: [{ bundleName: this.context.applicationInfo.name, abilityName: 'EntryAbility' }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    });
    const task = await backgroundTaskManager.startBackgroundRunning(this.context, ['audioPlayback'], agent);
    this.taskId = task.continuousTaskId;
    hilog.info(0x0, 'QtubeRelay', 'Background audio task registered id=%{public}d', this.taskId);
  }
}
