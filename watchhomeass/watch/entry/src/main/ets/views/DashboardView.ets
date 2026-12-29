import { appController } from '../common/AppController';
import { CardGroup, CardItem, FlashCard } from '../protocol/Models';
import {
  HOLD_DURATION_MS,
  HOLD_SLIDE_CANCEL_VP,
  formatCardStateBadge
} from '../protocol/StateMachine';

const HOLD_STEP_MS: number = 40;

function flashRenderKey(card: FlashCard): string {
  return `${card.version}|${card.id}|${card.category}|${card.title}|${card.primaryCode}|${card.detail}|${card.expiresAt}`;
}

function flashCategoryLabel(category: string): string {
  switch (category) {
    case 'parcel': return '快递';
    case 'train': return '高铁';
    case 'movie': return '电影';
    case 'hospital': return '医院';
    default: return '闪卡';
  }
}

function flashAccentColor(category: string): string {
  switch (category) {
    case 'parcel': return '#38BDF8';
    case 'train': return '#34D399';
    case 'movie': return '#F472B6';
    case 'hospital': return '#FBBF24';
    default: return '#A78BFA';
  }
}

function cardRenderKey(item: CardItem): string {
  return `${item.id}|${item.type}|${item.title}|${item.icon}|${item.risk}|${item.available ? '1' : '0'}|${item.state}|${item.subtitle}`;
}

function groupRenderKey(group: CardGroup): string {
  const parts: string[] = [];
  for (let i: number = 0; i < group.items.length; i++) {
    parts.push(cardRenderKey(group.items[i]));
  }
  return `${group.id}|${group.title}|${parts.join(';')}`;
}

class FlashListSource implements IDataSource {
  private items: FlashCard[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number { return this.items.length; }
  getData(index: number): FlashCard { return this.items[index]; }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) { this.listeners.push(listener); }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) { this.listeners.splice(index, 1); }
  }

  update(cards: FlashCard[]): void {
    this.items = cards;
    this.listeners.forEach((listener: DataChangeListener): void => { listener.onDataReloaded(); });
  }
}

function flashMetadata(card: FlashCard): string {
  const d: Date = new Date(card.expiresAt * 1000);
  const source: string = card.source === 'mail_163' ? '163 邮箱' :
    (card.source === 'phone_share' ? '手机分享' : '手机识别');
  return source + ' · ' + (d.getMonth() + 1) + '月' + d.getDate() + '日 ' +
    d.getHours() + ':' + d.getMinutes().toString().padStart(2, '0') + ' 到期';
}

@Component
export struct DashboardView {
  @StorageProp('groups') groups: CardGroup[] = [];
  @StorageProp('flashCards') @Watch('onFlashChanged') flashCards: FlashCard[] = [];
  @StorageProp('lastSyncText') lastSyncText: string = '--:--:--';
  @StorageProp('dashboardStale') dashboardStale: boolean = false;
  @StorageProp('hasSyncedOnce') hasSyncedOnce: boolean = false;
  @StorageProp('refreshing') refreshing: boolean = false;
  @StorageProp('networkOnline') networkOnline: boolean = true;
  @StorageProp('busyActionId') busyActionId: string = '';
  @StorageProp('pendingUnresolved') @Watch('onPendingChanged') pendingUnresolved: boolean = false;
  @StorageProp('busyStatusText') busyStatusText: string = '';
  @StorageProp('bannerText') bannerText: string = '';
  @StorageProp('bannerKind') bannerKind: string = 'info';
  @StorageProp('cancelHoldTick') @Watch('onCancelHold') cancelHoldTick: number = 0;

  @State holdingId: string = '';
  @State holdProgress: number = 0;
  @State confirmClearPending: boolean = false;
  @State clearingPending: boolean = false;
  @State confirmingFlash: FlashCard | null = null;
  @State detailFlash: FlashCard | null = null;
  private flashSource: FlashListSource = new FlashListSource();
  private detailScroller: Scroller = new Scroller();
  @State deletingFlash: boolean = false;

  private listScroller: Scroller = new Scroller();
  private crownAccum: number = 0;
  private holdTimer: number = -1;
  private holdStartMs: number = 0;
  private holdEpoch: number = -1;
  private holdStartX: number = 0;
  private holdStartY: number = 0;
  private holdTriggered: boolean = false;
  private holdItem: CardItem | null = null;

  aboutToAppear(): void {
    this.flashSource.update(this.flashCards);
  }

  aboutToDisappear(): void {
    this.cancelHold();
    this.confirmClearPending = false;
    this.confirmingFlash = null;
    this.detailFlash = null;
  }

  onCancelHold(): void {
    this.cancelHold();
    this.confirmingFlash = null;
    this.detailFlash = null;
  }

  onFlashChanged(): void {
    this.flashSource.update(this.flashCards);
    const selected: FlashCard | null = this.confirmingFlash ?? this.detailFlash;
    if (selected !== null && !this.flashCards.some((item: FlashCard): boolean =>
      flashRenderKey(item) === flashRenderKey(selected))) {
      this.confirmingFlash = null;
      this.detailFlash = null;
    }
  }

  private async confirmDeleteFlash(): Promise<void> {
    const target: FlashCard | null = this.confirmingFlash;
    if (target === null || this.deletingFlash) {
      return;
    }
    this.deletingFlash = true;
    try {
      await appController.deleteFlashCard(target.id, target.version ?? '');
    } finally {
      this.deletingFlash = false;
      this.confirmingFlash = null;
    }
  }

  onPendingChanged(): void {
    if (!this.pendingUnresolved) {
      this.confirmClearPending = false;
    }
  }

  private async doClearPending(): Promise<void> {
    if (this.clearingPending) {
      return;
    }
    this.clearingPending = true;
    try {
      await appController.acknowledgeUnresolvedOperation();
    } finally {
      this.clearingPending = false;
      this.confirmClearPending = false;
    }
  }

  private cancelHold(): void {
    if (this.holdTimer >= 0) {
      clearInterval(this.holdTimer);
      this.holdTimer = -1;
    }
    this.holdingId = '';
    this.holdProgress = 0;
    this.holdItem = null;
  }

  private startHold(item: CardItem, x: number, y: number): void {
    if (this.busyActionId.length > 0 || this.pendingUnresolved || this.refreshing || item.risk !== 'medium') {
      return;
    }
    this.cancelHold();
    this.holdEpoch = appController.beginCardHold(item);
    if (this.holdEpoch < 0) {
      return;
    }
    this.holdingId = item.id;
    this.holdProgress = 4;
    this.holdStartMs = Date.now();
    this.holdStartX = x;
    this.holdStartY = y;
    this.holdTriggered = false;
    this.holdItem = item;

    this.holdTimer = setInterval((): void => {
      if (this.holdingId !== item.id || this.holdItem === null) {
        this.cancelHold();
        return;
      }
      const elapsed: number = Date.now() - this.holdStartMs;
      const pct: number = Math.min(100, Math.round((elapsed * 100) / HOLD_DURATION_MS));
      this.holdProgress = pct;
      if (elapsed >= HOLD_DURATION_MS) {
        const target: CardItem = this.holdItem;
        this.holdTriggered = true;
        this.cancelHold();
        appController.dispatchCardAction(target, this.holdEpoch);
      }
    }, HOLD_STEP_MS);
  }

  private handleMediumTouch(item: CardItem, event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      if (event.touches.length > 0) {
        this.startHold(item, event.touches[0].x, event.touches[0].y);
      }
      return;
    }
    if (event.type === TouchType.Move) {
      if (this.holdingId === item.id && event.touches.length > 0) {
        const dx: number = Math.abs(event.touches[0].x - this.holdStartX);
        const dy: number = Math.abs(event.touches[0].y - this.holdStartY);
        if (dx > HOLD_SLIDE_CANCEL_VP || dy > HOLD_SLIDE_CANCEL_VP) {
          this.cancelHold();
        }
      }
      return;
    }
    if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      const wasHolding: boolean = this.holdingId === item.id;
      const elapsed: number = Date.now() - this.holdStartMs;
      let movedLittle: boolean = false;
      if (event.touches.length > 0) {
        const dx: number = Math.abs(event.touches[0].x - this.holdStartX);
        const dy: number = Math.abs(event.touches[0].y - this.holdStartY);
        movedLittle = dx < 10 && dy < 10;
      }
      const triggered: boolean = this.holdTriggered;
      this.cancelHold();
      if (event.type === TouchType.Up && wasHolding && !triggered && movedLittle && elapsed < HOLD_DURATION_MS) {
        appController.showBanner('请长按 0.8 秒确认执行', 'info', 2200);
      }
    }
  }

  private iconResource(name: string): Resource {
    switch (name) {
      case 'light': return $r('app.media.icon_light');
      case 'switch': return $r('app.media.icon_switch');
      case 'scene': return $r('app.media.icon_scene');
      case 'temp': return $r('app.media.icon_temp');
      case 'humidity': return $r('app.media.icon_humidity');
      case 'cpu': return $r('app.media.icon_cpu');
      case 'mem': return $r('app.media.icon_mem');
      case 'disk': return $r('app.media.icon_disk');
      case 'server': return $r('app.media.icon_server');
      case 'power': return $r('app.media.icon_power');
      default: return $r('app.media.icon_sensor');
    }
  }

  private badgeBg(item: CardItem): string {
    if (!item.available) {
      return '#452328';
    }
    if (item.type === 'ha_switch' && item.state === 'on') {
      return '#1CC9A0';
    }
    if (item.type === 'wol' && item.state === 'reachable') {
      return '#1E4E46';
    }
    if (item.risk === 'medium') {
      return '#3B2F18';
    }
    return '#2A303A';
  }

  private badgeFg(item: CardItem): string {
    if (!item.available) {
      return '#FCA5A5';
    }
    if (item.type === 'ha_switch' && item.state === 'on') {
      return '#041614';
    }
    if (item.risk === 'medium') {
      return '#FCD34D';
    }
    return '#E2E8F0';
  }

  private bannerColor(): string {
    if (this.bannerKind === 'success') {
      return '#1CC9A0';
    }
    if (this.bannerKind === 'warn') {
      return '#FBBF24';
    }
    if (this.bannerKind === 'error') {
      return '#F87171';
    }
    return '#93C5FD';
  }

  private cardSubtitle(item: CardItem): string {
    if (this.busyActionId === item.id && this.busyStatusText.length > 0) {
      return this.busyStatusText;
    }
    if (this.holdingId === item.id) {
      return `继续按住确认 (${this.holdProgress}%)`;
    }
    if (item.subtitle.length > 0) {
      return item.subtitle;
    }
    if (item.risk === 'medium' && item.available) {
      return '长按 0.8s 执行';
    }
    return '';
  }

  @Builder
  renderCard(item: CardItem) {
    Stack({ alignContent: Alignment.BottomStart }) {
      // Crisp embedded hold progress strip at card bottom (avoids Stack auto-height 100% quirk).
      if (this.holdingId === item.id && this.holdProgress > 0) {
        Row()
          .width(`${this.holdProgress}%`)
          .height(4)
          .backgroundColor('#F59E0B')
          .borderRadius(2)
      }

      Row({ space: 8 }) {
        Stack() {
          Image(this.iconResource(item.icon))
            .width(18)
            .height(18)
        }
        .width(30)
        .height(30)
        .borderRadius(15)
        .backgroundColor(item.available && item.state === 'on' ? '#163D36' : '#242933')

        Column({ space: 2 }) {
          Text(item.title)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor('#F8FAFC')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')

          if (this.cardSubtitle(item).length > 0) {
            Text(this.cardSubtitle(item))
              .fontSize(10)
              .fontColor(this.holdingId === item.id ? '#FCD34D' : '#94A3B8')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Text(formatCardStateBadge(item))
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.badgeFg(item))
          .backgroundColor(this.badgeBg(item))
          .padding({ left: 7, right: 7, top: 3, bottom: 3 })
          .borderRadius(10)
          .maxLines(1)
      }
      .width('100%')
      .padding({ left: 10, right: 10, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .constraintSize({ minHeight: 54 })
    .backgroundColor(this.holdingId === item.id ? '#242016' : '#161A20')
    .borderRadius(18)
    .opacity(item.available ? 1.0 : 0.62)
    .clip(true)
    .onClick((): void => {
      if (item.risk === 'readonly' || item.type === 'ha_state' || item.type === 'metric_readonly') {
        return;
      }
      if (item.risk === 'medium' && item.available) {
        return;
      }
      appController.handleCardTap(item);
    })
    .onTouch((event: TouchEvent): void => {
      if (item.risk === 'medium' && item.available) {
        this.handleMediumTouch(item, event);
      }
    })
  }

  @Builder
  renderFlashCard(card: FlashCard) {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text(flashCategoryLabel(card.category))
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor('#061214')
          .backgroundColor(flashAccentColor(card.category))
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(8)

        Text(card.title)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor('#E2E8F0')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(card.primaryCode)
        .fontSize(22)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      if (card.detail.length > 0) {
        Text(card.detail)
          .fontSize(10)
          .fontColor('#CBD5E1')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .backgroundColor('#13222E')
    .border({ width: 1, color: '#244156' })
    .borderRadius(18)
    .gesture(GestureGroup(GestureMode.Exclusive,
      LongPressGesture({ repeat: false, duration: 600 }).onAction((): void => {
        if (!this.deletingFlash) { this.confirmingFlash = card; }
      }),
      TapGesture().onAction((): void => {
        if (!this.deletingFlash) { this.detailFlash = card; }
      })
    ))
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column() {
        List({ space: 8, scroller: this.listScroller }) {
          // Top status header + manual refresh
          ListItem() {
            Column({ space: 6 }) {
              Row({ space: 6 }) {
                Row()
                  .width(7)
                  .height(7)
                  .borderRadius(4)
                  .backgroundColor(this.networkOnline ? '#1CC9A0' : '#EF4444')
                Text(this.lastSyncText)
                  .fontSize(11)
                  .fontColor('#CBD5E1')
                if (this.dashboardStale) {
                  Text('已过期')
                    .fontSize(10)
                    .fontColor('#FCD34D')
                    .backgroundColor('#3B2F18')
                    .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                    .borderRadius(6)
                }
                Blank()
                Row({ space: 3 }) {
                  Image($r('app.media.icon_refresh'))
                    .width(12)
                    .height(12)
                  Text(this.refreshing ? '刷新中' : '刷新')
                    .fontSize(11)
                    .fontColor('#E2E8F0')
                }
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .backgroundColor('#232933')
                .borderRadius(12)
                .onClick((): void => {
                  if (!this.refreshing && this.busyActionId.length === 0) {
                    appController.refreshDashboard(true);
                  }
                })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              if (this.pendingUnresolved && this.busyActionId.length === 0) {
                Column({ space: 5 }) {
                  Text('上次操作未确认 · 点击刷新核对')
                    .fontSize(11)
                    .fontColor('#FBBF24')
                    .textAlign(TextAlign.Center)
                    .width('100%')

                  if (!this.confirmClearPending) {
                    Button('已核对设备，解除锁定')
                      .fontSize(11)
                      .fontColor('#FCD34D')
                      .backgroundColor('#3B2F18')
                      .height(28)
                      .width('100%')
                      .enabled(!this.refreshing && !this.clearingPending)
                      .onClick((): void => {
                        this.confirmClearPending = true;
                      })
                  } else {
                    Text('仅清除本机记录，不会重发指令')
                      .fontSize(10)
                      .fontColor('#CBD5E1')
                      .textAlign(TextAlign.Center)
                      .width('100%')

                    Row({ space: 6 }) {
                      Button('取消')
                        .fontSize(11)
                        .fontColor('#E2E8F0')
                        .backgroundColor('#272C35')
                        .height(28)
                        .layoutWeight(1)
                        .enabled(!this.clearingPending)
                        .onClick((): void => {
                          this.confirmClearPending = false;
                        })

                      Button(this.clearingPending ? '解除中' : '确认解除')
                        .fontSize(11)
                        .fontColor('#061214')
                        .fontWeight(FontWeight.Medium)
                        .backgroundColor('#F59E0B')
                        .height(28)
                        .layoutWeight(1)
                        .enabled(!this.clearingPending && !this.refreshing)
                        .onClick((): void => {
                          this.doClearPending();
                        })
                    }
                    .width('100%')
                  }
                }
                .width('100%')
                .padding(8)
                .backgroundColor('#1E1A14')
                .borderRadius(12)
              }
              if (this.bannerText.length > 0) {
                Text(this.bannerText)
                  .fontSize(11)
                  .fontColor(this.bannerColor())
                  .backgroundColor('#131820')
                  .padding({ left: 8, right: 8, top: 5, bottom: 5 })
                  .borderRadius(10)
                  .width('100%')
                  .textAlign(TextAlign.Center)
              }
            }
            .width('100%')
          }

          ListItem() {
            Row() {
              Text(this.flashCards.length > 0 ? '闪卡 · 长按销毁' : '临时闪卡')
                .fontSize(11)
                .fontColor('#CBD5E1')
              Blank()
              Button('刷新闪卡')
                .fontSize(11)
                .height(30)
                .fontColor('#38BDF8')
                .backgroundColor('#13222E')
                .enabled(!this.refreshing && !this.deletingFlash && this.busyActionId.length === 0)
                .onClick((): void => { appController.refreshFlashCards(); })
            }
            .width('100%')
          }
          LazyForEach(this.flashSource, (card: FlashCard) => {
            ListItem() {
              this.renderFlashCard(card)
            }
          }, (card: FlashCard): string => flashRenderKey(card))

          if (this.groups.length === 0) {
            ListItem() {
              Column({ space: 6 }) {
                Text(this.refreshing ? '正在同步网关状态…' : (this.hasSyncedOnce ? '暂无已授权设备' : '尚未同步到网关状态'))
                  .fontSize(13)
                  .fontColor('#CBD5E1')
                Text(this.hasSyncedOnce ? '请在飞牛网关管理页面勾选设备并授权本手表' : '请检查网络连接后点击右上角刷新')
                  .fontSize(11)
                  .fontColor('#64748B')
                  .textAlign(TextAlign.Center)
              }
              .width('100%')
              .padding({ top: 18, bottom: 18, left: 8, right: 8 })
              .backgroundColor('#14181E')
              .borderRadius(16)
            }
          } else {
            ForEach(this.groups, (group: CardGroup) => {
              ListItem() {
                Column({ space: 6 }) {
                  Text(group.title)
                    .fontSize(11)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#94A3B8')
                    .padding({ left: 6, top: 2 })
                    .width('100%')

                  ForEach(group.items, (item: CardItem) => {
                    this.renderCard(item)
                  }, (item: CardItem): string => cardRenderKey(item))
                }
                .width('100%')
              }
            }, (group: CardGroup): string => groupRenderKey(group))
          }

          // Bottom settings entry
          ListItem() {
            Row({ space: 6 }) {
              Image($r('app.media.icon_settings'))
                .width(15)
                .height(15)
              Text('设置与解绑')
                .fontSize(12)
                .fontColor('#CBD5E1')
            }
            .width('100%')
            .height(38)
            .justifyContent(FlexAlign.Center)
            .alignItems(VerticalAlign.Center)
            .backgroundColor('#1A2028')
            .borderRadius(18)
            .margin({ top: 6 })
            .onClick((): void => {
              appController.openSettings();
            })
          }
        }
        .width('86%')
        .height('100%')
        .scrollBar(BarState.Off)
        .contentStartOffset(32)
        .contentEndOffset(50)
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Center)
      .backgroundColor('#000000')
      .focusable(true)
      .defaultFocus(true)
      .onDigitalCrown((event: CrownEvent): void => {
        if (event.action !== CrownAction.UPDATE || this.confirmingFlash !== null) {
          return;
        }
        // Crown scrolls only; never dispatches any device action.
        const scroller: Scroller = this.detailFlash === null ? this.listScroller : this.detailScroller;
        this.crownAccum += event.degree;
        while (this.crownAccum >= 20) {
          this.crownAccum -= 20;
          scroller.scrollBy(0, 30);
        }
        while (this.crownAccum <= -20) {
          this.crownAccum += 20;
          scroller.scrollBy(0, -30);
        }
      })

      if (this.detailFlash !== null) {
        Column({ space: 8 }) {
          Scroll(this.detailScroller) {
            Column({ space: 8 }) {
              Text(this.detailFlash.title)
                .fontSize(14)
                .fontColor('#CBD5E1')
              Text(this.detailFlash.primaryCode)
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor('#38BDF8')
                .wordBreak(WordBreak.BREAK_ALL)
              Text(this.detailFlash.detail)
                .fontSize(13)
                .fontColor('#F8FAFC')
              Text(flashMetadata(this.detailFlash))
                .fontSize(11)
                .fontColor('#94A3B8')
            }
            .width('100%')
          }
          .layoutWeight(1)
          .width('78%')
          Button('返回')
            .fontSize(13)
            .height(34)
            .backgroundColor('#272C35')
            .onClick((): void => { this.detailFlash = null; })
        }
        .padding({ top: 36, bottom: 26 })
        .width('100%')
        .height('100%')
        .backgroundColor('#000000')
        .onClick((): void => {})
      }

      if (this.confirmingFlash !== null) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#CC000000')
            .onClick((): void => {
              if (!this.deletingFlash) {
                this.confirmingFlash = null;
              }
            })

          Column({ space: 8 }) {
            Text('确认已完成并销毁？')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor('#F8FAFC')
            Text(this.confirmingFlash.title)
              .fontSize(11)
              .fontColor('#94A3B8')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.confirmingFlash.primaryCode)
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor('#38BDF8')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })

            Row({ space: 8 }) {
              Button('取消')
                .fontSize(12)
                .fontColor('#E2E8F0')
                .backgroundColor('#272C35')
                .height(34)
                .layoutWeight(1)
                .enabled(!this.deletingFlash)
                .onClick((): void => {
                  this.confirmingFlash = null;
                })

              Button(this.deletingFlash ? '销毁中' : '销毁')
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor('#FFFFFF')
                .backgroundColor('#DC2626')
                .height(34)
                .layoutWeight(1)
                .enabled(!this.deletingFlash)
                .onClick((): void => {
                  this.confirmDeleteFlash();
                })
            }
            .width('100%')
          }
          .width('84%')
          .padding(14)
          .backgroundColor('#161C24')
          .border({ width: 1, color: '#334155' })
          .borderRadius(20)
          .alignItems(HorizontalAlign.Center)
          .onClick((): void => {
            // Consume taps on the dialog card itself.
          })
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }
}
