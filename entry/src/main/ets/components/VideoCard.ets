import { HomeCard } from '../feed/HomeSnapshot';
import { tr } from '../i18n/UiLanguage';

const INK = $r('app.color.page_text');
const MUTED = $r('app.color.page_secondary');
const SURFACE = '#FFFFFF';
const LIGHT = $r('app.color.page_raised');

@Builder
export function videoCard(card: HomeCard, open: () => void, aspect: number = 16 / 9, locale: string = '') {
  Column({ space: 4 }) {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Image(card.image).width('100%').height('100%').objectFit(ImageFit.Cover).alt(card.title)
      if (card.duration || card.shorts) {
        Text(tr(card.duration, locale) || 'Shorts').fontSize(10).fontColor(SURFACE)
          .backgroundColor('#D9212523').padding({ left: 5, right: 5, top: 3, bottom: 3 })
          .margin({ right: 5, bottom: 5 })
      }
    }.width('100%').aspectRatio(aspect).backgroundColor(LIGHT)
    Row({ space: 6 }) {
      if (card.avatar) {
        Image(card.avatar).width(18).height(18).borderRadius(9).objectFit(ImageFit.Cover)
      }
      Text(card.title).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        .fontSize(14).lineHeight(19).fontWeight(FontWeight.Medium).fontColor(INK)
    }.width('100%').alignItems(VerticalAlign.Top).margin({ top: 2 })
    if (card.author) {
      Text(card.author).width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .fontSize(12).fontColor(MUTED)
    }
    if (card.stats) {
      Text(card.stats).width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .fontSize(12).fontColor(MUTED)
    }
  }.width('100%').alignItems(HorizontalAlign.Start)
    .accessibilityText(card.title).onClick(() => open())
}
