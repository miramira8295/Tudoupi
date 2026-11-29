import { tr } from '../i18n/UiLanguage';
import { isNativeBrowsePath } from '../feed/NativeBrowseData';
import { qtubeVideoCard } from '../components/VideoCard';
import { CommentCache } from '../player/CommentCache';
import { webview } from '@kit.ArkWeb';
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import { common, Want } from '@kit.AbilityKit';
import { PiPWindow, uiMaterial, window } from '@kit.ArkUI';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { systemShare } from '@kit.ShareKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FRAGMENT_FIXTURE, FRAGMENT_SOURCE, FRAGMENT_VIDEO_ID, NativeControlPlayer,
  probeNativeTakeover } from '../player/NativeTakeoverProbe';
import { ProxyHttp } from '../network/ProxyHttp';
import { util } from '@kit.ArkTS';
import { VideoDownload } from '../player/VideoDownload';
import { PlaybackProgress } from '../player/PlaybackProgress';
import { WatchHistory } from '../player/WatchHistory';
import { DEFAULT_QUALITY, SettingChoice, STREAM_QUALITIES, youtubeLocalizedUrl, youtubeLocaleParams } from '../player/PlaybackPreferences';
import { MpvControlPlayer } from '../player/MpvControlPlayer';
import { FragmentPlaylist } from '../player/FragmentPlaylist';
import { BackgroundPlayback } from '../player/BackgroundPlayback';
import { EMBED_ORIGIN, parseVideoId } from '../player/YouTubeLink';
import { WatchParams } from '../catalog/Models';
import { ShortsCounts } from '../feed/ShortsFeed';
import { decodeWatchComments, decodeWatchDetails, readWatchComments, readWatchDetails, readWatchReplies, RelatedVideo,
  postWatchReply, requestWatchComments, toggleWatchAction, watchCommentAction, WatchCommentsPage, WatchDetails, WebComment }
  from '../player/WatchDetails';
import { googleLanguageOf, googleTranslate } from '../player/CommentTranslate';
import { PIP_FRAME_SCRIPT, PIP_ORIGINS } from '../player/PictureInPicture';
import { decodePlayer, playerPage, PlayerState, READ_PLAYER } from '../player/OfficialPlayer';

const TAG = 'VideoLink';
const BACKGROUND = '#000000';

const INK = $r('app.color.page_text');
const SURFACE = '#FFFFFF';
const SECONDARY = $r('app.color.page_secondary');
const PALE = $r('app.color.page_raised');
const COMMENT_PAGE_SIZE = 20;
const COMMENT_LINE = $r('app.color.page_rule');
const DETAIL_GLASS_BORDER = $r('app.color.glass_outline');
const VIDEO_CONTROLS_TIMEOUT = 3500;
const CAPTION_SIZES: number[] = [-1, 0, 1, 2, 3];

export class WatchNavigation {
  back: () => boolean = () => false;
  owner: string = '';
}

@Component
struct ShortAction {
  @Prop icon: Resource;
  @Prop label: string;
  @Prop spoken: string;
  onPress: () => void = () => {};

  build() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Column({ space: 4 }) {
        SymbolGlyph(this.icon).fontSize(25).fontColor([SURFACE])
        Text(this.label).fontSize(11).fontColor(SURFACE).maxLines(1)
          .textShadow({ radius: 5, color: BACKGROUND, offsetY: 1 })
      }
    }.width(52).height(58).backgroundColor(Color.Transparent)
      .hitTestBehavior(HitTestMode.Block).accessibilityText(this.spoken).onClick(() => this.onPress())
  }
}

function fragmentPlayerPage(): string {
  return `<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
<style>html,body,video{margin:0;width:100%;height:100%;display:block;background:#000}</style>
<video playsinline autoplay src="${FRAGMENT_SOURCE}"></video>
<script>
const video = document.querySelector('video');
window.videoLinkPlayer = {
  state() {
    return { ready: video.readyState >= 2, state: video.paused ? 2 : 1, seconds: video.currentTime,
      duration: video.duration || 0, error: video.error?.code || 0, rate: 1, rates: [1], captionSize: -9,
      videoCodec:'avc', pipReady:false, pipStatus:'', pipDetail:'', pipSequence:0 };
  },
  setPlaying(playing) { if (playing) video.play().catch(() => {}); else video.pause(); return true; },
  seek(seconds) { if (Number.isFinite(seconds)) video.currentTime = seconds; }
};
</script>`;
}

@Component
export struct WatchPage {
  @StorageProp('qtubeUiLocale') @Watch('onUiLocaleChanged') uiLocale: string = 'zh-Hans';
  @Prop initialVideo: WatchParams;
  @Prop shortsCounts: ShortsCounts | undefined = undefined;
  @Prop @Watch('standbyChanged') standby: boolean = false;
  @Prop shortResume: number = 0;
  @Link @Watch('syncShortsWindow') minimized: boolean;
  @Link @Watch('syncShortsWindow') systemPip: boolean;
  @State @Watch('videoAspectChanged') videoAspect: number = 16 / 9;
  navigation: WatchNavigation = new WatchNavigation();
  onClose: () => void = () => {};
  onOpenRelated: (params: WatchParams) => void = () => {};
  onNextShort: () => boolean = () => false;
  onShortDragStart: () => boolean = () => false;
  onShortDragMove: (offset: number) => void = () => {};
  onShortDragEnd: (offset: number, velocity: number) => void = () => {};
  onShortDragCancel: () => void = () => {};
  private followingShortDrag: boolean = false;
  onVideoAspect: (aspect: number) => void = () => {};
  onPlaybackReady: (id: string) => void = () => {};
  onShortProgress: (id: string, seconds: number) => void = () => {};
  onOpenChannel: (path: string, title: string) => void = () => {};
  @State title: string = 'YouTube';
  @StorageProp('qtubeInBackground') @Watch('backgroundChanged') inBackground: boolean = false;
  @StorageProp('videoLinkAccent') accent: string = '#16634F';
  @State playerError: string = '';
  @State playerReady: boolean = false;
  @State nativeVideoHeight: number = 0;
  @State supportedQualities: SettingChoice[] = [];
  @State requestedQuality: string = '';
  private previousQuality?: string;
  @State nativeVisible: boolean = false;
  @State isPlaying: boolean = false;
  @State isPaused: boolean = false;
  @State isWaitingToPlay: boolean = false;
  @State resuming: boolean = false;
  @State playbackTime: number = 0;
  @State duration: number = 0;
  @State dragging: boolean = false;
  @State seekPreview: number = 0;
  @State usingDirectPlayer: boolean = false;
  @State fullscreen: boolean = false;
  @State videoControlsVisible: boolean = false;
  @State availableHeight: number = 0;
  @State availableWidth: number = 0;
  private shortsWindowActive: boolean = false;
  private shortsImmersive: boolean = false;
  private localCompleted: boolean = false;
  @State officialControls: boolean = false;
  @State menu: string = '';
  @State rate: number = 1;
  @State rates: number[] = [1];
  @State captionSize: number = -9;
  @State captionsRequested: boolean = false;
  @State channel: string = '';
  @State channelAvatar: string = '';
  private channelPath: string = '';
  @State description: string = '';
  @State descriptionOpen: boolean = false;
  @State subscribed: boolean = false;
  @State disliked: boolean = false;
  @State liveChat: boolean = false;
  @State related: RelatedVideo[] = [];
  @State views: string = '';
  @State likes: string = '';
  @State liked: boolean = false;
  @State likeBusy: boolean = false;
  @State feedback: string = '';
  @State downloadMounted: boolean = false;
  @State downloadPercent: number = 0;
  private downloadController: webview.WebviewController = new webview.WebviewController();
  private videoDownload?: VideoDownload;
  @State @Watch('onCommentsListChanged') comments: WebComment[] = [];
  @State commentsOpen: boolean = false;
  @State replyParent: WebComment | undefined = undefined;
  @State @Watch('onRepliesListChanged') replies: WebComment[] = [];
  @State repliesHasMore: boolean = false;
  @State replyDraftTo: WebComment | undefined = undefined;
  @State replyDraft: string = '';
  @State commentFeedback: string = '';
  @State commentActionBusy: boolean = false;
  @State commentsBusy: boolean = false;
  @State commentsHasMore: boolean = false;
  @State commentsRetry: boolean = false;
  @State commentCount: string = '';
  @State commentNotice: string = '';
  @State commentTranslations: Record<string, string> = {};
  private translationQueue: WebComment[] = [];
  private translatedCommentIds: Set<string> = new Set<string>();
  private failedCommentIds: Set<string> = new Set<string>();
  private translationsRunning: boolean = false;
  private translationRunId: number = 0;

  private transportGlass: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.ULTRA_THIN, materialColor: Color.Transparent,
    interactive: true, lightEffect: { color: Color.White }
  });
  private detailGlass: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.ULTRA_THIN, materialColor: Color.Transparent,
    colorInvert: true, applyShadow: false, interactive: true, lightEffect: { color: Color.White }
  });
  private playGlass: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.ULTRA_THIN, materialColor: Color.Transparent,
    interactive: true, lightEffect: { color: Color.White }
  });
  private commentGlass: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN, materialColor: $r('app.color.comment_material'),
    interactive: true, applyShadow: false, lightEffect: {}
  });
  private menuGlass: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THICK, materialColor: $r('app.color.popup_material'), lightEffect: {}
  });
  private infoScroller: Scroller = new Scroller();
  private commentsScroller: Scroller = new Scroller();
  private repliesScroller: Scroller = new Scroller();
  private commentCache?: CommentCache;
  private detailsController: webview.WebviewController = new webview.WebviewController();
  private detailTimer: number = -1;
  private commentTimer: number = -1;
  private commentGeneration: number = 0;
  private detailGeneration: number = 0;
  private detailsReady: boolean = false;
  private videoAspectKnown: boolean = false;

  private params?: WatchParams;
  private origin: string = EMBED_ORIGIN;
  private controller: webview.WebviewController = new webview.WebviewController();
  private fullScreenExit?: FullScreenExitHandler;
  private nativeFullscreen: boolean = false;
  private pendingSeekUntil: number = 0;
  private restartingAudioForSeek: boolean = false;
  private resumeUntil: number = 0;
  private generation: number = 0;
  private timer: number = -1;
  private controlsTimer: number = -1;
  private playerTapTimer: number = -1;
  private pipBridgeReady: boolean = false;
  private progressStore?: PlaybackProgress;
  private historyStore?: WatchHistory;
  private checkpointAt: number = 0;
  private requestedStart: number = 0;
  private requestedAutoplay: boolean = true;
  private preferAvc: boolean = AppStorage.get<string>('qtubeMseSource') !== 'audio';
  private videoCodec: string = '';
  private backgroundPlayback?: BackgroundPlayback;
  private nativeControl?: NativeControlPlayer | MpvControlPlayer;
  private nativeSurface: XComponentController = new XComponentController();
  private nativeProgressAt: number = 0;
  private nativeStartAt: number = 0;
  private lastNativeProgress: number = 0;
  private retriedNativePlayback: boolean = false;
  private webRecoveryUntil: number = 0;
  private nativeSurfaceId: string = '';
  private nativeSurfaceWidth: number = 0;
  private nativeSurfaceHeight: number = 0;
  private nativePip?: PiPWindow.PiPController;
  private openingNativePip: boolean = false;
  private pendingFragments?: Uint8Array;
  private readingFragments: boolean = false;
  private usingFragments: boolean = false;
  private relay?: FragmentPlaylist;
  private relayUrl: string = '';
  private relayTimelineBase: number = 0;
  private relaySuppressed: boolean = false;
  private backgroundHandoffRequested: boolean = false;
  private foregroundHandoffAt: number = 0;
  private playbackStarted: boolean = false;
  private nextStarted: boolean = false;
  private pipSequence: number = 0;
  private artworkUrl: string = '';
  private mediaArtwork?: image.PixelMap;

  aboutToAppear(): void {
    if (this.initialVideo.shorts) {
      this.videoAspect = 9 / 16;
    }
    this.params = this.initialVideo;
    const selected = AppStorage.get<string>('qtubeMseVideo');
    if (selected) {
      this.params = { id: selected, title: '', kids: false };
      AppStorage.set<string>('qtubeMseVideo', '');
    }
    const fragmentMode = AppStorage.get<string>('qtubeMseSource');
    this.title = fragmentMode === 'youtube' ? 'Big Buck Bunny · © Blender Foundation · CC BY 3.0' :
      this.params?.title || '';
    if (!this.standby) {
      this.activatePlaybackContext();
    }
    if (this.params?.kids) {
      this.origin = 'https://www.youtube-nocookie.com';
    }
  }

  private activatePlaybackContext(): void {
    this.navigation.owner = this.initialVideo.id;
    this.navigation.back = () => this.handleBack();
    if (this.initialVideo.shorts) {
      this.shortsWindowActive = true;
      this.setShortsOrientation(window.Orientation.AUTO_ROTATION_RESTRICTED);
      this.syncShortsWindow();
    }
    this.onVideoAspect(this.videoAspect);
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context && this.params?.id && !this.backgroundPlayback) {
      this.progressStore = new PlaybackProgress(context);
      this.historyStore = new WatchHistory(context);
      if (!this.params.localPath) {
        this.commentCache = new CommentCache(context);
        this.readCommentPreview(this.params.id);
      } else {
        this.channel = this.params.localChannel || '';
      }
      this.backgroundPlayback = new BackgroundPlayback(context, this.params.id, playing => {
        if (playing && this.localCompleted) {
          this.openLocalVideo(0, true);
          return;
        }
        if (this.nativeControl?.isActive()) {
          this.requestedAutoplay = playing;
          this.nativeControl.setPlayingFromSession(playing);
          return;
        }
        if (this.usesNativePlayback()) {
          this.requestedAutoplay = playing;
          return;
        }
        this.controlPlayer(playing ? 'window.videoLinkPlayer?.setPlaying(true)' :
          'window.videoLinkPlayer?.setPlaying(false)');
      }, seconds => this.seekPlayback(seconds));
    }
  }

  private standbyChanged(): void {
    if (this.standby) {
      const native = this.nativeControl;
      const pip = this.nativePip;
      this.nativePip = undefined;
      pip?.stopPiP().catch(() => {});
      this.shortsWindowActive = false;
      this.shortsImmersive = false;
      if (this.nativeVisible && native?.isActive()) {
        this.onShortProgress(this.initialVideo.id, native.currentTime());
        native.setPlayingFromSession(false);
        if (native instanceof MpvControlPlayer) {
          native.setBackgroundPlayback(undefined);
        }
      }
      this.backgroundPlayback?.close();
      this.backgroundPlayback = undefined;
      return;
    }
    this.activatePlaybackContext();
    const native = this.nativeControl;
    if (native instanceof MpvControlPlayer && native.isActive()) {
      native.setBackgroundPlayback(this.backgroundPlayback);
      this.requestedAutoplay = true;
      native.setPlayingFromSession(true);
      this.publishMediaPresentation();
      if (this.nativeVisible) {
        this.onPlaybackReady(this.initialVideo.id);
        hilog.info(0, 'QtubeShorts', 'Promoted buffered media');
      }
    } else if (this.playerError) {
      this.openLink(this.params?.id || '');
    }
  }

  private videoAspectChanged(): void {
    if (!this.standby) {
      this.onVideoAspect(this.videoAspect);
      this.syncShortsWindow();
    }
  }

  aboutToDisappear(): void {
    if (this.initialVideo.shorts && !this.standby && this.navigation.owner === this.initialVideo.id) {
      this.shortsWindowActive = false;
      if (this.fullscreen) {
        this.nativeFullscreen = false;
        this.setFullscreen(false);
      } else {
        this.syncShortsWindow();
      }
      this.setShortsOrientation(window.Orientation.UNSPECIFIED);
    }
    this.videoDownload?.cancel();
    if (this.initialVideo.shorts && this.nativeVisible && this.nativeControl?.isActive()) {
      this.onShortProgress(this.initialVideo.id, this.nativeControl.currentTime());
    }
    this.saveCheckpoint(true);
    this.stopPlayerPolling();
    this.backgroundPlayback?.close();
    this.artworkUrl = '';
    this.mediaArtwork = undefined;
    this.pendingFragments = undefined;
    this.closeRelay();
    this.stopDetails();
    this.stopComments();
    this.resetCommentTranslations();
    clearTimeout(this.controlsTimer);
    clearTimeout(this.playerTapTimer);
  }

  private publishMediaPresentation(): void {
    const artwork = this.mediaArtwork ?? (this.artworkUrl || undefined);
    this.backgroundPlayback?.setPresentation(this.title, this.channel, artwork);
    this.nativeControl?.setPresentation(this.title, this.channel, artwork);
  }

  private updateMediaArtwork(): void {
    const url = this.channelAvatar;
    if (/^https:\/\/(?:yt3\.ggpht\.com|yt3\.googleusercontent\.com|lh3\.googleusercontent\.com)\//i.test(url) &&
      url !== this.artworkUrl) {
      this.artworkUrl = url;
      this.mediaArtwork = undefined;
      this.loadMediaArtwork(url);
    }
    this.publishMediaPresentation();
  }

  private async loadMediaArtwork(url: string): Promise<void> {
    const request = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        expectDataType: http.HttpDataType.ARRAY_BUFFER, connectTimeout: 3500, readTimeout: 3500
      };
      ProxyHttp.applyProxyToOptions(options, url);
      const response = await request.request(url, options);
      const bytes = response.result;
      if (response.responseCode !== 200 || !(bytes instanceof ArrayBuffer) || bytes.byteLength > 1024 * 1024 ||
        url !== this.artworkUrl) {
        return;
      }
      const source = image.createImageSource(bytes);
      try {
        const artwork = await source.createPixelMap({ desiredSize: { width: 128, height: 128 } });
        if (this.artworkUrl === url) {
          this.mediaArtwork = artwork;
          this.publishMediaPresentation();
        } else {
          await artwork.release();
        }
      } finally {
        await source.release();
      }
    } catch (_) {
      // The session already has the creator's HTTPS artwork URI.
    } finally {
      request.destroy();
    }
  }

  private stopDetails(): void {
    this.detailGeneration++;
    if (this.detailTimer >= 0) {
      clearTimeout(this.detailTimer);
      this.detailTimer = -1;
    }
  }

  private beginDetails(): void {
    this.stopDetails();
    this.loadDetails(this.detailGeneration, 0);
  }

  private async loadDetails(generation: number, attempt: number): Promise<void> {
    if (generation !== this.detailGeneration || !this.params?.id || !this.detailsReady) {
      return;
    }
    const id = this.params.id;
    try {
      if (this.comments.length === 0 && !this.commentNotice && attempt % 3 === 0) {
        await this.detailsController.runJavaScript(requestWatchComments(id));
      }
      const details = decodeWatchDetails(await this.detailsController.runJavaScript(readWatchDetails(id)));
      if (generation !== this.detailGeneration) {
        return;
      }
      if (details) {
        this.showDetails(details);
      }
    } catch (_) {
      // The page can still be loading the metadata and comment elements.
    }
    if (generation !== this.detailGeneration) {
      return;
    }
    const wantsComments = (!this.commentCount || this.comments.length === 0) && !this.commentNotice;
    if (attempt < 16 && (!this.title || !this.channel || !this.channelAvatar || !this.likes || !this.videoAspectKnown || wantsComments)) {
      this.detailTimer = setTimeout(() => this.loadDetails(generation, attempt + 1), 650);
    }
  }

  private showDetails(details: WatchDetails): void {
    this.title = details.title || this.title;
    this.channel = details.channel;
    if (details.channelPath && isNativeBrowsePath(details.channelPath)) {
      this.channelPath = details.channelPath;
    }
    if (details.channelAvatar) {
      this.channelAvatar = details.channelAvatar;
    }
    this.updateMediaArtwork();
    this.description = details.description;
    this.subscribed = details.subscribed;
    this.disliked = details.disliked;
    this.liveChat = details.liveChat;
    this.related = details.related;
    this.views = details.views;
    if (details.videoAspect > 0 && Number.isFinite(details.videoAspect)) {
      this.videoAspectKnown = true;
      this.videoAspect = details.videoAspect;
    }
    this.likes = details.likes || this.likes;
    this.liked = details.liked;
    this.commentCount = details.commentCount || this.commentCount;
    this.commentNotice = details.commentNotice;
    if (!this.commentsOpen && this.comments.length < details.comments.length) {
      this.comments = details.comments;
    }
  }

  private stopComments(): void {
    this.commentGeneration++;
    if (this.commentTimer >= 0) {
      clearTimeout(this.commentTimer);
      this.commentTimer = -1;
    }
    this.commentsBusy = false;
  }

  private async readCommentPreview(id: string): Promise<void> {
    try {
      const cached = await this.commentCache?.read(id, '');
      if (!this.commentsOpen && !this.commentNotice && this.params?.id === id &&
        cached && cached.comments.length > this.comments.length) {
        this.comments = cached.comments;
        this.commentsHasMore = cached.hasMore;
      }
    } catch (_) {
      // Comments remain available from the web source when local storage is unavailable.
    }
  }

  private onUiLocaleChanged(): void {
    // 应用语言切换后旧译文失效，清空后按新目标语言重新自动翻译。
    this.resetCommentTranslations();
    this.syncCommentTranslations();
  }

  private onCommentsListChanged(): void {
    this.syncCommentTranslations();
  }

  private onRepliesListChanged(): void {
    this.syncCommentTranslations();
  }

  private resetCommentTranslations(): void {
    this.translationRunId++;
    this.translationQueue = [];
    this.translationsRunning = false;
    this.translatedCommentIds.clear();
    this.failedCommentIds.clear();
    this.commentTranslations = {};
  }

  private syncCommentTranslations(): void {
    const all: WebComment[] = [];
    if (this.replyParent) {
      all.push(this.replyParent);
    }
    for (const comment of this.comments) {
      all.push(comment);
    }
    for (const reply of this.replies) {
      all.push(reply);
    }
    const next: Record<string, string> = {};
    for (const comment of all) {
      const value = this.commentTranslations[comment.id];
      next[comment.id] = value !== undefined ? value : '';
    }
    this.commentTranslations = next;
    this.scheduleCommentTranslations(all);
  }

  private scheduleCommentTranslations(list: WebComment[]): void {
    let queued = false;
    for (const comment of list) {
      if (!comment.id || !comment.message.trim() || this.translatedCommentIds.has(comment.id) ||
        this.failedCommentIds.has(comment.id) ||
        this.translationQueue.some((item: WebComment): boolean => item.id === comment.id)) {
        continue;
      }
      this.translationQueue.push(comment);
      queued = true;
    }
    if (queued) {
      this.drainTranslationQueue();
    }
  }

  private drainTranslationQueue(): void {
    if (this.translationsRunning) {
      return;
    }
    this.translationsRunning = true;
    const runId = this.translationRunId;
    const target = googleLanguageOf(this.uiLocale);
    const step = async (): Promise<void> => {
      while (runId === this.translationRunId) {
        const comment = this.translationQueue.shift();
        if (!comment) {
          break;
        }
        this.translatedCommentIds.add(comment.id);
        let translated = '';
        try {
          translated = (await googleTranslate(comment.message, target)).text;
        } catch (_) {
          this.failedCommentIds.add(comment.id);
        }
        if (runId !== this.translationRunId) {
          return;
        }
        this.commentTranslations[comment.id] = translated;
      }
      this.translationsRunning = false;
    };
    step();
  }

  private openComments(): void {
    this.failedCommentIds.clear();
    this.commentsOpen = true;
    this.replyParent = undefined;
    this.restoreComments();
  }

  private closeComments(): void {
    this.stopComments();
    this.cancelReply();
    this.commentFeedback = '';
    this.replyParent = undefined;
    this.commentsOpen = false;
    this.commentsRetry = false;
  }

  private openReplies(parent: WebComment): void {
    this.failedCommentIds.clear();
    this.stopComments();
    this.replies = [];
    this.repliesHasMore = false;
    this.replyParent = parent;
    this.restoreComments(parent);
  }

  private backToComments(): void {
    this.stopComments();
    this.cancelReply();
    this.commentFeedback = '';
    this.replyParent = undefined;
    this.commentsRetry = false;
    if (this.comments.length < COMMENT_PAGE_SIZE && !this.commentNotice) {
      this.loadCommentPage(COMMENT_PAGE_SIZE);
    }
  }

  private async restoreComments(parent?: WebComment): Promise<void> {
    this.stopComments();
    this.commentsBusy = true;
    this.commentsRetry = false;
    const generation = this.commentGeneration;
    const id = this.params?.id || '';
    try {
      const cached = await this.commentCache?.read(id, parent?.id || '');
      if (generation !== this.commentGeneration) {
        return;
      }
      if (cached && cached.comments.length >= (parent ? this.replies.length : this.comments.length)) {
        this.showCommentPage(cached, parent);
        hilog.info(0x0, TAG, 'Read %{public}d cached %{public}s', cached.comments.length, parent ? 'replies' : 'comments');
      }
    } catch (_) {
      // Continue with a refresh from YouTube.
    }
    if (generation === this.commentGeneration) {
      const target = Math.max(COMMENT_PAGE_SIZE, parent ? this.replies.length : this.comments.length);
      this.pollComments(id, target, generation, 0, parent);
    }
  }

  private loadCommentPage(target: number): void {
    if (!this.commentsOpen || this.commentsBusy || !this.params?.id) {
      return;
    }
    this.commentsBusy = true;
    this.commentsRetry = false;
    this.pollComments(this.params.id, target, this.commentGeneration, 0, this.replyParent);
  }

  private showCommentPage(page: WatchCommentsPage, parent?: WebComment): void {
    if (parent) {
      this.replies = page.comments;
      this.repliesHasMore = page.hasMore;
    } else {
      this.comments = page.comments;
      this.commentsHasMore = page.hasMore;
    }
  }

  private async pollComments(id: string, target: number, generation: number, attempt: number,
    parent?: WebComment): Promise<void> {
    if (!this.commentsOpen || this.commentGeneration !== generation) {
      return;
    }
    try {
      const requestMore = attempt % 3 === 0;
      const script = parent ? readWatchReplies(id, parent, target, requestMore) :
        readWatchComments(id, target, requestMore);
      const page = this.detailsReady ? decodeWatchComments(await this.detailsController.runJavaScript(script)) : undefined;
      if (this.commentGeneration !== generation) {
        return;
      }
      if (page) {
        if (page.comments.length >= (parent ? this.replies.length : this.comments.length)) {
          this.showCommentPage(page, parent);
        }
        if (page.comments.length >= target || (page.comments.length > 0 && !page.hasMore && attempt >= 2)) {
          this.showCommentPage(page, parent);
          this.commentsBusy = false;
          this.commentCache?.write(id, parent?.id || '', page).catch(() => {});
          hilog.info(0x0, TAG, 'Loaded %{public}d %{public}s, more=%{public}s',
            page.comments.length, parent ? 'replies' : 'comments', page.hasMore ? 'yes' : 'no');
          return;
        }
        if (requestMore && parent && !page.comments.length) {
          // Rehydrate the source thread if the user opened it from a cached later page.
          await this.detailsController.runJavaScript(readWatchComments(id, Math.max(target, this.comments.length), true));
        }
      } else if (parent && this.detailsReady && requestMore) {
        await this.detailsController.runJavaScript(readWatchComments(id, this.comments.length, true));
      }
    } catch (_) {
      // The web source builds comment continuations asynchronously.
    }
    if (this.commentGeneration !== generation) {
      return;
    }
    if (attempt >= 14 || (!parent && this.commentNotice)) {
      this.commentsBusy = false;
      this.commentsRetry = parent ? this.repliesHasMore || this.replies.length === 0 :
        !this.commentNotice && (this.commentsHasMore || this.comments.length === 0);
      return;
    }
    this.commentTimer = setTimeout(() => this.pollComments(id, target, generation, attempt + 1, parent), 500);
  }

  private async reactToComment(comment: WebComment, action: string): Promise<void> {
    if (!this.params?.id || this.commentActionBusy) {
      return;
    }
    const generation = this.commentGeneration;
    this.commentActionBusy = true;
    this.commentFeedback = '';
    try {
      const result = await this.detailsController.runJavaScript(watchCommentAction(this.params.id, comment.id, action));
      if (generation !== this.commentGeneration) {
        return;
      }
      if (result.includes('sent')) {
        const parent = this.replyParent;
        if (parent?.id === comment.id) {
          const raw = await this.detailsController.runJavaScript(readWatchComments(this.params.id,
            Math.max(COMMENT_PAGE_SIZE, this.comments.length), false));
          const fresh = decodeWatchComments(raw)?.comments.find(item => item.id === parent.id);
          if (fresh && generation === this.commentGeneration) {
            this.replyParent = fresh;
          }
        } else {
          this.loadCommentPage(Math.max(COMMENT_PAGE_SIZE, parent ? this.replies.length : this.comments.length));
        }
      } else {
        this.commentFeedback = result.includes('sign-in') ? tr('登录 YouTube 后可互动', this.uiLocale) : tr('暂时无法操作这条评论', this.uiLocale);
      }
    } catch (_) {
      if (generation === this.commentGeneration) {
        this.commentFeedback = tr('暂时无法操作这条评论', this.uiLocale);
      }
    } finally {
      this.commentActionBusy = false;
    }
  }

  private beginReply(comment: WebComment): void {
    if (!this.replyParent) {
      this.openReplies(comment);
    }
    this.replyDraftTo = comment;
    this.replyDraft = '';
    this.commentFeedback = '';
  }

  private cancelReply(): void {
    this.replyDraft = '';
    this.replyDraftTo = undefined;
  }

  private async submitReply(): Promise<void> {
    const recipient = this.replyDraftTo;
    const message = this.replyDraft.trim();
    if (!recipient || !message || this.commentActionBusy || !this.params?.id) {
      return;
    }
    const generation = this.commentGeneration;
    this.commentActionBusy = true;
    try {
      const result = await this.detailsController.runJavaScriptExt(postWatchReply(this.params.id, recipient.id, message));
      if (generation !== this.commentGeneration) {
        return;
      }
      if (result.getString() === 'sent') {
        this.cancelReply();
        this.commentFeedback = tr('已提交给 YouTube', this.uiLocale);
        this.loadCommentPage(Math.max(COMMENT_PAGE_SIZE, this.replies.length));
      } else {
        this.commentFeedback = result.getString() === 'sign-in' ? tr('登录 YouTube 后可回复', this.uiLocale) : tr('暂时无法发送回复，草稿已保留', this.uiLocale);
      }
    } catch (_) {
      if (generation === this.commentGeneration) {
        this.commentFeedback = tr('暂时无法发送回复，草稿已保留', this.uiLocale);
      }
    } finally {
      this.commentActionBusy = false;
    }
  }

  private async interact(action: string): Promise<void> {
    if (this.likeBusy || !this.params?.id) {
      return;
    }
    if (!this.detailsReady) {
      this.feedback = tr('正在连接 YouTube，请稍后再试。', this.uiLocale);
      return;
    }
    const label = action === 'subscribe' ? tr('订阅', this.uiLocale) : (action === 'dislike' ? tr('点踩', this.uiLocale) : tr('点赞', this.uiLocale));
    this.feedback = '';
    this.likeBusy = true;
    try {
      const result = await this.detailsController.runJavaScript(toggleWatchAction(this.params.id, action));
      if (result === '"sign-in"' || result === 'sign-in') {
        this.feedback = tr('登录 YouTube 后可以', this.uiLocale) + label + '。';
      } else if (result === '"sent"' || result === 'sent') {
        const previous = this.interactionState(action);
        for (let attempt = 0; attempt < 4; attempt++) {
          await new Promise<void>(resolve => { setTimeout(resolve, 350); });
          const updated = decodeWatchDetails(
            await this.detailsController.runJavaScript(readWatchDetails(this.params.id)));
          if (updated) {
            this.showDetails(updated);
            if (this.interactionState(action) !== previous) {
              return;
            }
          }
        }
        this.feedback = tr('YouTube 暂未确认', this.uiLocale) + label + tr('状态。', this.uiLocale);
      } else {
        this.feedback = tr('YouTube 暂时无法处理', this.uiLocale) + label + '。';
      }
    } catch (_) {
      this.feedback = tr('YouTube 暂时无法处理', this.uiLocale) + label + '。';
    } finally {
      this.likeBusy = false;
    }
  }

  private interactionState(action: string): boolean {
    if (action === 'subscribe') {
      return this.subscribed;
    }
    return action === 'dislike' ? this.disliked : this.liked;
  }

  private async shareVideo(): Promise<void> {
    const id = this.params?.id;
    if (!id) {
      return;
    }
    try {
      const data = new systemShare.SharedData({
        utd: uniformTypeDescriptor.UniformDataType.HYPERLINK,
        content: EMBED_ORIGIN + '/watch?v=' + id,
        title: this.title || 'YouTube'
      });
      const controller = new systemShare.ShareController(data);
      await controller.show(this.getUIContext().getHostContext() as common.UIAbilityContext, {
        previewMode: systemShare.SharePreviewMode.DEFAULT,
        selectionMode: systemShare.SelectionMode.SINGLE
      });
    } catch (_) {
      this.feedback = tr('暂时无法打开系统分享。', this.uiLocale);
    }
  }

  private openRelated(video: RelatedVideo): void {
    this.onOpenRelated({ id: video.id, title: video.title, kids: false });
  }

  private async openOfficialVideo(): Promise<void> {
    const id = this.params?.id;
    if (!id) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const want: Want = { action: 'ohos.want.action.viewData', uri: EMBED_ORIGIN + '/watch?v=' + id };
    try {
      await context.startAbility(want);
    } catch (_) {
      this.feedback = tr('无法打开 YouTube 网页。', this.uiLocale);
    }
  }

  private async openInitialVideo(): Promise<void> {
    const id = this.params?.id || '';
    const generation = this.generation;
    let start = this.initialVideo.shorts ? this.shortResume : 0;
    if (id && !this.initialVideo.shorts && AppStorage.get<boolean>('qtubeResumeEnabled') !== false) {
      start = await this.progressStore?.read(id).catch(() => 0) ?? 0;
    }
    if (generation === this.generation) {
      this.openLink(id, start);
    }
  }

  private saveCheckpoint(force: boolean = false): void {
    const id = this.params?.id;
    if (!id || !this.playbackStarted || this.duration <= 0) {
      return;
    }
    const now = Date.now();
    if (force || now - this.checkpointAt >= 5000) {
      this.checkpointAt = now;
      const position = this.nativeVisible ? this.nativeControl?.currentTime() ?? this.playbackTime : this.playbackTime;
      if (AppStorage.get<boolean>('qtubeResumeEnabled') !== false) {
        this.progressStore?.save(id, position, this.duration).catch(() => {});
      }
      this.historyStore?.record(id, this.title, this.channel, position, this.duration).catch(() => {});
    }
  }

  private usesNativePlayback(): boolean {
    return !!this.params?.localPath || (AppStorage.get<string>('qtubeMseSource') === 'rolling' && !this.officialControls);
  }

  private openLocalVideo(start: number, autoplay: boolean): void {
    this.localCompleted = false;
    this.stopPlayerPolling();
    this.closeRelay();
    this.requestedStart = start;
    this.requestedAutoplay = autoplay;
    this.playerError = '';
    this.playbackTime = start;
    this.duration = this.params?.localDuration ?? 0;
    this.playerReady = false;
    this.isPaused = !autoplay;
    this.isPlaying = false;
    if (!this.startSurfacePlayback(this.generation)) {
      this.playerError = tr('无法打开此下载', this.uiLocale);
      return;
    }
    this.pollLocalVideo(this.generation);
  }

  private pollLocalVideo(generation: number): void {
    const native = this.nativeControl;
    if (generation !== this.generation || !(native instanceof MpvControlPlayer) || !native.isActive()) {
      return;
    }
    this.playerReady = this.nativeVisible;
    this.playbackStarted = this.nativeVisible;
    if (this.localCompleted) {
      return;
    }
    this.playbackTime = this.nativeVisible ? native.currentTime() : this.requestedStart;
    this.isPlaying = native.isPlaying();
    this.isPaused = !native.shouldPlay();
    const aspect = native.videoAspect();
    if (aspect > 0 && Number.isFinite(aspect)) {
      this.videoAspect = aspect;
    }
    this.backgroundPlayback?.reportTimeline(this.playbackTime, this.duration, this.rate);
    if (this.isPlaying) {
      this.saveCheckpoint();
    }
    this.timer = setTimeout(() => this.pollLocalVideo(generation), 350);
  }

  private openLink(link: string, start: number = 0, autoplay: boolean = true, keepAudio: boolean = false): void {
    if (this.params?.localPath) {
      this.openLocalVideo(start, autoplay);
      return;
    }
    const fragmentMode = AppStorage.get<string>('qtubeMseSource');
    const id = fragmentMode === 'youtube' ? FRAGMENT_VIDEO_ID : parseVideoId(link);
    if (!id) {
      this.playerError = tr('此视频链接无效', this.uiLocale);
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (!context) {
      return;
    }
    this.stopPlayerPolling();
    this.webRecoveryUntil = 0;
    this.playbackStarted = false;
    this.requestedStart = start;
    this.requestedAutoplay = autoplay;
    this.restartingAudioForSeek = keepAudio;
    this.foregroundHandoffAt = 0;
    this.nextStarted = false;
    this.backgroundPlayback?.reportTimeline(start);
    if (!this.standby) {
      this.systemPip = false;
    }
    this.pipBridgeReady = false;
    this.videoCodec = '';
    this.pipSequence = 0;
    this.playerReady = false;
    this.nativeVideoHeight = 0;
    if (!keepAudio) {
      this.backgroundPlayback?.update(false, this.title);
    }
    this.isPlaying = false;
    this.isPaused = false;
    this.isWaitingToPlay = false;
    this.resuming = false;
    this.playbackTime = start;
    this.rate = 1;
    this.rates = [1];
    this.captionSize = -9;
    if (!keepAudio) {
      this.duration = 0;
    }
    this.dragging = false;
    this.pendingSeekUntil = 0;
    this.playerError = '';
    this.usingDirectPlayer = false;
    this.usingFragments = false;
    this.pendingFragments = undefined;
    this.closeRelay();
    const appOrigin = 'https://' + context.applicationInfo.name.toLowerCase();
    try {
      this.controller.setAudioMuted(this.usesNativePlayback());
      if (fragmentMode === 'fixture') {
        this.controller.loadUrl(FRAGMENT_FIXTURE);
      } else if (this.usesNativePlayback()) {
        // The /embed/ player client is blocked for flagged exit IPs; capture
        // fragments from the desktop watch page instead.
        const preroll = this.requestedQuality && this.requestedQuality !== 'auto' ? 22 : 3;
        const sourceStart = Math.max(0, start - preroll);
        const height = Number.parseInt(STREAM_QUALITIES.find(
          option => option.value === this.requestedQuality)?.label || '0') || 0;
        const quality = this.requestedQuality && this.requestedQuality !== 'auto' ? this.requestedQuality : '';
        this.controller.loadUrl(youtubeLocalizedUrl(EMBED_ORIGIN + '/watch?v=' + id + '&t=' +
          Math.floor(sourceStart) + '&qtubeStart=' + start.toFixed(3) +
          (height > 0 ? '&qtubeHeight=' + height.toString() : '') +
          (quality ? '&qtubeQuality=' + quality : '')));
      } else {
        this.controller.loadData(playerPage(id, this.origin, appOrigin, this.officialControls, start, autoplay,
          this.captionsRequested, this.preferAvc, false, youtubeLocaleParams(),
          this.requestedQuality, start), 'text/html', 'UTF-8',
          appOrigin + '/watch-player', appOrigin + '/watch-player');
      }
      this.pollPlayer(this.generation, 0, start, autoplay);
    } catch (_) {
      if (this.usesNativePlayback()) {
        this.failNativePlayback();
      } else {
        this.loadDirectPlayer(id, appOrigin, start, autoplay);
      }
    }
  }

  private loadDirectPlayer(id: string, appOrigin: string, start: number, autoplay: boolean): void {
    this.stopPlayerPolling();
    this.usingDirectPlayer = true;
    try {
      this.controller.loadUrl(this.origin + '/embed/' + id + '?playsinline=1&fs=1&controls=1&start=' +
        Math.floor(start).toString() + '&autoplay=' + (autoplay ? '1' : '0') +
        (this.captionsRequested ? '&cc_load_policy=1' : ''),
        [{ headerKey: 'Referer', headerValue: appOrigin }]);
    } catch (_) {
      this.playerError = tr('播放器加载失败，请重试。', this.uiLocale);
    }
  }

  private stopPlayerPolling(): void {
    this.generation++;
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  private fragmentScripts(): ScriptItem[] {
    const quality = AppStorage.get<string>('qtubePlaybackQuality') ?? DEFAULT_QUALITY;
    const playerScript = 'globalThis.qtubePreferredQuality = ' + JSON.stringify(quality) + ';\n' + PIP_FRAME_SCRIPT;
    const scripts: ScriptItem[] = [{ script: playerScript, scriptRules: PIP_ORIGINS }];
    const mode = AppStorage.get<string>('qtubeMseSource');
    if (!mode) {
      return scripts;
    }
    const context = this.getUIContext().getHostContext();
    if (context) {
      const bytes = context.resourceManager.getRawFileContentSync('fragment-probe.js');
      let flag = '';
      if (mode === 'rolling' || mode === 'audio') {
        flag = 'globalThis.qtubeRolling = true;\n';
      }
      if (mode === 'rolling') {
        flag += 'globalThis.qtubeWatchSource = true;\n';
      }
      if (mode === 'audio') {
        flag += 'globalThis.qtubeAudioRelay = true;\n';
        const requests = context.resourceManager.getRawFileContentSync('audio-only-request.js');
        scripts.push({ script: new util.TextDecoder().decodeToString(requests),
          scriptRules: ['https://www.youtube.com'] });
      }
      scripts.push({ script: flag + new util.TextDecoder().decodeToString(bytes), scriptRules:
        ['https://com.cex.qtube', 'https://www.youtube.com', 'http://127.0.0.1:39334'] });
    }
    return scripts;
  }

  private downloadScripts(): ScriptItem[] {
    // Downloads reuse the desktop watch-page source mechanism, independent of
    // the configured playback source: the /embed/ player client can be blocked
    // for flagged exit IPs while /watch keeps serving AVC+AAC fragments.
    const scripts: ScriptItem[] = [];
    const context = this.getUIContext().getHostContext();
    if (context) {
      const bytes = context.resourceManager.getRawFileContentSync('fragment-probe.js');
      scripts.push({
        script: 'globalThis.qtubeRolling = true;\nglobalThis.qtubeWatchSource = true;\n' +
          'window.qtubeFileDownload = true;\n' + new util.TextDecoder().decodeToString(bytes),
        scriptRules: ['https://www.youtube.com', 'https://www.youtube-nocookie.com']
      });
    }
    return scripts;
  }

  private backgroundChanged(): void {
    this.foregroundHandoffAt = 0;
    if (this.inBackground) {
      this.saveCheckpoint(true);
    }
    if (!this.inBackground) {
      this.backgroundHandoffRequested = false;
      return;
    }
    this.backgroundHandoffRequested = this.playbackStarted && this.isPlaying && !this.isPaused;
    if (this.backgroundHandoffRequested) {
      hilog.info(0x0, 'QtubeRelay', 'Background transition requested');
      this.startAudioHandoff(this.generation);
    }
  }

  private async startAudioHandoff(generation: number): Promise<void> {
    if (generation !== this.generation || this.usingFragments || (this.systemPip && !this.standby) ||
      (this.minimized && !this.usesNativePlayback()) || this.officialControls ||
      !this.relay || !this.relayUrl || !this.relay.hasStartupWindow(this.standby ? 6 : 12)) {
      return;
    }
    if (this.usesNativePlayback()) {
      this.relayTimelineBase = this.relay.beginNear(this.requestedStart, true, this.previousQuality !== undefined ? 8 : 3);
      this.usingFragments = this.startSurfacePlayback(generation);
      return;
    }
    const deferred = AppStorage.get<boolean>('qtubeDeferredRelay') === true;
    if (!deferred && !this.restartingAudioForSeek && (!this.playbackStarted || this.isPaused)) {
      return;
    }
    if (deferred && (!this.inBackground || (!this.backgroundHandoffRequested && !this.restartingAudioForSeek))) {
      return;
    }
    this.relayTimelineBase = this.relay.beginNear(this.playbackTime);
    this.usingFragments = true;
    hilog.info(0x0, 'QtubeRelay', 'Starting native playback at seconds=%{public}d', Math.floor(this.playbackTime));
    try {
      const result = await this.controller.runJavaScriptExt('window.qtubeStartRelay?.(' + JSON.stringify(FRAGMENT_SOURCE) + ') ?? false');
      if (generation === this.generation && !result.getBoolean()) {
        this.usingFragments = false;
      }
    } catch (_) {
      if (generation === this.generation) {
        this.usingFragments = false;
      }
    }
  }

  private startSurfacePlayback(generation: number): boolean {
    const source = this.params?.localPath || this.relayUrl;
    if (!this.nativeSurfaceId || !source) {
      return false;
    }
    const native = new MpvControlPlayer(source, this.nativeSurfaceId, this.requestedAutoplay && !this.standby,
      this.relayTimelineBase, this.requestedStart, this.nativeSurfaceWidth, this.nativeSurfaceHeight,
      this.backgroundPlayback);
    hilog.info(0x0, 'QtubeRelay', 'Starting libmpv directly at %{public}d ms, source starts at %{public}d ms',
      Math.round(this.requestedStart * 1000), Math.round(this.relayTimelineBase * 1000));
    this.nativeControl = native;
    this.nativeStartAt = Date.now();
    this.nativeProgressAt = this.nativeStartAt;
    this.lastNativeProgress = this.relayTimelineBase;
    native.setStartHandler(() => {
      if (generation === this.generation && this.nativeControl === native) {
        if (this.previousQuality !== undefined && Math.abs(native.currentTime() - this.requestedStart) > 1.25) {
          this.restorePreviousQuality();
          return;
        }
        this.restartingAudioForSeek = false;
        this.nativeVisible = true;
        if (this.standby) {
          hilog.info(0, 'QtubeShorts', 'Next media buffered');
        } else {
          this.onPlaybackReady(this.initialVideo.id);
        }
        this.previousQuality = undefined;
        hilog.info(0x0, 'QtubeRelay', 'libmpv output ready at %{public}d ms',
          Math.round(native.currentTime() * 1000));
      }
    });
    native.setCompletionHandler(() => {
      if (generation === this.generation && this.nativeControl === native) {
        this.finishNativePlayback(native);
      }
    });
    native.setFailureHandler(() => {
      if (generation === this.generation && this.nativeControl === native) {
        if (this.params?.localPath) {
          this.stopPlayerPolling();
          this.closeRelay();
          this.backgroundPlayback?.update(false, this.title);
          this.playerError = tr('无法播放此下载', this.uiLocale);
        } else {
          this.resumeStalledNativePlayback(Math.max(this.requestedStart, native.currentTime()));
        }
      }
    });
    this.publishMediaPresentation();
    return true;
  }

  private failNativePlayback(): void {
    if (this.restorePreviousQuality()) {
      return;
    }
    this.stopPlayerPolling();
    this.closeRelay();
    this.backgroundPlayback?.update(false, this.title);
    this.playerError = tr('原生播放器暂时无法播放此视频，可在 YouTube 打开。', this.uiLocale);
    this.showVideoControls();
  }

  private finishNativePlayback(native: NativeControlPlayer | MpvControlPlayer): void {
    const time = native.currentTime();
    if (!this.params?.localPath && this.duration > 0 && time + 0.85 < this.duration) {
      this.resumeStalledNativePlayback(time);
      return;
    }
    this.playbackStarted = true;
    if (this.params?.localPath && this.params.id) {
      this.localCompleted = true;
      this.progressStore?.save(this.params.id, this.duration, this.duration).catch(() => {});
      this.playbackTime = this.duration;
      this.isPaused = true;
      this.isPlaying = false;
      native.setPlayingFromSession(false);
      this.showVideoControls();
      return;
    }
    this.saveCheckpoint(true);
    if (this.initialVideo.shorts) {
      native.setPlayingFromSession(false);
      this.playNextRecommendation();
    } else if (!this.playNextRecommendation()) {
      native.setPlayingFromSession(false);
    }
  }

  private checkNativePlayback(native: NativeControlPlayer | MpvControlPlayer): boolean {
    const now = Date.now();
    const time = native.currentTime();
    if (!this.nativeVisible && native.shouldPlay() && now - this.nativeStartAt >= 16000) {
      this.resumeStalledNativePlayback(Math.max(this.requestedStart, time));
      return true;
    }
    if (!this.nativeVisible || !native.shouldPlay() || time > this.lastNativeProgress + 0.1 ||
      time < this.lastNativeProgress || this.duration <= 0) {
      this.lastNativeProgress = time;
      this.nativeProgressAt = now;
      return false;
    }
    const finished = this.relay?.isFinished() === true;
    if (now - this.nativeProgressAt < (finished ? 4500 : 12000)) {
      return false;
    }
    if (finished && time + 0.85 >= this.duration) {
      const generation = this.generation;
      this.finishNativePlayback(native);
      return generation !== this.generation;
    }
    this.resumeStalledNativePlayback(time);
    return true;
  }

  private resumeStalledNativePlayback(time: number): void {
    if (this.restorePreviousQuality()) {
      return;
    }
    hilog.warn(0x0, 'QtubeRelay', 'Native stream stalled at %{public}d of %{public}d',
      Math.floor(time), Math.floor(this.duration));
    if (this.usesNativePlayback()) {
      if (this.retriedNativePlayback) {
        this.failNativePlayback();
      } else {
        const keepAudio = this.inBackground && this.nativeControl?.shouldPlay() === true;
        this.retriedNativePlayback = true;
        this.openLink(this.params?.id || '', time, this.requestedAutoplay, keepAudio);
      }
      return;
    }
    const retryNative = this.inBackground && !this.retriedNativePlayback;
    this.retriedNativePlayback = true;
    this.relaySuppressed = !retryNative;
    this.openLink(this.params?.id || '', time, true, retryNative);
    if (!retryNative) {
      this.webRecoveryUntil = Date.now() + 12000;
    }
  }

  private async restoreAudioRelayVideo(generation: number): Promise<boolean> {
    const native = this.nativeControl;
    if (this.inBackground || !this.usingFragments || !this.relay || !native?.isActive() ||
      AppStorage.get<string>('qtubeMseSource') !== 'audio' ||
      AppStorage.get<boolean>('qtubeDeferredRelay') !== true || this.readingFragments) {
      return false;
    }
    const time = native.currentTime();
    const playing = native.shouldPlay();
    const now = Date.now();
    if (!this.foregroundHandoffAt || now - this.foregroundHandoffAt > 3200) {
      this.foregroundHandoffAt = now;
      const target = Math.min(Math.max(time, this.duration ? this.duration - 0.4 : time), time + (playing ? 0.7 : 0));
      await this.controller.runJavaScript('window.qtubePrepareForeground?.(' + target + ',' + playing + ')');
    }
    const restored = await this.controller.runJavaScriptExt('window.qtubeCommitForeground?.(' + time + ',' + playing + ') ?? false');
    if (generation !== this.generation || this.inBackground || !restored.getBoolean()) {
      return false;
    }
    this.usingFragments = false;
    this.foregroundHandoffAt = 0;
    this.closeRelay();
    hilog.info(0x0, 'QtubeRelay', 'Foreground handoff resumed at seconds=%{public}d', Math.floor(time));
    return true;
  }

  private closeRelay(): void {
    this.nativeVisible = false;
    const pip = this.nativePip;
    this.nativePip = undefined;
    pip?.stopPiP().catch(() => {});
    const relay = this.relay;
    this.relay = undefined;
    this.relayUrl = '';
    this.relayTimelineBase = 0;
    if (relay || this.params?.localPath) {
      const native = this.nativeControl;
      this.nativeControl = undefined;
      native?.release();
      relay?.close();
    }
  }

  private async readFragmentBytes(object: string, size: number, generation: number): Promise<Uint8Array> {
    const bytes = new Uint8Array(size);
    const chunkLimit = 128 * 1024;
    for (let offset = 0; offset < size && generation === this.generation; offset += chunkLimit) {
      const length = Math.min(chunkLimit, size - offset);
      const result = await this.controller.runJavaScriptExt(object + '.read(' + offset + ',' + length + ')');
      const part = new Uint8Array(result.getArrayBuffer());
      if (part.length !== length) {
        throw new Error('Incomplete fragment transfer');
      }
      bytes.set(part, offset);
    }
    return bytes;
  }

  private async feedRollingPlayback(generation: number, duration: number): Promise<void> {
    if (this.readingFragments || this.relaySuppressed || !duration) {
      return;
    }
    this.readingFragments = true;
    try {
      for (let n = 0; n < 6 && generation === this.generation; n++) {
        const reply = await this.controller.runJavaScript(
          'JSON.stringify(window.qtubeRollingProbe?.next(' + duration + ') ?? [])');
        const body = reply.startsWith('"') ? JSON.parse(reply) as string : reply;
        const packet = JSON.parse(body) as Array<number | boolean>;
        const size = Number(packet[0]);
        if (size === 0 && packet[3] === true && this.relay) {
          this.relay.finish();
          await this.controller.runJavaScript('window.qtubeRollingProbe?.commit()');
          break;
        }
        if (!Number.isInteger(size) || size <= 0 || size > 12 * 1024 * 1024) {
          break;
        }
        const init = packet[2] === true;
        const bytes = await this.readFragmentBytes('window.qtubeRollingProbe', size, generation);
        if (generation !== this.generation) {
          return;
        }
        if (init) {
          hilog.info(0x0, 'QtubeRelay', 'Opening stream for initialization bytes=%{public}d', size);
          const context = this.getUIContext().getHostContext();
          const relay = new FragmentPlaylist(this.usesNativePlayback() ? context?.cacheDir : undefined);
          this.relay = relay;
          try {
            this.relayUrl = await relay.open();
          } catch (error) {
            relay.close();
            if (this.relay === relay) {
              this.relay = undefined;
            }
            throw new Error(String(error));
          }
          if (generation !== this.generation) {
            relay.close();
            return;
          }
          relay.setInit(bytes, Number(packet[5]) || 0);
          hilog.info(0x0, 'QtubeRelay', 'Loopback stream opened');
        } else {
          await this.relay?.append(bytes, Number(packet[1]), packet[3] === true);
          if (generation !== this.generation) {
            return;
          }
          if (this.usesNativePlayback() && (Math.abs(Number(packet[6])) > 0.04 || Math.abs(Number(packet[7])) > 0.04)) {
            hilog.warn(0x0, 'QtubeRelay', 'Fragment gap video=%{public}d ms audio=%{public}d ms',
              Math.round(Number(packet[6]) * 1000), Math.round(Number(packet[7]) * 1000));
          }
          if (packet[4] === true) {
            hilog.info(0x0, 'QtubeRelay', 'Published audio-only fragment');
          }
        }
        await this.controller.runJavaScript('window.qtubeRollingProbe?.commit()');
      }
      if (generation !== this.generation || !this.relay) {
        return;
      }
      if (this.usesNativePlayback() && this.relay.hasStartupWindow(this.standby ? 6 : 12) &&
        !this.usingFragments && this.nativeSurfaceId) {
        await this.controller.runJavaScript('window.qtubeIdleSource?.()');
        if (this.standby) {
          hilog.info(0, 'QtubeShorts', 'Next source has startup fragments');
        }
      }
      await this.startAudioHandoff(generation);
      const native = this.nativeControl;
      const mode = AppStorage.get<string>('qtubeMseSource');
      if (generation === this.generation && this.usingFragments &&
        (mode === 'rolling' ? native?.shouldPlay() : native?.isPlaying()) &&
        (mode === 'rolling' ? this.nativeVisible :
          AppStorage.get<boolean>('qtubeDeferredRelay') !== true || this.inBackground)) {
        await this.controller.runJavaScript('window.qtubeRollingProbe?.requestMore(' + (native?.currentTime() ?? 0) +
          ',' + duration + ')');
      }
    } catch (error) {
      hilog.warn(0x0, 'QtubeRelay', 'Fragment feed error %{public}s', String(error));
    } finally {
      this.readingFragments = false;
    }
  }

  private async tryFragmentPlayback(generation: number): Promise<void> {
    if (!AppStorage.get<string>('qtubeMseSource') || this.readingFragments || this.usingFragments) {
      return;
    }
    this.readingFragments = true;
    try {
      const size = (await this.controller.runJavaScriptExt('window.qtubeFragmentProbe?.prepare() || 0')).getNumber();
      if (!Number.isInteger(size) || size <= 0 || size > 24 * 1024 * 1024) {
        return;
      }
      const merged = await this.readFragmentBytes('window.qtubeFragmentProbe', size, generation);
      if (generation === this.generation) {
        this.usingFragments = true;
        this.pendingFragments = merged;
        this.backgroundPlayback?.update(false, this.title);
        hilog.info(0x0, 'QtubeTakeover', 'Assembled MP4 in app bytes=%{public}d mode=%{public}s', size,
          AppStorage.get<string>('qtubeMseSource') ?? '');
        this.controller.loadData(fragmentPlayerPage(), 'text/html', 'UTF-8',
          'https://com.cex.qtube/fragment-player', 'https://com.cex.qtube/fragment-player');
      }
    } catch (error) {
      hilog.warn(0x0, 'QtubeTakeover', 'Fragment transfer failed %{public}s', (error as Error).message);
    } finally {
      this.readingFragments = false;
    }
  }

  private playNextRecommendation(): boolean {
    if (this.nextStarted || !this.playbackStarted || this.params?.localPath) {
      return false;
    }
    if (this.initialVideo.shorts) {
      this.nextStarted = this.onNextShort();
      return this.nextStarted;
    }
    const current = this.params?.id;
    const next = this.related.find(video => video.id !== current);
    if (!next) {
      return false;
    }
    this.nextStarted = true;
    hilog.info(0x0, 'QtubeRelay', 'Autoplaying next recommendation');
    this.onOpenRelated({ id: next.id, title: next.title, kids: false });
    return true;
  }

  private async pollPlayer(generation: number, attempt: number, start: number, autoplay: boolean): Promise<void> {
    if (generation !== this.generation) {
      return;
    }
    try {
      await this.restoreAudioRelayVideo(generation);
      if (generation !== this.generation) {
        return;
      }
      const sample = decodePlayer(await this.controller.runJavaScript(READ_PLAYER));
      if (generation !== this.generation) {
        return;
      }
      const mode = AppStorage.get<string>('qtubeMseSource');
      if (mode === 'rolling' || mode === 'audio') {
        if (!this.foregroundHandoffAt || this.inBackground) {
          this.feedRollingPlayback(generation, sample?.duration || this.duration);
        }
      } else if (attempt % 4 === 0) {
        this.tryFragmentPlayback(generation);
      }
      if (!this.usesNativePlayback() && this.preferAvc && !this.usingFragments && (sample?.error === 5 ||
        (autoplay && attempt >= 26 && sample?.state === 3 && sample.seconds === 0))) {
        hilog.info(0x0, TAG, 'AVC startup unavailable; using default codecs');
        this.preferAvc = false;
        this.openLink(this.params?.id || '', start, autoplay);
        return;
      }
      if (sample?.qualities?.length) {
        const levels = sample.qualities;
        const options = STREAM_QUALITIES.filter(option => levels.includes(option.value));
        if (options.map(option => option.value).join(',') !== this.supportedQualities.map(option => option.value).join(',')) {
          this.supportedQualities = options;
        }
      }
      if (this.usesNativePlayback()) {
        if (sample?.error && !this.nativeControl?.isActive()) {
          this.failNativePlayback();
          return;
        }
        if (sample?.duration) {
          this.duration = sample.duration;
        }
        const native = this.nativeControl;
        if (native?.isActive()) {
          if (this.checkNativePlayback(native)) {
            return;
          }
          this.playerReady = true;
          if (native instanceof MpvControlPlayer) {
            this.nativeVideoHeight = native.videoHeight();
            const aspect = native.videoAspect();
            if (aspect > 0 && Number.isFinite(aspect)) {
              this.videoAspectKnown = true;
              if (Math.abs(this.videoAspect - aspect) > 0.001) {
                this.videoAspect = aspect;
              }
            }
            if (this.initialVideo.shorts) {
              native.setCover(this.shortsFitsWindow() && !this.systemPip);
            }
          }
          this.isPlaying = native.isPlaying();
          const paused = !native.shouldPlay();
          if (paused && !this.isPaused) {
            this.showVideoControls();
          }
          this.isPaused = paused;
          this.isWaitingToPlay = !this.nativeVisible && !paused;
          this.playbackStarted = this.playbackStarted || this.nativeVisible;
          this.playbackTime = this.nativeVisible ? native.currentTime() : this.requestedStart;
          this.backgroundPlayback?.reportTimeline(this.playbackTime, this.duration, this.rate);
          if (native.isPlaying()) {
            this.saveCheckpoint();
          }
        } else if (attempt >= (this.previousQuality !== undefined ? 45 : 40)) {
          this.failNativePlayback();
          return;
        }
        this.timer = setTimeout(() => this.pollPlayer(generation, attempt + 1, start, autoplay), 500);
        return;
      }
      if (sample?.error === 153) {
        this.fallbackPlayer(start, autoplay);
        return;
      }
      if (sample && sample.error && this.usingFragments && this.relay) {
        this.relaySuppressed = true;
        this.openLink(this.params?.id || '', this.playbackTime);
        return;
      }
      if (sample && sample.error) {
        this.backgroundPlayback?.update(false, this.title);
        this.playerError = tr('YouTube 暂时无法播放此视频，可在 YouTube 打开。', this.uiLocale);
        return;
      }
      if (sample) {
        this.updatePictureInPicture(sample);
      }
      const native = this.nativeControl;
      if (native?.isActive() && this.checkNativePlayback(native)) {
        return;
      }
      if (sample && this.relay && this.usingFragments && native?.isActive() &&
        (mode === 'rolling' ? this.nativeVisible : native.isPlaying())) {
        sample.ready = true;
        sample.state = native.isPlaying() ? 1 : native.shouldPlay() ? 3 : 2;
        sample.seconds = native.currentTime();
      }
      if (sample?.ready) {
        if (this.webRecoveryUntil) {
          if (sample.state === 1 || Date.now() >= this.webRecoveryUntil) {
            if (sample.state === 1) {
              hilog.info(0x0, 'QtubeRelay', 'Web recovery playing at %{public}d', Math.floor(sample.seconds));
            }
            this.webRecoveryUntil = 0;
          } else if (!this.inBackground && attempt % 3 === 0 && sample.state !== 3) {
            this.controlPlayer('window.videoLinkPlayer?.setPlaying(true)');
          }
        }
        this.backgroundPlayback?.reportTimeline(sample.seconds, sample.duration, sample.rate);
        if (sample.state === 1 && sample.seconds > 0) {
          this.playbackStarted = true;
        }
        if (sample.state === 0 && this.playNextRecommendation()) {
          return;
        }
        this.playerReady = true;
        this.isPlaying = sample.state === 1 || sample.state === 3;
        const keepingAudioTask = this.restartingAudioForSeek || (this.relay && (this.usingFragments ||
          (mode === 'audio' && AppStorage.get<boolean>('qtubeInBackground') === true &&
            this.backgroundHandoffRequested && !this.systemPip && !this.minimized)));
        if (!this.nativeControl?.isActive() && !keepingAudioTask) {
          this.backgroundPlayback?.update(this.isPlaying && (sample.state === 1 || sample.seconds > 0),
            this.title || 'YouTube');
        }
        if (sample.state === 2 && !this.isPaused && !this.officialControls) {
          this.showVideoControls();
        }
        this.isPaused = sample.state === 2;
        this.isWaitingToPlay = sample.state <= 0 || sample.state === 5;
        if (this.resuming && (this.isPlaying || Date.now() >= this.resumeUntil)) {
          this.resuming = false;
        }
        this.duration = sample.duration;
        this.rate = sample.rate;
        this.captionSize = sample.captionSize;
        if (this.rates.join(',') !== sample.rates.join(',')) {
          this.rates = sample.rates;
        }
        if (Date.now() >= this.pendingSeekUntil) {
          this.playbackTime = sample.seconds;
        }
      }
    } catch (_) {
      // The document can be between navigations.
    }
    if (generation === this.generation) {
      if (!this.playerReady && attempt >= 20) {
        this.fallbackPlayer(start, autoplay);
      } else {
        this.timer = setTimeout(() => this.pollPlayer(generation, attempt + 1, start, autoplay), 500);
      }
    }
  }

  private fallbackPlayer(start: number, autoplay: boolean): void {
    const id = this.params?.id;
    const context = this.getUIContext().getHostContext();
    if (id && context) {
      this.loadDirectPlayer(id, 'https://' + context.applicationInfo.name.toLowerCase(), start, autoplay);
    }
  }

  private async controlPlayer(script: string): Promise<void> {
    try {
      await this.controller.runJavaScript(script);
    } catch (_) {
      this.feedback = tr('播放器正在加载，请稍后再试。', this.uiLocale);
    }
  }

  private seek(value: number, mode: SliderChangeMode): void {
    if (!this.playerReady || !Number.isFinite(value) || this.duration <= 0) {
      return;
    }
    this.seekPreview = Math.max(0, Math.min(value, this.duration));
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
      this.dragging = true;
      return;
    }
    if (mode === SliderChangeMode.Click && this.dragging) {
      return;
    }
    this.dragging = false;
    this.seekPlayback(this.seekPreview);
  }

  private seekPlayback(value: number): void {
    if (!Number.isFinite(value) || this.duration <= 0 || (!this.playerReady && !this.restartingAudioForSeek)) {
      return;
    }
    const target = Math.max(0, Math.min(value, Math.max(0, this.duration - 0.25)));
    if (this.params?.localPath) {
      this.openLocalVideo(target, !this.isPaused);
      return;
    }
    if (this.usingDirectPlayer) {
      this.openLink(this.params?.id || '', target, !this.isPaused);
      return;
    }
    if (this.restartingAudioForSeek || (this.nativeControl?.isActive() && this.relay)) {
      hilog.info(0x0, TAG, 'Seek to %{public}d ms', Math.round(target * 1000));
      const keepAudio = AppStorage.get<boolean>('qtubeInBackground') === true &&
        (this.restartingAudioForSeek || this.nativeControl?.isPlaying() === true);
      this.openLink(this.params?.id || '', target, keepAudio || !this.isPaused, keepAudio);
      return;
    }
    this.playbackTime = target;
    this.pendingSeekUntil = Date.now() + 1800;
    this.controlPlayer('window.videoLinkPlayer?.seek(' + target.toString() + ')');
  }

  private clockLabel(seconds: number): string {
    const whole = Math.max(0, Math.floor(seconds));
    const minutes = Math.floor(whole / 60);
    const remainder = (whole % 60).toString().padStart(2, '0');
    return minutes < 60 ? minutes.toString() + ':' + remainder :
      Math.floor(minutes / 60).toString() + ':' + (minutes % 60).toString().padStart(2, '0') + ':' + remainder;
  }

  private showVideoControls(): void {
    if (!this.videoControlsVisible) {
      this.getUIContext().animateTo({ duration: 150 }, () => { this.videoControlsVisible = true; });
    }
    clearTimeout(this.controlsTimer);
    if (this.initialVideo.shorts) {
      return;
    }
    this.controlsTimer = setTimeout(() => {
      if (this.menu || this.dragging || (this.isPaused && !this.resuming)) {
        this.showVideoControls();
      } else {
        this.getUIContext().animateTo({ duration: 180 }, () => { this.videoControlsVisible = false; });
      }
    }, VIDEO_CONTROLS_TIMEOUT);
  }

  private showsPauseCover(): boolean {
    return this.isPaused && !this.resuming && !this.minimized && !this.officialControls &&
      !this.usingDirectPlayer && !this.params?.localPath && !this.initialVideo.shorts;
  }

  private togglePlayback(): void {
    this.webRecoveryUntil = 0;
    clearTimeout(this.playerTapTimer);
    if (this.localCompleted) {
      this.openLocalVideo(0, true);
      return;
    }
    if (this.nativeControl?.isActive()) {
      this.requestedAutoplay = !this.nativeControl.shouldPlay();
      this.nativeControl.setPlayingFromSession(!this.nativeControl.shouldPlay());
      return;
    }
    if (this.usesNativePlayback()) {
      return;
    }
    if (!this.isPaused) {
      this.controlPlayer('window.videoLinkPlayer?.toggle()');
      return;
    }
    if (this.resuming) {
      return;
    }
    this.resuming = true;
    this.resumeUntil = Date.now() + 2200;
    const generation = this.generation;
    this.playerTapTimer = setTimeout(() => {
      if (generation === this.generation) {
        this.controlPlayer('window.videoLinkPlayer?.setPlaying(true)');
      }
    }, 100);
  }

  private updatePictureInPicture(sample: PlayerState): void {
    this.pipBridgeReady = sample.pipReady;
    this.videoCodec = sample.videoCodec;
    if (sample.pipSequence === this.pipSequence) {
      return;
    }
    this.pipSequence = sample.pipSequence;
    hilog.info(0x0, TAG, 'PiP %{public}s %{public}s', sample.pipStatus, sample.pipDetail);
    if (sample.pipStatus === 'entered') {
      this.systemPip = true;
      if (this.fullscreen) {
        this.nativeFullscreen = false;
        this.setFullscreen(false);
      }
    } else if (sample.pipStatus === 'left') {
      this.systemPip = false;
    } else if (sample.pipStatus === 'fallback') {
      this.openInAppMiniPlayer();
    } else if (sample.pipStatus === 'gesture-needed') {
      this.showPipMessage(tr('请再触摸一次视频画面，以开启系统画中画', this.uiLocale));
    }
  }

  private requestSystemPip(): void {
    if (this.nativeVisible && this.nativeControl?.isActive()) {
      this.startNativePip();
      return;
    }
    if (this.usesNativePlayback()) {
      this.showPipMessage(tr('播放器正在加载，请稍后开启画中画', this.uiLocale));
      return;
    }
    if (this.relay && this.usingFragments) {
      this.relaySuppressed = true;
      this.openLink(this.params?.id || '', this.playbackTime);
      this.showPipMessage(tr('已恢复网页播放，画面起播后可开启系统画中画', this.uiLocale));
      return;
    }
    if (this.pipBridgeReady && this.isPlaying) {
      if (!this.preferAvc && this.videoCodec && this.videoCodec !== 'avc') {
        this.preferAvc = true;
        this.openLink(this.params?.id || '', this.playbackTime);
        this.showPipMessage(tr('正在切换画中画兼容格式，起播后再点一次画中画', this.uiLocale));
        return;
      }
      this.controlPlayer('window.videoLinkPlayer?.requestPip()');
    } else {
      this.openInAppMiniPlayer();
    }
  }

  private async startNativePip(): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (!context || this.nativePip || this.openingNativePip) {
      return;
    }
    this.openingNativePip = true;
    const generation = this.generation;
    try {
      const pip = await PiPWindow.create({ context, componentController: this.nativeSurface,
        contentWidth: Math.max(1, Math.round(720 * this.videoAspect)), contentHeight: 720,
        templateType: PiPWindow.PiPTemplateType.VIDEO_PLAY, defaultWindowSizeType: 1 });
      if (generation !== this.generation) {
        return;
      }
      pip.setAutoStartEnabled(false);
      this.nativePip = pip;
      pip.on('stateChange', state => {
        if (this.nativePip !== pip) {
          return;
        }
        if (state === PiPWindow.PiPState.STARTED) {
          this.systemPip = true;
          if (this.fullscreen) {
            this.nativeFullscreen = false;
            this.setFullscreen(false);
          }
        } else if (state === PiPWindow.PiPState.STOPPED || state === PiPWindow.PiPState.ERROR) {
          this.nativePip = undefined;
          this.systemPip = false;
        }
        hilog.info(0x0, TAG, 'Native PiP state=%{public}d', state);
      });
      await pip.startPiP();
    } catch (_) {
      if (generation === this.generation) {
        this.nativePip = undefined;
        this.systemPip = false;
        this.openInAppMiniPlayer();
      }
    } finally {
      this.openingNativePip = false;
    }
  }

  private showPipMessage(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message });
    } catch (_) {
      // The watch page may have left the foreground.
    }
  }

  private openInAppMiniPlayer(): void {
    this.showPipMessage(tr('系统画中画暂不可用，已切换到应用内小窗', this.uiLocale));
    this.minimizePlayer();
  }

  private tapVideo(): void {
    if (this.initialVideo.shorts && !this.minimized) {
      if (this.videoControlsVisible) {
        this.videoControlsVisible = false;
        this.menu = '';
      } else {
        this.showVideoControls();
      }
      return;
    }
    if (this.showsPauseCover() || this.resuming) {
      this.showVideoControls();
      return;
    }
    const wasPlaying = this.isPlaying;
    const generation = this.generation;
    if (this.minimized) {
      this.minimized = false;
    } else {
      this.showVideoControls();
    }
    if (this.usingDirectPlayer || !this.playerReady) {
      return;
    }
    // ArkWeb also forwards the tap to the embed. Keep the prior playback state after it handles the tap.
    clearTimeout(this.playerTapTimer);
    this.playerTapTimer = setTimeout(() => {
      if (this.generation === generation) {
        this.controlPlayer('window.videoLinkPlayer?.setPlaying(' + (wasPlaying ? 'true' : 'false') + ')');
      }
    }, 230);
  }

  private shortsFitsWindow(): boolean {
    return this.initialVideo.shorts === true && !this.minimized && this.availableWidth > 0 &&
      this.availableHeight > 0 && (this.availableWidth >= this.availableHeight) === (this.videoAspect >= 1);
  }

  private syncShortsWindow(): void {
    if (!this.initialVideo.shorts || this.nativeFullscreen) {
      return;
    }
    const immersive = this.shortsWindowActive && !this.systemPip && this.shortsFitsWindow();
    if (this.shortsImmersive === immersive) {
      return;
    }
    this.shortsImmersive = immersive;
    const context = this.getUIContext().getHostContext();
    if (context) {
      window.getLastWindow(context).then(async mainWindow => {
        if (this.shortsImmersive === immersive) {
          await mainWindow.setWindowLayoutFullScreen(immersive);
          if (this.shortsImmersive === immersive) {
            await mainWindow.setWindowSystemBarEnable(immersive ? [] : ['status', 'navigation']);
          }
        }
      }).catch(() => {});
    }
  }

  private async setShortsOrientation(orientation: window.Orientation): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (context) {
      try {
        const mainWindow = await window.getLastWindow(context);
        await mainWindow.setPreferredOrientation(orientation);
      } catch (_) {
        // The layout still adapts to the current orientation.
      }
    }
  }

  private async setFullscreen(entered: boolean): Promise<void> {
    this.fullscreen = entered;
    clearTimeout(this.controlsTimer);
    this.videoControlsVisible = false;
    this.menu = '';
    if (entered && this.isPaused && !this.officialControls) {
      this.showVideoControls();
    }
    const context = this.getUIContext().getHostContext();
    if (!context) {
      return;
    }
    try {
      const mainWindow = await window.getLastWindow(context);
      if (this.fullscreen !== entered) {
        return;
      }
      const immerseShort = !entered && this.shortsWindowActive && !this.systemPip && this.shortsFitsWindow();
      this.shortsImmersive = !!immerseShort;
      await mainWindow.setWindowLayoutFullScreen(entered || !!immerseShort);
      if (entered) {
        await mainWindow.setWindowSystemBarEnable([]);
        await mainWindow.setPreferredOrientation(this.initialVideo.shorts && this.videoAspect < 1 ?
          window.Orientation.PORTRAIT : window.Orientation.LANDSCAPE);
      } else {
        await mainWindow.setPreferredOrientation(this.initialVideo.shorts ?
          window.Orientation.AUTO_ROTATION_RESTRICTED : window.Orientation.UNSPECIFIED);
        await mainWindow.setWindowSystemBarEnable(immerseShort ? [] : ['status', 'navigation']);
      }
      hilog.info(0x0, TAG, 'Fullscreen %{public}s', entered ? 'entered' : 'exited');
    } catch (_) {
      hilog.warn(0x0, TAG, 'Fullscreen window transition unavailable');
    }
  }

  private handleBack(): boolean {
    if (this.initialVideo.shorts && this.commentsOpen) {
      if (this.replyParent) {
        this.backToComments();
      } else {
        this.closeComments();
      }
      return true;
    }
    if (this.fullscreen && this.fullScreenExit) {
      this.fullScreenExit.exitFullScreen();
      return true;
    }
    if (this.nativeFullscreen) {
      this.nativeFullscreen = false;
      this.setFullscreen(false);
      return true;
    }
    if (this.minimized) {
      this.minimized = false;
      return true;
    }
    if (this.replyParent) {
      this.backToComments();
      return true;
    }
    if (this.commentsOpen) {
      this.closeComments();
      return true;
    }
    this.onClose();
    return true;
  }

  private handleVideoSwipe(offset: number): void {
    if (Math.abs(offset) < 32) {
      return;
    }
    if (offset > 0) {
      this.minimizePlayer();
    } else if (this.minimized) {
      this.minimized = false;
    } else if (!this.fullscreen) {
      this.nativeFullscreen = true;
      this.setFullscreen(true);
    }
  }

  private minimizePlayer(): void {
    this.menu = '';
    if (this.fullscreen) {
      this.handleBack();
    }
    this.minimized = true;
  }

  private switchPlayerControls(official: boolean): void {
    this.menu = '';
    this.officialControls = official;
    if (!official) {
      this.captionsRequested = false;
    }
    this.openLink(this.params?.id || '', this.playbackTime, this.isPlaying);
  }

  @Builder
  videoHeader() {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor([SURFACE])
      }.width(36).height(36).backgroundColor(Color.Transparent).systemMaterial(this.transportGlass)
        .accessibilityText(this.fullscreen ? tr('退出全屏', this.uiLocale) : tr('返回', this.uiLocale)).onClick(() => this.handleBack())
      Blank()
      if (this.officialControls && !this.usingDirectPlayer) {
        Button(tr('返回应用控件', this.uiLocale), { type: ButtonType.Capsule })
          .height(34).fontSize(12).fontColor(SURFACE)
          .backgroundColor(Color.Transparent).systemMaterial(this.transportGlass)
          .onClick(() => this.switchPlayerControls(false))
      } else if (!this.usingDirectPlayer && this.videoControlsVisible) {
        this.playerButtonGroup()
      }
    }.width('100%').height('100%').padding({ left: 20, right: 20 })
  }

  @Builder
  centerPlaybackButton() {
    Row() {
      Button({ type: ButtonType.Circle }) {
        if (this.isPlaying) {
          SymbolGlyph($r('sys.symbol.pause_fill')).fontSize(31).fontColor([SURFACE])
        } else {
          SymbolGlyph($r('sys.symbol.play_fill')).fontSize(32).fontColor([SURFACE])
        }
      }.width(68).height(68).backgroundColor(Color.Transparent).systemMaterial(this.playGlass)
        .accessibilityText(this.isPlaying ? tr('暂停播放', this.uiLocale) : tr('继续播放', this.uiLocale)).onClick(() => this.togglePlayback())
    }.width('100%').height('100%').justifyContent(FlexAlign.Center)
  }

  private updateNativeSurface(area: Area): void {
    const ui = this.getUIContext();
    const width = Math.round(ui.vp2px(Number(area.width)));
    const height = Math.round(ui.vp2px(Number(area.height)));
    if (!Number.isFinite(width) || !Number.isFinite(height) || width <= 0 || height <= 0) {
      return;
    }
    this.nativeSurfaceWidth = width;
    this.nativeSurfaceHeight = height;
    if (this.nativeControl instanceof MpvControlPlayer) {
      this.nativeControl.resize(width, height);
    }
  }

  private shortCommentLabel(label: string, fallback: string): string {
    const count = label.match(/[0-9]+(?:[.,，][0-9]+)*(?:\s*[万萬亿億KMB])?/i)?.[0] || fallback;
    if (!count) {
      return tr('评论', this.uiLocale);
    }
    return /[万萬亿億KMB]/i.test(count) || Number(count.replace(/[,，]/g, '')) > 99 ? '99+' : count;
  }

  @Builder
  shortOverlay() {
    Row() {
      Column({ space: 6 }) {
        if (this.channel) {
          Row({ space: 7 }) {
            if (this.channelAvatar) {
              Image(this.channelAvatar).width(27).height(27).borderRadius(14).objectFit(ImageFit.Cover)
            }
            Text(this.channel).fontSize(14).fontWeight(FontWeight.Bold).fontColor(SURFACE)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .textShadow({ radius: 5, color: BACKGROUND, offsetY: 1 })
          }.onClick(() => this.openChannel())
        }
        Text(this.title).fontSize(14).fontColor(SURFACE).maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textShadow({ radius: 6, color: BACKGROUND, offsetY: 1 })
      }.alignItems(HorizontalAlign.Start).layoutWeight(1).padding({ right: 12, bottom: 4 })
        .hitTestBehavior(HitTestMode.Transparent)
      Column({ space: 8 }) {
        ShortAction({ icon: this.isPlaying ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'),
          label: this.isPlaying ? tr('暂停', this.uiLocale) : tr('播放', this.uiLocale), spoken: this.isPlaying ? tr('暂停播放', this.uiLocale) : tr('继续播放', this.uiLocale),
          onPress: () => this.togglePlayback() })
        ShortAction({ icon: this.liked ? $r('sys.symbol.hand_thumbsup_fill') : $r('sys.symbol.hand_thumbsup'),
          label: this.likes || this.shortsCounts?.likes || tr('点赞', this.uiLocale), spoken: this.liked ? tr('取消点赞', this.uiLocale) : tr('点赞', this.uiLocale),
          onPress: () => this.interact('like') })
        ShortAction({ icon: $r('sys.symbol.message'),
          label: this.shortCommentLabel(this.commentCount, this.shortsCounts?.comments || ''),
          spoken: tr('展开评论', this.uiLocale), onPress: () => this.openComments() })
        ShortAction({ icon: $r('sys.symbol.share'), label: tr('分享', this.uiLocale), spoken: tr('分享', this.uiLocale), onPress: () => this.shareVideo() })
        ShortAction({ icon: $r('sys.symbol.arrow_down_to_line'),
          label: this.downloadMounted ? this.downloadPercent.toString() + '%' : tr('下载', this.uiLocale), spoken: tr('下载', this.uiLocale),
          onPress: () => this.requestVideoDownload() })
      }
    }.width('100%').padding({ left: 18, right: 12 })
      .alignItems(VerticalAlign.Bottom).hitTestBehavior(HitTestMode.Transparent)
  }

  @Builder
  playback() {
    Stack({ alignContent: Alignment.Bottom }) {
      Stack({ alignContent: Alignment.Center }) {
        if (this.initialVideo.shorts && !this.nativeVisible) {
          Image('https://i.ytimg.com/vi/' + this.initialVideo.id + '/hqdefault.jpg')
            .width('100%').height('100%').objectFit(this.shortsFitsWindow() ? ImageFit.Cover : ImageFit.Contain)
            .zIndex(2).hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
        }
        if (!this.params?.localPath) {
        Web({ src: '', controller: this.controller })
          .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .fileAccess(false)
          .mediaPlayGestureAccess(false)
          .enableWebAVSession(false)
          .javaScriptOnDocumentStart(this.fragmentScripts())
          .enableNativeMediaPlayer({
            enable: AppStorage.get<boolean>('qtubeNativeProbe') === true, shouldOverlay: false
          })
          .onControllerAttached(() => {
            const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
            if (context && AppStorage.get<boolean>('qtubeNativeProbe') === true) {
              this.controller.onCreateNativeMediaPlayer((handler, info) => {
                const native = probeNativeTakeover(handler, info, context, this.pendingFragments,
                  this.relayUrl || undefined, this.backgroundPlayback);
                if (native) {
                  this.nativeControl = native;
                  this.restartingAudioForSeek = false;
                  native.setTimelineBase(this.relayTimelineBase);
                  const generation = this.generation;
                  if (this.relay) {
                    native.setStartHandler(() => {
                      if (generation === this.generation && this.nativeControl === native &&
                        (this.inBackground || AppStorage.get<boolean>('qtubeDeferredRelay') !== true)) {
                        this.controlPlayer('window.qtubeCommitBackground?.()');
                      }
                    });
                  }
                  native.setCompletionHandler(() => {
                    if (generation === this.generation) {
                      this.playbackStarted = true;
                      this.playNextRecommendation();
                    }
                  });
                  this.publishMediaPresentation();
                  this.pendingFragments = undefined;
                }
                return native;
              });
            }
            this.openInitialVideo();
          })
          .onErrorReceive(event => {
            if (event?.request.isMainFrame()) {
              this.playerError = tr('无法连接 YouTube，请检查网络后重试', this.uiLocale);
              hilog.warn(0x0, TAG, 'Main-frame load error %{public}d', event.error.getErrorCode());
            }
          })
          .onFullScreenEnter(event => {
            this.fullScreenExit = event.handler;
            this.setFullscreen(true);
          })
          .onFullScreenExit(() => {
            this.fullScreenExit = undefined;
            this.setFullscreen(false);
          })
          .width('100%').height('100%').backgroundColor(BACKGROUND)
          .opacity(this.usesNativePlayback() ? 0 : 1)
          .visibility(this.showsPauseCover() && !this.usesNativePlayback() ? Visibility.Hidden : Visibility.Visible)
          .accessibilityLevel(this.usesNativePlayback() ? 'no-hide-descendants' : 'auto')
          .hitTestBehavior(this.usesNativePlayback() ? HitTestMode.None : HitTestMode.Default)
          .parallelGesture(TapGesture({ distanceThreshold: this.initialVideo.shorts ? 6 : undefined })
            .onAction(() => this.tapVideo()))
        }
        if (this.params?.localPath || AppStorage.get<string>('qtubeMseSource') === 'rolling') {
          XComponent({ id: 'qtube-native-video-' + this.initialVideo.id, type: XComponentType.SURFACE, controller: this.nativeSurface })
            .onLoad(() => {
              this.nativeSurfaceId = this.nativeSurface.getXComponentSurfaceId();
              if (this.params?.localPath) {
                this.openInitialVideo();
              }
            })
            .width('100%').height('100%').renderFit(RenderFit.RESIZE_CONTAIN)
            .onAreaChange((_oldArea: Area, area: Area) => this.updateNativeSurface(area))
            .zIndex(this.usesNativePlayback() ? 1 : -1)
            .gesture(TapGesture({ distanceThreshold: this.initialVideo.shorts ? 6 : undefined }).onAction(() => {
              if (this.minimized) {
                this.minimized = false;
                this.showVideoControls();
              } else if (this.initialVideo.shorts) {
                this.tapVideo();
              } else {
                this.showVideoControls();
              }
            }))
        }
        if (this.usesNativePlayback() && !this.nativeVisible && !this.playerError && !this.isPaused && !this.minimized &&
          !this.standby) {
          LoadingProgress().width(36).height(36).color(SURFACE).zIndex(3)
            .accessibilityText(tr('正在缓冲视频', this.uiLocale))
        }
        if (this.playerError && (this.initialVideo.shorts || this.params?.localPath)) {
          Column({ space: 8 }) {
            Text(this.playerError).fontSize(14).fontColor(SURFACE).textAlign(TextAlign.Center)
            Button(tr('重试', this.uiLocale)).onClick(() => this.openLink(this.params?.id || ''))
          }.padding(16).zIndex(2)
        }
        if (this.showsPauseCover()) {
          Image('https://i.ytimg.com/vi/' + (this.params?.id || '') + '/mqdefault.jpg')
            .width('100%').height('100%').objectFit(ImageFit.Contain).accessibilityLevel('no').zIndex(2)
            .onClick(() => this.showVideoControls())
        }
        if (!this.initialVideo.shorts && !this.minimized && !this.officialControls && !this.usingDirectPlayer &&
          (this.showsPauseCover() || (this.params?.localPath && this.isPaused) ||
            (!this.usesNativePlayback() && this.isWaitingToPlay && this.playerReady) ||
            (this.videoControlsVisible && this.isPlaying))) {
          Navigation()
            .mode(NavigationMode.Stack)
            .titleMode(NavigationTitleMode.Mini)
            .hideBackButton(true)
            .hideToolBar(true)
            .title({ builder: this.centerPlaybackButton, height: 76 }, { backgroundColor: Color.Transparent })
            .width(80).height(76).backgroundColor(Color.Transparent).zIndex(2)
        }
      }.width('100%').height('100%')
      if (this.initialVideo.shorts && this.videoControlsVisible && !this.minimized && !this.systemPip && !this.commentsOpen) {
        Column() {
          this.shortOverlay()
        }.width('100%').margin({ bottom: this.videoControlsVisible ? 58 : 24 })
          .zIndex(2).hitTestBehavior(HitTestMode.Transparent)
      }
      if (!this.minimized && (this.videoControlsVisible || this.officialControls || this.usingDirectPlayer ||
        this.playerError)) {
        Navigation()
          .mode(NavigationMode.Stack)
          .titleMode(NavigationTitleMode.Mini)
          .hideBackButton(true)
          .hideToolBar(true)
          .title({ builder: this.videoHeader, height: 42 }, { backgroundColor: Color.Transparent })
          .height(42).width('100%').position({ x: 0, y: 25 }).backgroundColor(Color.Transparent)
          .transition(TransitionEffect.OPACITY)
          .onTouch(() => this.showVideoControls())
      }
      if (!this.minimized && !this.officialControls && !this.usingDirectPlayer &&
        this.videoControlsVisible) {
        Row() {
          this.playbackProgress()
        }.height(36).width('94%').constraintSize({ maxWidth: 540 }).margin({ bottom: this.fullscreen ? 20 : 1 })
          .transition(TransitionEffect.OPACITY).zIndex(3)
          .onTouch(() => this.showVideoControls())
      }
    }.width('100%').layoutWeight(this.fullscreen || this.minimized || this.initialVideo.shorts ? 1 : 0)
      .aspectRatio(this.fullscreen || this.minimized || this.initialVideo.shorts ? undefined : this.videoAspect)
      .constraintSize({
        minHeight: this.fullscreen || this.minimized || this.initialVideo.shorts ? undefined : 200,
        maxHeight: this.fullscreen || this.minimized || this.initialVideo.shorts || !this.availableHeight ? undefined :
          Math.max(200, this.availableHeight * 0.58)
      }).backgroundColor(BACKGROUND)
      .parallelGesture(PanGesture({ direction: PanDirection.Vertical, distance: this.initialVideo.shorts ? 6 : 18 })
        .onActionStart(event => {
          if (event && this.initialVideo.shorts && !this.standby && !this.minimized &&
            !this.commentsOpen && !this.menu && !this.dragging) {
            this.followingShortDrag = this.onShortDragStart();
            if (this.followingShortDrag) {
              this.onShortDragMove(event.offsetY);
            }
          }
        })
        .onActionUpdate(event => {
          if (event && this.followingShortDrag) {
            this.onShortDragMove(event.offsetY);
          }
        })
        .onActionEnd(event => {
          if (this.followingShortDrag) {
            this.followingShortDrag = false;
            if (event && !this.dragging) {
              this.onShortDragEnd(event.offsetY, event.velocityY);
            } else {
              this.onShortDragCancel();
            }
          } else if (event && !this.dragging && (!this.initialVideo.shorts || this.minimized)) {
            this.handleVideoSwipe(event.offsetY);
          }
        })
        .onActionCancel(() => {
          if (this.followingShortDrag) {
            this.followingShortDrag = false;
            this.onShortDragCancel();
          }
        }))
  }

  @Builder
  speedMenu() {
    Column({ space: 5 }) {
      Text(tr('播放速度', this.uiLocale)).fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK).margin({ bottom: 4 })
      ForEach(this.rates, (rate: number) => {
        Button(rate.toString() + '×' + (this.rate === rate ? '  ✓' : ''), { buttonStyle: ButtonStyleMode.TEXTUAL })
          .width('100%').height(36).fontColor(this.rate === rate ? this.accent : INK)
          .onClick(() => {
            this.controlPlayer('window.videoLinkPlayer?.setRate(' + rate.toString() + ')');
            this.menu = '';
          })
      }, (rate: number) => rate.toString())
    }.width(155).padding(12)
  }

  @Builder
  captionsMenu() {
    Column({ space: 8 }) {
      Text(tr('字幕', this.uiLocale)).fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK)
      if (this.captionSize >= -1) {
        Text(tr('字号', this.uiLocale)).fontSize(13).fontColor(SECONDARY)
        Row() {
          ForEach(CAPTION_SIZES, (size: number) => {
            Button((size + 2).toString(), { buttonStyle: ButtonStyleMode.TEXTUAL })
              .layoutWeight(1).height(38).padding(0).fontSize(14)
              .fontColor(this.captionSize === size ? SURFACE : INK)
              .backgroundColor(this.captionSize === size ? this.accent : Color.Transparent)
              .accessibilityText(tr('字幕字号 ', this.uiLocale) + (size + 2).toString())
              .onClick(() => this.controlPlayer('window.videoLinkPlayer?.setCaptionSize(' + size.toString() + ')'))
          }, (size: number) => size.toString())
        }.width('100%')
      } else if (!this.captionsRequested) {
        Button(tr('开启字幕', this.uiLocale), { type: ButtonType.Capsule }).height(38).fontSize(13)
          .backgroundColor(this.accent).fontColor(SURFACE)
          .onClick(() => {
            this.captionsRequested = true;
            this.menu = '';
            this.openLink(this.params?.id || '', this.playbackTime, this.isPlaying);
          })
      } else {
        Text(tr('当前播放器未报告可调字幕。字幕是否可用取决于片源。', this.uiLocale)).fontSize(13).fontColor(SECONDARY)
      }
      Button(tr('在 YouTube 管理字幕', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).height(36).fontSize(13)
        .fontColor(this.accent).onClick(() => this.openOfficialVideo())
    }.width(234).padding(14)
  }

  private activeQualityPreference(): string {
    return this.requestedQuality || (AppStorage.get<string>('qtubePlaybackQuality') ?? DEFAULT_QUALITY);
  }

  private choosePlaybackQuality(value: string): void {
    this.menu = '';
    if (value === this.activeQualityPreference() || !this.params?.id) {
      return;
    }
    const native = this.nativeControl;
    const position = this.nativeVisible ? native?.currentTime() ?? this.playbackTime : this.playbackTime;
    const resolution = this.nativeVideoHeight.toString() + 'p';
    const current = this.supportedQualities.find(option => option.label === resolution)?.value;
    if (current === value) {
      this.requestedQuality = value;
      return;
    }
    this.previousQuality = this.requestedQuality || current || '';
    this.requestedQuality = value;
    hilog.info(0x0, TAG, 'Selecting quality %{public}s at %{public}d ms', value, Math.round(position * 1000));
    this.retriedNativePlayback = false;
    this.openLink(this.params.id, position, native?.shouldPlay() ?? !this.isPaused);
    this.showVideoControls();
  }

  private restorePreviousQuality(): boolean {
    if (this.previousQuality === undefined || !this.params?.id) {
      return false;
    }
    const value = this.requestedQuality;
    this.requestedQuality = this.previousQuality;
    this.previousQuality = undefined;
    const position = this.requestedStart;
    const playing = this.requestedAutoplay;
    this.openLink(this.params.id, position, playing);
    this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
    hilog.warn(0x0, TAG, 'Requested quality unavailable %{public}s', value);
    return true;
  }

  @Builder
  qualityOption(value: string, label: string) {
    Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row() {
        Text(label).fontSize(14).fontColor(INK)
        Blank()
        if (value === this.activeQualityPreference()) {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(15).fontColor([this.accent])
        }
      }.width('100%')
    }.height(34).width('100%')
      .accessibilityText(label + (value === this.activeQualityPreference() ? tr('，已选中', this.uiLocale) : ''))
      .onClick(() => this.choosePlaybackQuality(value))
  }

  @Builder
  qualityMenu() {
    Column({ space: 4 }) {
      Text(this.nativeVideoHeight > 0 ? tr('当前画质 · ', this.uiLocale) + this.nativeVideoHeight.toString() + 'p' : tr('画质', this.uiLocale))
        .fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK).margin({ bottom: 4 })
      Scroll() {
        Column({ space: 2 }) {
          this.qualityOption('auto', tr('自动', this.uiLocale))
          ForEach(this.supportedQualities, (option: SettingChoice) => {
            this.qualityOption(option.value, option.label)
          }, (option: SettingChoice) => option.value)
        }.width('100%')
      }.width('100%').constraintSize({ maxHeight: 190 }).scrollBar(BarState.Auto)
      if (this.supportedQualities.length === 0) {
        Text(tr('等待片源提供可选清晰度', this.uiLocale)).fontSize(12).fontColor(SECONDARY)
      }
    }.width(185).padding(12)
  }

  @Builder
  playerButtonGroup() {
    Row() {
    if (!this.params?.localPath) {
    Button(tr('画质', this.uiLocale), { type: ButtonType.Capsule }).height(40).padding({ left: 9, right: 9 }).fontSize(13).fontColor(SURFACE)
      .backgroundColor(Color.Transparent).enabled(this.playerReady && (!this.usesNativePlayback() || this.nativeVisible))
      .onClick(() => { this.menu = 'quality'; })
      .bindPopup(this.menu === 'quality', {
        builder: this.qualityMenu, placement: Placement.Bottom, enableArrow: false,
        systemMaterial: this.menuGlass,
        onStateChange: event => { if (!event.isVisible && this.menu === 'quality') { this.menu = ''; } }
      })
    Button(this.rate.toString() + '×', { type: ButtonType.Capsule }).height(40).padding({ left: 9, right: 9 }).fontSize(13)
      .fontColor(SURFACE).backgroundColor(Color.Transparent)
      .enabled(this.playerReady).accessibilityText(tr('播放速度', this.uiLocale))
      .onClick(() => { this.menu = 'speed'; })
      .bindPopup(this.menu === 'speed', {
        builder: this.speedMenu, placement: Placement.Bottom, enableArrow: false,
        systemMaterial: this.menuGlass,
        onStateChange: event => { if (!event.isVisible && this.menu === 'speed') { this.menu = ''; } }
      })
    Button('CC', { type: ButtonType.Capsule }).height(40).padding({ left: 9, right: 9 }).fontSize(13).fontColor(SURFACE)
      .backgroundColor(Color.Transparent).enabled(this.playerReady)
      .accessibilityText(tr('字幕', this.uiLocale)).onClick(() => { this.menu = 'cc'; })
      .bindPopup(this.menu === 'cc', {
        builder: this.captionsMenu, placement: Placement.Bottom, enableArrow: false,
        systemMaterial: this.menuGlass,
        onStateChange: event => { if (!event.isVisible && this.menu === 'cc') { this.menu = ''; } }
      })
    }
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.rectangle_on_rectangle')).fontSize(18).fontColor([SURFACE])
    }.width(40).height(40).backgroundColor(Color.Transparent)
      .accessibilityText(tr('系统画中画', this.uiLocale))
      .onClick(() => this.requestSystemPip())
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.fullscreen')).fontSize(19).fontColor([SURFACE])
    }.width(40).height(40).backgroundColor(Color.Transparent)
      .accessibilityText(this.fullscreen ? tr('退出全屏', this.uiLocale) : tr('全屏', this.uiLocale))
      .onClick(() => {
        this.nativeFullscreen = !this.fullscreen;
        this.setFullscreen(this.nativeFullscreen);
      })
    }.height(42).borderRadius(21).backgroundColor(Color.Transparent).systemMaterial(this.transportGlass)
  }

  @Builder
  playbackProgress() {
    Row({ space: 5 }) {
      Text(this.clockLabel(this.dragging ? this.seekPreview : this.playbackTime)).fontSize(11).fontColor(SURFACE).textShadow({ radius: 3, color: '#80000000', offsetY: 1 }).padding({ left: 3, right: 3 })
      Slider({ value: this.dragging ? this.seekPreview : this.playbackTime, min: 0, max: Math.max(1, this.duration),
        step: 1, style: SliderStyle.OutSet })
        .layoutWeight(1).height(36).selectedColor(SURFACE).trackColor('#99505A67')
        .enabled(this.playerReady && this.duration > 0)
        .sliderInteractionMode(SliderInteraction.SLIDE_AND_CLICK_UP)
        .accessibilityText(tr('播放进度', this.uiLocale)).onChange((value, mode) => this.seek(value, mode))
      Text(this.duration > 0 ? this.clockLabel(this.duration) : '—')
        .fontSize(11).fontColor(SURFACE).textShadow({ radius: 3, color: '#80000000', offsetY: 1 }).padding({ left: 3, right: 3 })
    }.width('100%').height(36).padding({ left: 14, right: 14 })
  }

  private requestVideoDownload(): void {
    if (this.videoDownload) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context || !this.params?.id || this.duration <= 0 || this.liveChat) {
      this.showPipMessage(tr('此视频暂时无法下载', this.uiLocale));
      return;
    }
    this.downloadPercent = 0;
    hilog.info(0, 'QtubeDownloads', 'Download started');
    this.downloadController = new webview.WebviewController();
    this.videoDownload = new VideoDownload(context);
    this.downloadMounted = true;
  }

  private async collectDownload(): Promise<void> {
    const task = this.videoDownload;
    const id = this.params?.id;
    if (!task || !id) {
      return;
    }
    const quality = this.supportedQualities.find(option => option.label === this.nativeVideoHeight.toString() + 'p')
      ?.value ?? '';
    const height = Number.parseInt(STREAM_QUALITIES.find(option => option.value === quality)?.label || '0') || 0;
    try {
      this.downloadController.loadUrl(youtubeLocalizedUrl(EMBED_ORIGIN + '/watch?v=' + id +
        '&t=0&qtubeStart=0' + (height > 0 ? '&qtubeHeight=' + height.toString() : '') +
        (quality ? '&qtubeQuality=' + quality : '')));
      const saved = await task.save(this.downloadController, id, this.title, this.channel, (percent: number) => {
        this.downloadPercent = percent;
      });
      if (saved) {
        hilog.info(0, 'QtubeDownloads', 'Download saved in private storage');
        this.showPipMessage(tr('已保存到「我的」→「下载」', this.uiLocale));
      }
    } catch (error) {
      hilog.warn(0, 'QtubeDownloads', 'Download did not complete: %{public}s', String(error));
      this.showPipMessage(tr('无法完成此视频的下载', this.uiLocale));
    } finally {
      if (this.videoDownload === task) {
        this.downloadMounted = false;
        this.videoDownload = undefined;
      }
    }
  }

  @Builder
  actionButton(symbol: Resource, label: string, spoken: string, run: () => void) {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 5 }) {
        SymbolGlyph(symbol).fontSize(17).fontColor([$r('sys.color.ohos_id_color_text_primary')])
        if (label) {
          Text(label).fontSize(13).fontColor($r('sys.color.ohos_id_color_text_primary'))
        }
      }.padding({ left: 7, right: 7 })
    }.height(40).backgroundColor(Color.Transparent).accessibilityText(spoken).onClick(run)
  }

  @Builder
  actionGroup() {
    Row({ space: 6 }) {
      if (this.channel) {
        Row() {
          Stack() {
            Row({ space: 6 }) {
              if (this.channelAvatar) {
                Image(this.channelAvatar).width(28).height(28).borderRadius(14).objectFit(ImageFit.Cover)
              } else {
                SymbolGlyph($r('sys.symbol.person')).fontColor([$r('sys.color.ohos_id_color_text_primary')])
                  .fontSize(17)
              }
              Text(this.channel).fontSize(13).fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.ohos_id_color_text_primary')).flexShrink(1)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }.height(42).padding({ left: 7, right: 10 }).borderRadius(21)
              .backgroundColor(Color.Transparent).systemMaterial(this.detailGlass)
          }.constraintSize({ maxWidth: '100%' }).height(42).borderRadius(21)
            .border({ width: 1, color: DETAIL_GLASS_BORDER })
            .accessibilityText(tr('打开频道·', this.uiLocale) + this.channel).onClick(() => this.openChannel())
        }.layoutWeight(1)
      } else {
        Blank()
      }
      Stack() {
        Row() {
          this.actionButton(this.liked ? $r('sys.symbol.hand_thumbsup_fill') : $r('sys.symbol.hand_thumbsup'),
            this.likes ? this.likes : tr('点赞', this.uiLocale), this.liked ? tr('取消点赞', this.uiLocale) : tr('点赞', this.uiLocale), () => this.interact('like'))
          this.actionButton(this.disliked ? $r('sys.symbol.hand_thumbsdown_fill') : $r('sys.symbol.hand_thumbsdown'),
            '', this.disliked ? tr('取消点踩', this.uiLocale) : tr('点踩', this.uiLocale), () => this.interact('dislike'))
          this.actionButton($r('sys.symbol.share'), '', tr('分享', this.uiLocale), () => this.shareVideo())
          this.actionButton($r('sys.symbol.arrow_down_to_line'), '', tr('下载', this.uiLocale), () => this.requestVideoDownload())
          this.actionButton($r('sys.symbol.arrowshape_turn_up_right'), '', tr('在 YouTube 打开', this.uiLocale), () => this.openOfficialVideo())
        }.height(42).borderRadius(21).backgroundColor(Color.Transparent).systemMaterial(this.detailGlass)
      }.height(42).borderRadius(21).border({ width: 1, color: DETAIL_GLASS_BORDER })
    }.width('100%').height(46)
  }

  private openChannel(): void {
    if (this.channelPath) {
      const path = this.channelPath.endsWith('/featured') ? this.channelPath.slice(0, -9) : this.channelPath;
      this.onOpenChannel(path.endsWith('/videos') ? path : path + '/videos', this.channel);
    }
  }

  @Builder
  actionHeader() {
    Navigation()
      .mode(NavigationMode.Stack)
      .titleMode(NavigationTitleMode.Mini)
      .hideBackButton(true)
      .hideToolBar(true)
      .title({ builder: this.actionGroup, height: 46 }, { backgroundColor: Color.Transparent })
      .width('100%').height(46).backgroundColor(Color.Transparent)
  }

  @Builder
  collapsedCommentPreview() {
    Stack() {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text(tr('评论', this.uiLocale)).fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('sys.color.ohos_id_color_text_primary'))
          if (this.commentCount && !['评论', '評論'].includes(this.commentCount)) {
            Text(this.commentCount).fontSize(12).fontColor($r('sys.color.ohos_id_color_text_secondary'))
          }
          Blank()
          Text(tr('展开', this.uiLocale)).fontSize(13).fontColor($r('sys.color.ohos_id_color_text_primary'))
        }.width('100%')
        if (this.comments.length > 0) {
          Text(this.commentTranslations[this.comments[0].id] || this.comments[0].message)
            .fontSize(13).lineHeight(19).fontColor($r('sys.color.ohos_id_color_text_secondary'))
            .width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }.width('100%').height('100%').padding(12).alignItems(HorizontalAlign.Start)
        .backgroundColor(Color.Transparent).borderRadius(17).systemMaterial(this.detailGlass)
    }.width('100%').height('100%').borderRadius(17).border({ width: 1, color: DETAIL_GLASS_BORDER })
      .onClick(() => this.openComments()).accessibilityText(tr('展开评论', this.uiLocale))
  }

  @Builder
  videoMetadataRow() {
    Row({ space: 6 }) {
      Text(this.views).fontSize(12).fontColor(SECONDARY).layoutWeight(1)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.description) {
        Button(this.descriptionOpen ? tr('收起简介', this.uiLocale) : tr('简介', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL })
          .fontColor(this.accent).fontSize(12).height(28)
          .onClick(() => { this.descriptionOpen = !this.descriptionOpen; })
      }
      if (this.channel) {
        Stack() {
          Button(this.subscribed ? tr('已订阅', this.uiLocale) : tr('订阅', this.uiLocale), { type: ButtonType.Capsule })
            .height(32).padding({ left: 12, right: 12 }).fontSize(12)
            .fontColor($r('sys.color.ohos_id_color_text_primary')).backgroundColor(Color.Transparent)
            .systemMaterial(this.detailGlass).enabled(!this.likeBusy && !this.subscribed)
            .onClick(() => this.interact('subscribe'))
        }.height(32).borderRadius(16).border({ width: 1, color: DETAIL_GLASS_BORDER })
      }
    }.width('100%').height(36)
  }

  @Builder
  videoInfo() {
    Column() {
      List({ scroller: this.infoScroller, space: 13 }) {
        ListItem() {
          Column({ space: 13 }) {
            if (this.playerError) {
              Row({ space: 8 }) {
                Text(this.playerError).fontSize(13).fontColor(SECONDARY).layoutWeight(1)
                Button(tr('重试', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).fontColor(this.accent)
                  .onClick(() => { this.openLink(this.params?.id || ''); })
              }.width('100%')
            }
            Text(this.title || tr('视频详情', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK)
              .width('100%').textAlign(TextAlign.Start).maxLines(this.descriptionOpen ? 7 : 2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.views || this.description || this.channel) {
              Navigation()
                .mode(NavigationMode.Stack)
                .titleMode(NavigationTitleMode.Mini)
                .hideBackButton(true)
                .hideToolBar(true)
                .title({ builder: this.videoMetadataRow, height: 36 }, { backgroundColor: Color.Transparent })
                .width('100%').height(36).backgroundColor(Color.Transparent)
            }
            if (this.descriptionOpen && this.description) {
              Text(this.description).fontSize(13).lineHeight(19).fontColor(SECONDARY)
            }
          }.width('100%').alignItems(HorizontalAlign.Start)
        }

        ListItemGroup({ header: this.actionHeader, space: 13 }) {
          ListItem() {
            Column({ space: 13 }) {
              if (this.downloadMounted) {
                Row() {
                  Text(this.downloadPercent >= 100 ? tr('正在保存到土豆皮', this.uiLocale) : tr('正在下载 ', this.uiLocale) + this.downloadPercent.toString() + '%')
                    .fontSize(13).fontColor(SECONDARY).layoutWeight(1)
                  Button(tr('取消', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).height(32)
                    .onClick(() => this.videoDownload?.cancel())
                }.width('100%')
              }
              if (this.feedback) {
                Text(this.feedback).fontSize(13).fontColor(SECONDARY)
              }

              if (this.liveChat) {
                Button(tr('在 YouTube 查看直播聊天', this.uiLocale), { type: ButtonType.Capsule })
                  .height(38).fontSize(13).fontColor(this.accent).backgroundColor(PALE)
                  .onClick(() => this.openOfficialVideo())
              }
              Navigation()
                .mode(NavigationMode.Stack)
                .titleMode(NavigationTitleMode.Mini)
                .hideBackButton(true)
                .hideToolBar(true)
                .title({ builder: this.collapsedCommentPreview, height: this.comments.length ? 88 : 48 },
                  { backgroundColor: Color.Transparent })
                .width('100%').height(this.comments.length ? 88 : 48).margin({ top: '15px' })
                .backgroundColor(Color.Transparent)

              if (this.related.length > 0) {
                Text(tr('接着看', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).margin({ top: 4 })
                ForEach(this.relatedRows(), (cards: RelatedVideo[]) => {
                  Row({ space: 10 }) {
                    ForEach(cards, (video: RelatedVideo) => {
                      Column() { qtubeVideoCard(video, () => this.openRelated(video), 16 / 9, this.uiLocale) }.layoutWeight(1)
                    }, (video: RelatedVideo) => video.id)
                    if (cards.length === 1) {
                      Blank().layoutWeight(1)
                    }
                  }.width('100%').alignItems(VerticalAlign.Top)
                }, (cards: RelatedVideo[]) => cards[0].id)
              }
            }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: 17 })
          }
        }
      }.width('100%').layoutWeight(1).constraintSize({ maxWidth: 820 })
        .padding({ left: 17, right: 17 }).scrollBar(BarState.Off)
    }.width('100%').layoutWeight(1).padding({ top: 20 }).backgroundColor($r('app.color.page_surface'))
  }

  private relatedRows(): RelatedVideo[][] {
    const rows: RelatedVideo[][] = [];
    for (let index = 0; index < this.related.length; index += 2) {
      rows.push(this.related.slice(index, index + 2));
    }
    return rows;
  }

  @Builder
  commentRow(comment: WebComment, nested: boolean) {
    Row({ space: 10 }) {
      if (comment.avatar) {
        Image(comment.avatar).width(nested ? 24 : 32).height(nested ? 24 : 32)
          .borderRadius(16).objectFit(ImageFit.Cover).accessibilityLevel('no')
      } else {
        Text(comment.author.slice(0, 1)).width(nested ? 24 : 32).height(nested ? 24 : 32)
          .fontSize(12).fontColor(this.accent).textAlign(TextAlign.Center).borderRadius(16).backgroundColor(PALE)
      }
      Column({ space: 5 }) {
        Row({ space: 7 }) {
          Text(comment.author).fontSize(13).fontWeight(FontWeight.Medium).fontColor(INK)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (comment.date) {
            Text(comment.date).fontSize(11).fontColor(SECONDARY).maxLines(1)
          }
        }.width('100%')
        Text(comment.message).width('100%').fontSize(14).lineHeight(21).fontColor(INK)
          .copyOption(CopyOptions.LocalDevice)
        if (this.commentTranslations[comment.id]) {
          Text(this.commentTranslations[comment.id]).width('100%').fontSize(13).lineHeight(19)
            .fontColor(SECONDARY).copyOption(CopyOptions.LocalDevice)
        }
        this.commentActions(comment)
        if (!nested && !this.replyParent && comment.repliesLabel) {
          Button(comment.repliesLabel, { buttonStyle: ButtonStyleMode.TEXTUAL })
            .fontSize(13).height(35).fontColor(this.accent)
            .onClick(() => this.openReplies(comment))
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }.width('100%').alignItems(VerticalAlign.Top)
  }

  @Builder
  commentActions(comment: WebComment) {
    Row({ space: 2 }) {
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 4 }) {
          SymbolGlyph(comment.liked ? $r('sys.symbol.hand_thumbsup_fill') : $r('sys.symbol.hand_thumbsup'))
            .fontSize(14).fontColor([comment.liked ? this.accent : INK])
          if (comment.likes) {
            Text(comment.likes).fontSize(11).fontColor(INK)
          }
        }.padding({ left: 7, right: 7 })
      }.height(30).backgroundColor(Color.Transparent).accessibilityText(comment.liked ? tr('取消点赞', this.uiLocale) : tr('点赞', this.uiLocale))
        .enabled(!this.commentActionBusy).onClick(() => this.reactToComment(comment, 'like'))
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph(comment.disliked ? $r('sys.symbol.hand_thumbsdown_fill') : $r('sys.symbol.hand_thumbsdown'))
          .fontSize(14).fontColor([comment.disliked ? this.accent : INK])
      }.width(32).height(30).backgroundColor(Color.Transparent).accessibilityText(comment.disliked ? tr('取消点踩', this.uiLocale) : tr('点踩', this.uiLocale))
        .enabled(!this.commentActionBusy).onClick(() => this.reactToComment(comment, 'dislike'))
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.message')).fontSize(14).fontColor([INK])
      }.width(32).height(30).backgroundColor(Color.Transparent).accessibilityText(tr('回复这条评论', this.uiLocale))
        .onClick(() => this.beginReply(comment))
    }.height(32).padding({ left: 2, right: 2 }).borderRadius(16).backgroundColor(Color.Transparent)
      .systemMaterial(this.commentGlass)
  }

  @Builder
  replyBranch(reply: WebComment, last: boolean) {
    Row({ space: 0 }) {
      Stack({ alignContent: Alignment.TopStart }) {
        if (last) {
          Divider().vertical(true).color(COMMENT_LINE).strokeWidth(1).height(20)
        }
        Divider().color(COMMENT_LINE).strokeWidth(1).width(14).margin({ top: 19 })
      }.width(15).height(31)
      Column() {
        this.commentRow(reply, true)
      }.layoutWeight(1).padding({ top: 7, bottom: 10 })
    }.width('100%').alignItems(VerticalAlign.Top)
      .border({ width: { left: last ? 0 : 1 }, color: COMMENT_LINE })
  }

  @Builder
  replyComposer() {
    Column({ space: 6 }) {
      Row() {
        Text(tr('回复 ', this.uiLocale) + this.replyDraftTo?.author).fontSize(12).fontColor(SECONDARY).layoutWeight(1).maxLines(1)
        Button(tr('取消', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).height(32).fontColor(SECONDARY)
          .onClick(() => this.cancelReply())
      }.width('100%')
      Row({ space: 8 }) {
        TextArea({ placeholder: tr('写回复', this.uiLocale), text: this.replyDraft }).layoutWeight(1).height(42).fontSize(14)
          .maxLength(10000).onChange(value => { this.replyDraft = value; })
        Button(tr('发送', this.uiLocale), { type: ButtonType.Capsule }).height(36).fontSize(13).backgroundColor(this.accent)
          .enabled(Boolean(this.replyDraft.trim()) && !this.commentActionBusy).onClick(() => this.submitReply())
      }.width('100%')
    }.width('100%').padding({ left: 16, right: 16, bottom: 8 })
  }

  @Builder
  commentsFooter(count: number, more: boolean, nested: boolean) {
    if (this.commentsBusy) {
      Row({ space: 9 }) {
        LoadingProgress().width(19).height(19).color(this.accent)
        Text(nested ? tr('正在加载回复', this.uiLocale) : tr('正在加载评论', this.uiLocale)).fontSize(13).fontColor(SECONDARY)
      }.height(38)
    } else if (this.commentsRetry) {
      Button(tr('重试', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).fontColor(this.accent).height(38)
        .onClick(() => this.loadCommentPage(count + COMMENT_PAGE_SIZE))
    } else if (more) {
      ForEach([count], (loaded: number) => {
        Blank().width('100%').height(18)
          .onVisibleAreaChange([0.25], (visible, ratio) => {
            if (visible && ratio >= 0.25 && nested === Boolean(this.replyParent)) {
              this.loadCommentPage(loaded + COMMENT_PAGE_SIZE);
            }
          }, true)
      }, (loaded: number) => loaded.toString())
    }
  }

  @Builder
  commentsPanel() {
    Column() {
      Row({ space: 10 }) {
        if (this.replyParent) {
          Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(18).fontColor([INK])
          }.width(38).height(38).accessibilityText(tr('返回评论', this.uiLocale)).onClick(() => this.backToComments())
        }
        Text(this.replyParent ? tr('回复', this.uiLocale) : tr('评论', this.uiLocale)).fontSize(19).fontColor(INK).fontWeight(FontWeight.Bold)
        if (!this.replyParent && this.commentCount && !['评论', '評論'].includes(this.commentCount)) {
          Text(this.commentCount).fontSize(12).fontColor(SECONDARY)
        }
        Blank()
        Button(tr('关闭', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).fontSize(13).fontColor(this.accent).height(40)
          .accessibilityText(tr('关闭评论', this.uiLocale)).onClick(() => this.closeComments())
      }.width('100%').height(52).padding({ left: 17, right: 12 })
      Divider().color(COMMENT_LINE)
      Stack({ alignContent: Alignment.TopStart }) {
        Scroll(this.commentsScroller) {
          Column({ space: 16 }) {
            if (!this.commentsBusy && !this.commentsRetry && this.comments.length === 0) {
              Text(this.commentNotice || tr('暂无评论', this.uiLocale)).fontSize(14).fontColor(SECONDARY)
            }
            ForEach(this.comments, (comment: WebComment) => {
              this.commentRow(comment, false)
            }, (comment: WebComment) => comment.id + comment.repliesLabel + comment.likes + comment.liked + comment.disliked)
            if (!this.replyParent) {
              this.commentsFooter(this.comments.length, this.commentsHasMore, false)
            }
          }.width('100%').padding(17).alignItems(HorizontalAlign.Start)
        }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
          .visibility(this.replyParent ? Visibility.Hidden : Visibility.Visible)
          .accessibilityLevel(this.replyParent ? 'no-hide-descendants' : 'auto')
          .onReachEnd(() => {
            if (!this.replyParent && this.commentsHasMore && !this.commentsRetry) {
              this.loadCommentPage(this.comments.length + COMMENT_PAGE_SIZE);
            }
          })

        if (this.replyParent) {
          Scroll(this.repliesScroller) {
            Column({ space: 16 }) {
              this.commentRow(this.replyParent, false)
              Column() {
                ForEach(this.replies, (reply: WebComment, index: number) => {
                  this.replyBranch(reply, index === this.replies.length - 1 && !this.repliesHasMore)
                }, (reply: WebComment, index: number) => reply.id + reply.likes + reply.liked + reply.disliked +
                  (index === this.replies.length - 1 && !this.repliesHasMore))
                this.commentsFooter(this.replies.length, this.repliesHasMore, true)
              }.width('100%').padding({ left: 15 }).alignItems(HorizontalAlign.Start)
            }.width('100%').padding(17).alignItems(HorizontalAlign.Start)
          }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
            .onReachEnd(() => {
              if (this.repliesHasMore && !this.commentsRetry) {
                this.loadCommentPage(this.replies.length + COMMENT_PAGE_SIZE);
              }
            })
        }
      }.width('100%').layoutWeight(1)
      if (this.commentFeedback) {
        Text(this.commentFeedback).width('100%').fontSize(12).fontColor(SECONDARY)
          .padding({ left: 16, bottom: 5 })
      }
      if (this.replyDraftTo) {
        this.replyComposer()
      }
    }.width('100%').layoutWeight(1).backgroundColor($r('app.color.page_surface'))
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
       if (this.downloadMounted) {
         Web({ src: '', controller: this.downloadController })
           .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(false)
           .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
           .javaScriptOnDocumentStart(this.downloadScripts())
           .enableWebAVSession(false)
          .onControllerAttached(() => {
            this.downloadController.setAudioMuted(true);
            this.collectDownload();
          })
          .width('100%').height('100%').opacity(0).hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no-hide-descendants')
      }
      if (this.params?.id && !this.params.localPath && !this.standby) {
        Web({ src: youtubeLocalizedUrl(EMBED_ORIGIN + '/watch?v=' + this.params.id), controller: this.detailsController })
          .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
          .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(true)
          .enableWebAVSession(false)
          .onControllerAttached(() => {
            this.detailsController.setAudioMuted(true);
          })
          .onPageEnd(event => {
            if (event?.url.startsWith(EMBED_ORIGIN + '/watch?')) {
              this.detailsReady = true;
              this.beginDetails();
            }
          })
          .onErrorReceive(event => {
            if (event?.request.isMainFrame()) {
              this.commentsBusy = false;
              this.commentNotice = tr('暂时无法从 YouTube 加载评论。', this.uiLocale);
            }
          })
          .width('100%').height('100%').opacity(0).hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no-hide-descendants')
      }
      Column() {
        this.playback()
        if (!this.fullscreen && !this.minimized && !this.initialVideo.shorts) {
          if (this.params?.localPath) {
            Column({ space: 8 }) {
              Text(this.title).fontSize(17).fontColor(INK).fontWeight(FontWeight.Bold)
              Text(this.channel).fontSize(13).fontColor(SECONDARY)
            }.width('100%').alignItems(HorizontalAlign.Start).padding(16)
          } else if (this.commentsOpen) {
            this.commentsPanel()
          } else {
            this.videoInfo()
          }
        }
      }.width('100%').height('100%').backgroundColor(this.fullscreen || this.initialVideo.shorts ? BACKGROUND : $r('app.color.page_surface'))
        .onSizeChange((_previous, current) => {
          this.availableHeight = Number(current.height);
          this.availableWidth = Number(current.width);
          this.syncShortsWindow();
        })
      if (this.initialVideo.shorts && !this.minimized && !this.systemPip && this.commentsOpen) {
        Column() {
          this.commentsPanel()
        }.width('100%').height('68%').borderRadius({ topLeft: 24, topRight: 24 })
          .clip(true).backgroundColor($r('app.color.page_surface')).zIndex(5)
      }
    }.width('100%').height('100%')
  }
}
