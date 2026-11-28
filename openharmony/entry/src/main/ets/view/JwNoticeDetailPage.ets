/**
 * 教务通知详情（原生渲染）
 *
 * 与「消息」的 NoticeDetailPage 区分：
 *   本页 = 教务处发布的通知公告（xwck_ckXw.html，含正文富文本与附件）
 *   那个 = 教务系统推送的调课/换教室消息（index_cxDbsy，含已读未读）
 *
 * 附件：直链必须带会话 Cookie 才能下（不带会 302 到统一认证）。
 * 现在**在应用内直接下载**：`HttpClient.getBinary()` 复用同一套 UA/Cookie/Referer 取回字节，
 * 落进沙箱 `filesDir/downloads/`，随后按类型预览 —— 图片走应用内全屏预览层，
 * 文档（pdf/doc/xlsx…）交给 Preview Kit（系统预览窗，仍有"用其他应用打开"）。
 * 仅当设备不支持预览时才提示"已保存到本机"，不再把用户推去网页版找下载目录。
 */
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperTone } from '../common/WallpaperTone';
import { Immersive } from './common/Immersive';
import { BackButton } from './common/BackButton';
import { WallpaperFill } from './common/WallpaperFill';
import { MaterialCard } from './common/MaterialCard';
import { EmptyTip, LoadingTip } from './common/UiKit';
import { ImmersiveShift } from './common/ImmersiveShift';
import { ImagePreview } from './common/ImagePreview';
import { NoticeApi } from '../api/NoticeApi';
import { HttpClient, SessionExpiredError } from '../api/HttpClient';
import { SiteBlock } from '../api/SiteHTML';
import { JwApi } from '../api/JwApi';
import { NoticeCardItem, NoticeDetail, NoticeFile } from '../model/NoticeModels';
import { LogStore } from '../common/LogStore';
import { FileDownloader } from '../common/FileDownloader';
import { Notify } from '../common/Notify';
import { promptAction } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { common, Want } from '@kit.AbilityKit';
import { T } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';

@Component
export struct JwNoticeDetailPage {
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('subtitleColor') subtitleColor: string = '';

  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State errorMsg: string = '';
  @State detail: NoticeDetail | null = null;
  @State title: string = '';
  /** 正在下载的附件 url（非空时该行显示「正在下载…」并拒绝重复点击） */
  @State downloading: string = '';
  /** 图片附件的应用内预览（非空 = 预览层打开） */
  @State previewPath: string = '';
  @State previewTitle: string = '';

  private xwbh: string = '';

  aboutToAppear(): void {
    const item: NoticeCardItem | null = AppState.currentJwNotice;
    if (item !== null) {
      this.xwbh = item.xwbh;
      this.title = item.title;
    }
    this.load();
  }

  private async load(): Promise<void> {
    if (this.xwbh.length === 0) {
      this.loading = false;
      this.errorMsg = T('通知参数缺失');
      return;
    }
    this.errorMsg = '';
    try {
      const d: NoticeDetail = await NoticeApi.fetchDetail(this.xwbh);
      this.detail = d;
      if (d.title.length > 0) {
        this.title = d.title;
      }
      // 判空要把 blocks 一起算上：纯图片通知（正文只有 <img>，richToText 得到空串）
      // 之前会被判成「未解析到正文」，于是正文区多出一条红色错误文字。
      if (d.text.length === 0 && d.blocks.length === 0 && d.files.length === 0) {
        this.errorMsg = T('未解析到正文，可到网页版查看');
      }
      // 服务端在打开详情时把 sfyd 置 1：本地也同步一下，避免列表红点不消失
      NoticeApi.markReadLocal(this.xwbh);
    } catch (e) {
      const msg: string = (e as Error).message ?? T('加载失败');
      this.errorMsg = msg;
      if (e instanceof SessionExpiredError) {
        // 教务会话过期是全局性的：交给上层统一显示重登入口（与其它教务页一致）
        HttpClient.markSessionExpired(`${Const.JW_BASE_URL}/jwglxt/xtgl/xwck_ckXw.html`);
      }
      LogStore.log('通知', '详情', '失败', msg);
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  private onRefresh(): void {
    this.refreshing = true;
    this.load();
  }

  private copyLink(): void {
    try {
      pasteboard.getSystemPasteboard().setDataSync(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN,
        `${this.title}\n${Const.JW_BASE_URL}/jwglxt/xtgl/xwck_cxMoreXwList.html`));
      Notify.ok(this.getUIContext(), T('已复制通知标题与列表地址'));
    } catch (e) {
      Notify.fail(this.getUIContext(), T('复制'));
    }
  }

  /**
   * 点附件：**在应用内下载**，然后按类型预览。
   *
   * 三条路径：
   *   ① 已经下过（沙箱里同名文件在）→ 直接预览，不重复耗流量；
   *   ② 图片 → 应用内全屏预览层（自带保存到相册 / 分享）；
   *   ③ 其它 → Preview Kit（系统预览窗，pdf/office 由系统渲染，可"用其他应用打开"）。
   * 下载失败才退回旧的两条路（复制链接 / 网页版打开），并说明原因。
   */
  private async onFileTap(f: NoticeFile): Promise<void> {
    if (this.downloading.length > 0) {
      return;
    }
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    this.downloading = f.url;
    try {
      const cached: string = FileDownloader.exists(ctx, f.url, f.name);
      if (cached.length > 0) {
        await this.openAttachment(f, cached);
        return;
      }
      Notify.info(this.getUIContext(), T('正在下载附件…'));
      const path: string = await FileDownloader.download(ctx, f.url, f.name);
      await this.openAttachment(f, path);
    } catch (e) {
      const err: Error = e as Error;
      LogStore.log('附件', '下载', '失败', `${f.name} → ${err.message}`);
      if (e instanceof SessionExpiredError) {
        Notify.warn(this.getUIContext(), T('登录已过期，请重新登录后再下载'));
      } else {
        this.fallbackDialog(f, err.message);
      }
    } finally {
      this.downloading = '';
    }
  }

  /**
   * 下载成功后的打开方式：图片走应用内预览，其余交给系统打开。
   *
   * ⚠ 开源鸿蒙版：没有 `@kit.PreviewKit`（HMS 能力，`filePreview`）。改用系统
   *   `ohos.want.action.viewData` + 文件 URI 交给系统选择器打开 —— 系统会列出能处理该
   *   MIME 的应用；没有可处理的应用时 startAbility 抛错，落到下面的「已保存到应用内」提示。
   */
  private async openAttachment(f: NoticeFile, path: string): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    if (FileDownloader.isImage(f.name)) {
      this.previewTitle = f.name;
      this.previewPath = path;
      return;
    }
    const uri: string = FileDownloader.uriOf(path);
    try {
      const want: Want = {
        action: 'ohos.want.action.viewData',
        uri: uri,
        type: FileDownloader.mimeOf(f.name)
      };
      await ctx.startAbility(want);
    } catch (e) {
      LogStore.log('附件', '预览', '失败', LogStore.errorOf(e as Object));
      Notify.warn(this.getUIContext(), T('已保存到应用内，但预览打开失败'));
    }
  }

  /** 下载失败兜底：说明原因 + 旧的两条路（复制链接 / 网页版打开） */
  private fallbackDialog(f: NoticeFile, reason: string): void {
    const detail: string = reason.length > 0 ? reason : T('网络不稳定或附件已归档');
    this.getUIContext().getPromptAction().showDialog({
      title: T('附件下载失败'),
      message: `${detail}\n\n${T('可复制直链到浏览器，或带着登录态在网页版里下载。')}`,
      buttons: [
        { text: T('取消'), color: $r('app.color.text_secondary') },
        { text: T('复制链接'), color: $r('app.color.text_secondary') },
        { text: T('网页版打开'), color: Theme.colorOf(this.themeColor), primary: true }
      ]
    }).then((res: promptAction.ShowDialogSuccessResponse) => {
      if (res.index === 1) {
        try {
          pasteboard.getSystemPasteboard().setDataSync(pasteboard.createData(
            pasteboard.MIMETYPE_TEXT_PLAIN, f.url));
          Notify.ok(this.getUIContext(), T('链接已复制'));
        } catch (e) {
          Notify.fail(this.getUIContext(), T('复制'));
        }
      } else if (res.index === 2) {
        AppState.webUrl = f.url;
        AppState.webTitle = f.name;
        AppState.webLoginMode = false;
        AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
      }
    });
  }

  /** 长按附件：只复制直链（给"要拿链接去别处用"的人留一条短路） */
  private copyFileUrl(f: NoticeFile): void {
    try {
      pasteboard.getSystemPasteboard().setDataSync(pasteboard.createData(
        pasteboard.MIMETYPE_TEXT_PLAIN, f.url));
      Notify.ok(this.getUIContext(), T('链接已复制'));
    } catch (e) {
      Notify.fail(this.getUIContext(), T('复制'));
    }
  }

  private weight(bold: boolean): FontWeight {
    return this.fwMode === 'follow'
      ? (bold ? FontWeight.Bold : FontWeight.Medium)
      : AppearanceStore.fontWeight(bold ? FontWeight.Bold : FontWeight.Medium);
  }

  @Builder
  header() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column()
        .width('100%')
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .linearGradient({ angle: 180, colors: Theme.barGradient(this.themeColor, this.barStyle) })
        .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
      Row() {
        BackButton({
          onBack: () => {
            AppState.stack.pop();
          }
        })
        Text(T('通知详情'))
          .fontSize(18)
          .fontWeight(this.weight(true))
          .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
          .margin({ left: 6 })
          .layoutWeight(1)
        Text(T('复制'))
          .fontSize(13)
          .fontColor(this.subtitleColor.length > 0 ? this.subtitleColor
            : WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .border({ width: 1, color: 'rgba(255,255,255,0.5)' })
          .borderRadius(12)
          .onClick(() => {
            this.copyLink();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 10, right: 16, bottom: 12, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
      .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
    }
    .width('100%')
  }

  @Builder
  metaRow() {
    Row() {
      if (this.detail !== null && this.detail.publisher.length > 0) {
        Text(`${T('发布人')} ${this.detail.publisher}`)
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
          // 与右侧发布时间同一行：发布人写成「处室 + 姓名」时会把时间顶出右边界
          // （Row 子节点 flexShrink 默认 0）
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '72%' })
      }
      Blank()
      if (this.detail !== null && this.detail.publishTime.length > 0) {
        Text(this.detail.publishTime)
          .fontSize(11)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
      }
    }
    .width('100%')
    .margin({ top: 8 })

    if (this.detail !== null && this.detail.views.length > 0) {
      Text(`${T('浏览')} ${this.detail.views}`)
        .fontSize(10)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
        .width('100%')
        .margin({ top: 4 })
    }
  }

  @Builder
  fileCard(f: NoticeFile) {
    MaterialCard({
      cardRadius: 12,
      cardPadding: 12,
      cardBg: GlassMaterial.cardBg($r('app.color.bg_card'), this.isDarkMode),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardMargin: { top: 8 },
      cardOnClick: () => {
        this.onFileTap(f);
      }
    }) {
      Row() {
        Image($r('app.media.doc_text_badge_magnifyingglass'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_secondary'))
        Column() {
          Text(f.name)
            .fontSize(12)
            .fontColor($r('app.color.text_primary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.downloading === f.url
            ? T('正在下载…')
            : T('点击在应用内下载并预览 · 长按复制链接'))
            .fontSize(10)
            // 副标题是"点了会发生什么"，要读得清（9fp + text_tertiary 在真机上几乎看不见）
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
            .margin({ top: 3 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 8 })
        Image($r('app.media.chevron_right'))
          .width(13)
          .height(13)
          .fillColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      // 长按只复制直链：给"要拿链接去别处用"的人一条短路，不干扰主路径的下载
      .gesture(LongPressGesture().onAction(() => {
        this.copyFileUrl(f);
      }))
    }
  }

  build() {
    NavDestination() {
      Stack() {
        WallpaperFill()
        Column() {
          ImmersiveShift({ shiftH: this.getUIContext().px2vp(this.topInsetPx) + 60 }) {
            this.header()
          }
          if (this.loading) {
            Column() {
              LoadingTip({ text: T('正在加载通知…') })
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else if (this.detail === null) {
            Column() {
              EmptyTip({ text: this.errorMsg.length > 0 ? this.errorMsg : T('通知加载失败') })
              Text(T('重试'))
                .fontSize(13)
                .fontColor(Theme.colorOf(this.themeColor))
                .padding({ top: 10 })
                .onClick(() => {
                  this.loading = true;
                  this.load();
                })
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else {
            Refresh({ refreshing: $$this.refreshing }) {
              Scroll() {
                Column() {
                  Text(this.title.length > 0 ? this.title : '--')
                    .fontSize(20)
                    .lineHeight(30)
                    .fontWeight(this.weight(true))
                    .fontColor($r('app.color.text_primary'))
                    .width('100%')

                  this.metaRow()
                  Divider().color($r('app.color.divider')).margin({ top: 12, bottom: 12 })

                  ForEach(this.detail.blocks, (b: SiteBlock, idx: number) => {
                    if (b.type === 'image') {
                      Image(b.value)
                        .width('100%')
                        .objectFit(ImageFit.Contain)
                        .borderRadius(8)
                        .margin({ top: 8, bottom: 8 })
                    } else if (b.type === 'heading') {
                      // 小标题：主题色竖条 + 加粗（原来和正文同字号，长通知分不出层级）
                      Row() {
                        Column()
                          .width(3)
                          .height(b.level <= 2 ? 16 : 14)
                          .borderRadius(2)
                          .backgroundColor(Theme.colorOf(this.themeColor))
                          .margin({ right: 8, top: 3 })
                        Text(b.value)
                          .fontSize(b.level <= 2 ? 17 : 16)
                          .lineHeight(25)
                          .fontWeight(this.weight(true))
                          .fontColor($r('app.color.text_primary'))
                          .layoutWeight(1)
                      }
                      .width('100%')
                      .alignItems(VerticalAlign.Top)
                      .margin({ top: 14, bottom: 6 })
                    } else if (b.type === 'table') {
                      // 表格：逐行文本 + 首行加粗（教务通知里大量名额表/课程表）
                      Scroll() {
                        Column() {
                          ForEach(b.rows, (row: string[], ri: number) => {
                            Row() {
                              ForEach(row, (cell: string, ci: number) => {
                                Text(cell.length > 0 ? cell : ' ')
                                  .fontSize(12)
                                  .lineHeight(18)
                                  .fontWeight(ri === 0 ? this.weight(true) : this.weight(false))
                                  .fontColor($r('app.color.text_primary'))
                                  .layoutWeight(1)
                                  .constraintSize({ minWidth: 70 })
                                  .padding({ left: 8, right: 8, top: 7, bottom: 7 })
                                  .border({ width: { right: 1 }, color: $r('app.color.divider') })
                              }, (cell: string, ci: number) => `nc_${ri}_${ci}`)
                            }
                            .width('100%')
                            .backgroundColor(ri === 0 ? $r('app.color.bg_chip') : Color.Transparent)
                            .border({ width: { bottom: 1 }, color: $r('app.color.divider') })
                          }, (row: string[], ri: number) => `nr_${ri}`)
                        }
                        .border({ width: 1, color: $r('app.color.divider') })
                        .borderRadius(8)
                        .clip(true)
                      }
                      .scrollable(ScrollDirection.Horizontal)
                      .scrollBar(BarState.Off)
                      .edgeEffect(EdgeEffect.None)
                      .width('100%')
                      .margin({ top: 8, bottom: 8 })
                    } else if (b.type === 'file') {
                      // 附件已在下方 files 区统一展示，正文里不重复
                      Column().width(0).height(0)
                    } else {
                      // ★ 正文段落：**不能加 maxLines/ellipsis**。
                      //   此前这里误抄了顶栏标题那套写法（`.maxLines(1)` + Ellipsis，注释还是
                      //   「固定 28 高（与顶栏基线对齐）/ 多语言长标题会垂直被裁」），于是详情页
                      //   的每一段正文都只显示一行、结尾带省略号 —— 用户点进去看到的就是
                      //   「一行字 + …」，也就是反馈里的「点击详情后看不到内容」。
                      //   标题需要单行截断，是为了和顶栏基线对齐；正文要的是整段换行展开。
                      Text(b.value)
                        .fontSize(16)
                        .lineHeight(28)
                        .fontColor($r('app.color.text_primary'))
                        .width('100%')
                        .margin({ bottom: 10 })
                    }
                  }, (b: SiteBlock, idx: number) => `nb_${idx}_${b.type}_${b.value.length}`)

                  if (this.detail.blocks.length === 0 && this.detail.text.length > 0) {
                    // 同上：纯文本兜底路径也必须允许换行，否则整篇正文会被压成一行
                    Text(this.detail.text)
                      .fontSize(16)
                      .lineHeight(28)
                      .fontColor($r('app.color.text_primary'))
                      .width('100%')
                  }

                  if (this.detail.files.length > 0) {
                    Text(T('附件'))
                      .fontSize(13)
                      .fontWeight(this.weight(true))
                      .fontColor($r('app.color.text_primary'))
                      .width('100%')
                      .margin({ top: 16 })
                    ForEach(this.detail.files, (f: NoticeFile) => {
                      this.fileCard(f)
                      // key 带下载态：副标题「正在下载…」写在生成器里，
                      // key 不含状态时 ArkUI 复用节点不重跑生成器，点了看不出在下载
                    }, (f: NoticeFile) => `nf_${f.url}_${this.downloading === f.url ? 'd' : 'n'}`)
                  }

                  if (this.errorMsg.length > 0) {
                    Text(this.errorMsg)
                      .fontSize(11)
                      .fontColor($r('app.color.state_warn'))
                      .width('100%')
                      .margin({ top: 12 })
                  }

                  if (JwApi.USE_MOCK && !AppState.debugNetwork) {
                    Text(T('示例数据 · 功能浏览模式'))
                      .fontSize(10)
                      .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                      .width('100%')
                      .textAlign(TextAlign.Center)
                      .margin({ top: 12 })
                  }

                  Column().height(this.getUIContext().px2vp(this.bottomInsetPx) + 28)
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
                .padding({ left: 16, right: 16, top: 8 })
              }
              .layoutWeight(1)
              .height('100%')
              .scrollBar(BarState.Off)
              .align(Alignment.Top)
              // 沉浸：顶栏跟着正文滑走（key 唯一）
              .onScroll((_x: number, y: number) => { NavImmersive.onScrollStep(y); })
              .onScrollStop(() => { NavImmersive.onScrollStop(); })
              .onReachStart(() => { NavImmersive.revealFromEdge(); })
              .edgeEffect(EdgeEffect.Spring)
            }
            .layoutWeight(1)
            .pullToRefresh(true)
            .onRefreshing(() => {
              this.onRefresh();
            })
          }
        }
        .width('100%')
        .height('100%')

        // 图片附件：应用内全屏预览层（保存到相册 / 分享都在这一层里）
        if (this.previewPath.length > 0) {
          ImagePreview({
            path: this.previewPath,
            title: this.previewTitle,
            onClose: (): void => {
              this.previewPath = '';
            }
          })
        }
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
  }
}
