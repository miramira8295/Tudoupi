import { tr } from '../i18n/UiLanguage';
import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { hilog } from '../utils/AppHilog';
import { qtubeVideoCard } from '../components/VideoCard';
import { HomeCache } from '../feed/HomeCache';
import { HomeCard } from '../feed/HomeSnapshot';
import { BrowseLink, BrowseSnapshot, decodeNativeBrowse, READ_NATIVE_BROWSE, ADVANCE_NATIVE_BROWSE, isNativeBrowsePath }
  from '../feed/NativeBrowseData';
import { youtubeLocalizedUrl, youtubeLocaleParams } from '../player/PlaybackPreferences';

const BROWSE_ORIGIN = 'https://www.youtube.com';
const TEXT = $r('app.color.page_text');
const MUTED = $r('app.color.page_secondary');

/** 订阅/频道流懒加载行数据源：两卡一行，快照变化时整体刷新。 */
class BrowseCardRowSource implements IDataSource {
  private rows: HomeCard[][] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.rows.length;
  }

  getData(index: number): Object {
    return this.rows[index] ?? [];
  }

  replaceAll(rows: HomeCard[][]): void {
    this.rows = rows;
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener): boolean => item !== listener);
  }
}

@Component
export struct NativeBrowsePage {
  @StorageProp('qtubeUiLocale') uiLocale: string = 'zh-Hans';
  @Prop path: string;
  @Prop @Watch('onSectionChanged') section: string;
  @Prop bottomPadding: number = 16;
  @StorageProp('videoLinkAccent') accent: string = '#175EE8';
  @State @Watch('onSnapshotChanged') snapshot: BrowseSnapshot | undefined = undefined;
  @State busy: boolean = true;
  @State message: string = '';
  @State channelPath: string = '';
  @State channelTabs: BrowseLink[] = [];
  @State refreshing: boolean = false;
  onVideo: (card: HomeCard) => void = () => {};
  onBrowse: (path: string, title: string) => void = () => {};
  onSignIn: () => void = () => {};
  onProfile: (profile?: BrowseSnapshot) => void = () => {};
  onFeedScroll: (offset: number) => void = () => {};
  @Builder emptySettings() {}
  @BuilderParam mineSettings: () => void = this.emptySettings;
  private web: webview.WebviewController = new webview.WebviewController();
  private cardRowSource: BrowseCardRowSource = new BrowseCardRowSource();
  private cache?: HomeCache;
  private timer: number = -1;
  private generation: number = 0;
  private paging: boolean = false;
  private noMore: boolean = false;

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context) {
      this.cache = new HomeCache(context);
      const generation = this.generation;
      this.cache.readBrowse(this.cacheKey()).then(snapshot => {
        if (generation === this.generation && !this.snapshot && snapshot) {
          this.snapshot = snapshot;
        }
      }).catch(() => {});
    }
    this.syncCardRows();
  }

  aboutToDisappear(): void {
    this.generation++;
    clearTimeout(this.timer);
  }

  private sourcePath(): string {
    return this.channelPath || this.path;
  }

  private cacheKey(): string {
    return this.sourcePath() + '|' + youtubeLocaleParams();
  }

  private browseScript(): string {
    if (this.section !== 'search') {
      return READ_NATIVE_BROWSE;
    }
    return `(() => {
      const expected = new URL(${JSON.stringify(this.path)}, location.origin);
      const current = new URL(location.href);
      if (current.pathname !== expected.pathname ||
        [...expected.searchParams].some(([key, value]) => current.searchParams.get(key) !== value)) return '';
      return ${READ_NATIVE_BROWSE.trim().replace(/;$/, '')};
    })()`;
  }

  private refresh(forceNetwork: boolean = false): void {
    const generation = ++this.generation;
    clearTimeout(this.timer);
    this.busy = true;
    this.noMore = false;
    this.message = '';
    if (!this.snapshot) {
      this.cache?.readBrowse(this.cacheKey()).then(snapshot => {
        if (generation === this.generation && !this.snapshot && snapshot) {
          this.snapshot = snapshot;
        }
      }).catch(() => {});
    }
    try {
      const url = youtubeLocalizedUrl(BROWSE_ORIGIN + this.sourcePath());
      if (forceNetwork) {
        this.web.loadUrl(url, [{ headerKey: 'Cache-Control', headerValue: 'no-cache' }]);
      } else {
        this.web.loadUrl(url);
      }
      this.schedule(this.generation, 0);
    } catch (_) {
      this.finish(tr('暂时无法加载', this.uiLocale));
    }
  }

  private finish(message: string = ''): void {
    this.busy = false;
    this.refreshing = false;
    this.message = message;
  }

  private schedule(generation: number, attempt: number): void {
    clearTimeout(this.timer);
    this.timer = setTimeout(() => this.read(generation, attempt), 550);
  }

  private async read(generation: number, attempt: number): Promise<void> {
    if (generation !== this.generation) {
      return;
    }
    try {
      const data = decodeNativeBrowse(await this.web.runJavaScript(this.browseScript()));
      if (generation !== this.generation) {
        return;
      }
      if (data?.ready && (data.cards.length > 0 || data.links.length > 0 || attempt >= 8)) {
        if (data.tabs?.length) {
          this.channelTabs = data.tabs;
        }
        if (this.section === 'search' || !this.snapshot || data.cards.length || data.links.length || data.title || !data.signedIn) {
          this.snapshot = data;
        }
        hilog.info(0x0, 'QtubeBrowse', 'Rendered videos=%{public}d categories=%{public}d',
          data.cards.length, this.channelTabs.length);
        if (this.section === 'search' || data.cards.length || data.title || data.links.length) {
          this.cache?.replaceBrowse(this.cacheKey(), data).catch(() => {});
        }
        this.finish();
        return;
      }
    } catch (_) {
      // The source may still be navigating.
    }
    if (attempt >= 18) {
      this.finish(tr('暂时无法加载', this.uiLocale));
    } else {
      this.schedule(generation, attempt + 1);
    }
  }

  private async more(): Promise<void> {
    const before = this.snapshot;
    if (this.section === 'mine' || !before || this.busy || this.paging || this.noMore || !before.cards.length) {
      return;
    }
    const generation = this.generation;
    this.paging = true;
    try {
      let withoutContinuation = 0;
      const known = new Set(before.cards.map(card => card.id));
      for (let attempt = 0; attempt < 8 && this.generation === generation; attempt++) {
        const signal = await this.web.runJavaScript(ADVANCE_NATIVE_BROWSE);
        withoutContinuation = signal.includes('no-continuation') ? withoutContinuation + 1 : 0;
        await new Promise<void>(resolve => { setTimeout(resolve, 550); });
        if (this.generation !== generation) return;
        const next = decodeNativeBrowse(await this.web.runJavaScript(this.browseScript()));
        const additional = next?.cards.filter(card => !known.has(card.id)) || [];
        if (additional.length) {
          const snapshot: BrowseSnapshot = {
            title: before.title, subtitle: before.subtitle, description: before.description, avatar: before.avatar,
            signedIn: before.signedIn, ready: before.ready, links: before.links, tabs: before.tabs,
            cards: before.cards.concat(additional)
          };
          this.snapshot = snapshot;
          this.cache?.replaceBrowse(this.cacheKey(), snapshot).catch(() => {});
          hilog.info(0x0, 'QtubeBrowse', 'Appended videos=%{public}d total=%{public}d', additional.length, snapshot.cards.length);
          return;
        }
        if (withoutContinuation >= 4) {
          this.noMore = true;
          return;
        }
      }
    } catch (_) {
      // The next scroll to the end can retry.
    } finally {
      this.paging = false;
    }
  }

  private openCard(card: HomeCard): void {
    if (card.browsePath && isNativeBrowsePath(card.browsePath)) {
      this.onBrowse(card.browsePath, card.title);
    } else {
      this.onVideo(card);
    }
  }

  private selectChannelTab(link: BrowseLink): void {
    if (link.path === this.sourcePath() || !isNativeBrowsePath(link.path)) {
      return;
    }
    this.channelPath = link.path;
    this.snapshot = undefined;
    this.refresh();
  }

  private rows(): HomeCard[][] {
    const cards = this.snapshot?.cards ?? [];
    const result: HomeCard[][] = [];
    for (let offset = 0; offset < cards.length; offset += 2) {
      result.push(cards.slice(offset, offset + 2));
    }
    return result;
  }

  private onSnapshotChanged(): void {
    this.syncCardRows();
  }

  private onSectionChanged(): void {
    this.syncCardRows();
  }

  /** 把快照卡片同步进懒加载数据源（「我的」页不展示卡片流）。 */
  private syncCardRows(): void {
    this.cardRowSource.replaceAll(this.section === 'mine' ? [] : this.rows());
  }

  /** 取回懒加载行数据（IDataSource 项统一为 Object，这里还原成卡片数组）。 */
  private rowCards(item: Object): HomeCard[] {
    return item as HomeCard[];
  }

  @Builder
  linkButton(link: BrowseLink) {
    Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 5 }) {
        if (link.avatar) {
          Image(link.avatar).width(24).height(24).borderRadius(12).objectFit(ImageFit.Cover)
        }
        Text(link.title).fontSize(13).fontColor(this.accent).maxLines(1)
      }.padding({ left: 11, right: 11 })
    }.height(37).backgroundColor($r('app.color.page_raised')).onClick(() => this.onBrowse(link.path, link.title))
  }

  private additionalLinks(): BrowseLink[] {
    const links = this.snapshot?.links ?? [];
    if (this.section === 'mine') {
      return links.filter(link => !['/feed/history', '/feed/playlists', '/feed/watch_later', '/playlist?list=WL']
        .includes(link.path) && link.path !== this.profileChannel()?.path);
    }
    if (this.section === 'subscriptions') {
      return links.filter(link => link.path !== '/feed/channels');
    }
    return links.filter(link => !this.channelTabs.some(tab => tab.path === link.path));
  }

  private profileChannel(): BrowseLink | undefined {
    return this.snapshot?.links.find(link => /^\/(?:@|channel\/|user\/|c\/)/.test(link.path) &&
      isNativeBrowsePath(link.path));
  }

  private openProfile(): void {
    const channel = this.profileChannel();
    if (channel) {
      this.onBrowse(channel.path, this.snapshot?.title || tr('个人详情', this.uiLocale));
    } else {
      this.onProfile(this.snapshot);
    }
  }

  @Builder
  profileHeader() {
    if (this.section === 'mine') {
      Stack() {
        Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          Row({ space: 12 }) {
            if (this.snapshot?.avatar) {
              Image(this.snapshot?.avatar).width(52).height(52).borderRadius(13).objectFit(ImageFit.Cover)
            } else {
              Stack() {
                SymbolGlyph($r('sys.symbol.person')).fontSize(25).fontColor([MUTED])
              }.width(52).height(52).borderRadius(13).backgroundColor($r('app.color.page_raised'))
            }
            Column({ space: 3 }) {
              Text(this.snapshot?.title || tr('YouTube 账号', this.uiLocale)).fontSize(20).fontWeight(FontWeight.Bold).fontColor(TEXT)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              if (this.snapshot?.subtitle) {
                Text(this.snapshot.subtitle).fontSize(13).fontColor(MUTED).maxLines(1)
              }
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([MUTED])
          }.width('100%').padding({ left: 13, right: 15, top: 11, bottom: 11 })
        }.width('100%').padding(0).borderRadius(19).backgroundColor(Color.Transparent)
          .accessibilityText(tr('打开个人详情', this.uiLocale)).onClick(() => this.openProfile())
      }.width('100%').borderRadius(19).clip(true).backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
    } else if (this.snapshot?.title || this.snapshot?.avatar) {
      Row({ space: 12 }) {
        if (this.snapshot?.avatar) {
          Image(this.snapshot?.avatar).width(52).height(52).borderRadius(26).objectFit(ImageFit.Cover)
        }
        Column({ space: 4 }) {
          if (this.snapshot?.title) {
            Text(this.snapshot?.title).fontSize(21).fontWeight(FontWeight.Bold).fontColor(TEXT)
          }
          if (this.snapshot?.subtitle) {
            Text(this.snapshot?.subtitle).fontSize(13).fontColor(MUTED).maxLines(2)
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%')
    }
    if (this.snapshot?.description) {
      Text(this.snapshot?.description).fontSize(13).fontColor(MUTED).width('100%').maxLines(4)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    if (this.section === 'subscriptions' && this.snapshot?.signedIn) {
      Row() {
        this.linkButton({ title: tr('全部频道', this.uiLocale), path: '/feed/channels', avatar: '' })
      }.width('100%')
    }
    if (this.channelTabs.length) {
      Scroll() {
        Row({ space: 7 }) {
          ForEach(this.channelTabs, (link: BrowseLink) => {
            Button(link.title, { type: ButtonType.Capsule }).height(35).fontSize(13)
              .padding({ left: 12, right: 12 })
              .fontColor(link.path === this.sourcePath() ? Color.White : TEXT)
              .backgroundColor(link.path === this.sourcePath() ? this.accent : $r('app.color.page_raised'))
              .onClick(() => this.selectChannelTab(link))
          }, (link: BrowseLink) => link.path)
        }.width('100%')
      }.width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
    }
    if (this.additionalLinks().length) {
      Scroll() {
        Row({ space: 7 }) {
          ForEach(this.additionalLinks(), (link: BrowseLink) => {
            this.linkButton(link)
          }, (link: BrowseLink) => link.path)
        }
      }.width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Web({ src: '', controller: this.web })
        .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(true)
        .enableWebAVSession(false)
        .onControllerAttached(() => {
          this.web.setAudioMuted(true);
          this.refresh();
        })
        .onPageEnd(() => {
          if (this.busy) {
            this.schedule(this.generation, 0);
          }
        })
        .width('100%').height('100%').opacity(0).hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no-hide-descendants')
      Refresh({ refreshing: $$this.refreshing }) {
        List({ space: 13 }) {
          ListItem() {
            Column({ space: 13 }) {
              this.profileHeader()
              if (this.section === 'mine') {
                this.mineSettings()
              }
              if (this.section !== 'mine') {
                if (this.message) {
                  Row({ space: 8 }) {
                    Text(this.message).fontSize(14).fontColor(MUTED)
                    Button(tr('重试', this.uiLocale), { type: ButtonType.Capsule }).fontColor(this.accent).height(35)
                      .backgroundColor($r('app.color.page_raised')).onClick(() => this.refresh())
                  }.width('100%')
                }
                if (this.busy && !this.snapshot) {
                  LoadingProgress().width(28).height(28).color(this.accent).margin({ top: 30 })
                } else if (!this.snapshot?.cards.length && !this.snapshot?.links.length &&
                  !this.snapshot?.signedIn && this.section === 'subscriptions' && !this.message) {
                  Text(tr('登录后查看你订阅的频道', this.uiLocale)).fontSize(14).fontColor(MUTED)
                  Button(tr('登录 YouTube', this.uiLocale), { type: ButtonType.Capsule }).height(39).fontColor(Color.White)
                    .backgroundColor(this.accent).onClick(() => this.onSignIn())
                } else if (!this.busy && this.snapshot && !this.snapshot.cards.length &&
                  !this.snapshot.links.length && !this.message) {
                  Text(this.section === 'search' ? tr('没有找到结果', this.uiLocale) : tr('暂无可显示的视频', this.uiLocale)).fontSize(14).fontColor(MUTED)
                }
              }
            }.width('100%').alignItems(HorizontalAlign.Start)
          }
          LazyForEach(this.cardRowSource, (item: Object) => {
            ListItem() {
              Row({ space: 10 }) {
                ForEach(this.rowCards(item), (card: HomeCard) => {
                  Column() { qtubeVideoCard(card, () => this.openCard(card), 16 / 9, this.uiLocale) }.layoutWeight(1)
                }, (card: HomeCard) => card.id)
                if (this.rowCards(item).length === 1) {
                  Blank().layoutWeight(1)
                }
              }.width('100%').alignItems(VerticalAlign.Top)
            }
          }, (item: Object): string => this.rowCards(item).map((card: HomeCard): string => card.id).join('|'))
        }.width('100%').height('100%').scrollBar(BarState.Off)
          .cachedCount(4)
          .padding({ top: 13, left: 14, right: 14, bottom: this.bottomPadding })
          .onReachEnd(() => this.more())
          .onDidScroll((scrollOffset: number, _scrollState: ScrollState) => {
            this.onFeedScroll(scrollOffset);
          })
      }.width('100%').height('100%').onRefreshing(() => this.refresh(true))
    }.width('100%').height('100%').backgroundColor($r('app.color.page_surface'))
  }
}
