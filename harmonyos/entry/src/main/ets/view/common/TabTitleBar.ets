/**
 * 各 Tab 页的顶栏组件（2.10.13 起从各页 @Builder 抽出）。
 *
 * 为什么要抽出来：顶栏要跟着滚动下标一起滑走，就得订阅 `navProgress`（每帧变）。
 * 如果留着页面根节点里做 `@Builder`，每帧（约 66 步）都要重跑整页 build()——
 * 首页 3400 行、课表 3270 行，滚动会直接卡到个位数帧率。
 * 抽成独立组件后，每帧只更新**本组件**的 translate，页面其余部分一次都不重建。
 *
 * 为什么不给这些组件传 `@BuilderParam`（虽然那样调用处更省事）：
 *   ArkUI v1 里 builder 的 `this` 解析依赖声明位置，跨组件传递时顶栏里
 *   `this.showTermSheet = true` 这类语句要么绑错实例、要么编译不过；
 *   课表页还有挂在宿主上的 `$$this.showShareSheet` 双向绑定，移出去直接编不过。
 *   所以这里一律**传值 + 传回调**：文案在页面侧算好，点击走回调。
 *
 * 位移量统一用「实测高度」而不是 `px2vp(topInsetPx) + 60`：全工程该表达式有 76 处
 * 且不统一（+60 / +68 / +86 / +104 / legacy 再 +14），硬算会在 legacy 主题下
 * 残留一条实色横条（Theme.barGradient 的 legacy 分支返回 rgba(主题色,0.62) 实色）。
 */
import { Theme } from '../../common/ThemeUtil';
import { AppearanceStore } from '../../common/AppearanceStore';
import { WallpaperTone } from '../../common/WallpaperTone';
import { Immersive } from './Immersive';
import { MaterialButton } from './MaterialButton';
import { BarTitle } from './UiKit';
import { T } from '../../common/I18n';

@Component
export struct HomeTitleBar {
  /** 沉浸进度（0~1）：与悬浮底栏共用同一个值，见 common/NavImmersive.ets */
  @StorageProp('navProgress') navP: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('subtitleColor') subtitleColor: string = '';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /**
   * 界面语言版本号：切换语言后自增，订阅它即可重建本组件。
   *
   * ⚠ 这里**必须有**：本组件把 `T('首页')` 写在自己的 build 里，而父页 HomeView
   * 传进来的只有 weekLabel / termLabel 两个字符串。父页重建时若这两个值没变，
   * ArkUI 不会重跑本组件 —— 表现为「切到 English，底部五个 Tab 都变了，
   * 首页左上角仍写着『首页』」，且要杀掉进程重进才正常。
   */
  @StorageProp('langRev') langRev: number = 0;

  /** 当前教学周文案（页面侧算好：「第 N 周」或「未开学」） */
  @Prop weekLabel: string = '';
  /** 当前学年学期文案 */
  @Prop termLabel: string = '';
  /** 点击学年学期胶囊：打开学期选择面板 */
  onTapTerm: () => void = () => {
  };

  /** 顶栏是否跟随滚动隐藏（全局开关，默认关；关闭时不读 navP → 不登记依赖、不重建） */
  @StorageProp('topBarHide') topHide: boolean = true;
  /** 顶栏实测高度（vp）：位移量按它算，不用字面量，见文件头 */
  @State headerH: number = 0;

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 底：主题色渐变 + 背景模糊（顶栏在时负责盖住其下的滚动内容）
      Column()
        .width('100%')
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .linearGradient({
          angle: 180,
          colors: Theme.barGradient(this.themeColor, this.barStyle)
        })
        .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
      // 点光源（与 PageHeader / 新闻页同一套色标）：让顶栏从「一块色纸」变成「受光的曲面」
      Column()
        .width('100%')
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .radialGradient({
          center: Theme.BAR_LIGHT_CENTER,
          radius: (this.getUIContext().px2vp(this.topInsetPx) + 60) * 1.15,
          colors: Theme.barLightColors(this.themeColor, this.isDarkMode, this.barStyle)
        })
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no')

      Row() {
        // 标题包壳 + layoutWeight(1)：Row 子组件 flexShrink 默认 0，
        // 不包壳时长标题（多语言）不会让位，右侧「第 N 周」「学年学期」两颗胶囊会被顶出顶栏右边界
        Row() {
          BarTitle({ title: T('首页') })
        }
        .layoutWeight(1)

        // 当前教学周（只读展示，不带点击）—— 沉浸光感常驻
        MaterialButton({
          btnRadius: 12,
          btnPersistent: true,
          btnBg: '#33FFFFFF',
          btnBlur: BlurStyle.Thin,
          btnMargin: { right: 8 }
        }) {
          Text(this.weekLabel)
            .fontSize(12)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
        }
        // 当前学年学期（点击展开学期选择）—— 沉浸光感常驻
        MaterialButton({
          btnRadius: 14,
          btnPersistent: true,
          btnOnClick: (): void => {
            this.onTapTerm();
          }
        }) {
          Row() {
            Text(this.termLabel)
              .fontSize(11)
              .fontColor(this.subtitleColor.length > 0 ? this.subtitleColor :
                WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
              // 「2026-2027 学年 第一学期」这类长文案在窄屏/大字号下会撑破胶囊：
              // 加个上限让它自己省略号，而不是把整颗胶囊顶出屏幕半截
              .constraintSize({ maxWidth: 110 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Image($r('app.media.list_bullet'))
              .width(14)
              .height(14)
              .fillColor(this.subtitleColor.length > 0 ? this.subtitleColor :
                WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
              .margin({ left: 4 })
          }
          .padding({ left: 10, right: 6, top: 4, bottom: 4 })
        }
      }
      .width('100%')
      .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
      // 左标题与右侧按钮组垂直居中对齐
      .alignItems(VerticalAlign.Center)
      .padding({ left: 16, right: 16, top: this.getUIContext().px2vp(this.topInsetPx) + 12, bottom: 12 })
    }
    .width('100%')
    // 内容穿透：整个三层标题栏悬浮最上层、不占布局空间，内容可滚入其下层
    .position({ x: 0, y: 0 })
    .zIndex(2)
    // 沉浸浏览：下滑整条顶栏移出屏幕，上滑按 1.8 倍回显（进度由 NavImmersive 统一驱动）。
    // 只做位移不做淡出：官方 DynamicHide 的语义就是纯位移（hideRatio），
    // 顶栏是"被推出视野"而不是"融化掉"。也**不能**挂 .animation()——跟手属性挂动画会和手指抢方向盘。
    .onAreaChange((_o: Area, n: Area) => {
      const h: number = n.height as number;
      if (h > 0 && Math.abs(h - this.headerH) > 0.5) {
        this.headerH = h;
      }
    })
    .translate({ y: this.topHide ? -this.navP * this.headerH : 0 })
  }
}

@Component
export struct MineTitleBar {
  @StorageProp('navProgress') navP: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  /** 点光源强度分深浅两档（见 Theme.barLightColors），所以这里也要订阅读色 */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 顶栏是否跟随滚动隐藏（全局开关，默认关；关闭时不读 navP → 不登记依赖、不重建） */
  @StorageProp('topBarHide') topHide: boolean = true;
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件（标题 `T('我的')` 写在 build 里） */
  @StorageProp('langRev') langRev: number = 0;
  @State headerH: number = 0;

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column()
        .width('100%')
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .linearGradient({
          angle: 180,
          colors: Theme.barGradient(this.themeColor, this.barStyle)
        })
        .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
      // 点光源（与 PageHeader / 新闻页同一套色标）：让顶栏从「一块色纸」变成「受光的曲面」
      Column()
        .width('100%')
        .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
        .radialGradient({
          center: Theme.BAR_LIGHT_CENTER,
          radius: (this.getUIContext().px2vp(this.topInsetPx) + 60) * 1.15,
          colors: Theme.barLightColors(this.themeColor, this.isDarkMode, this.barStyle)
        })
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no')
      Row() {
        BarTitle({ title: T('我的') })
        Blank()
      }
      .width('100%')
      .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
      .alignItems(VerticalAlign.Center)
      .padding({ left: 16, right: 16, top: this.getUIContext().px2vp(this.topInsetPx) + 12, bottom: 12 })
    }
    .width('100%')
    .position({ x: 0, y: 0 })
    .zIndex(2)
    .onAreaChange((_o: Area, n: Area) => {
      const h: number = n.height as number;
      if (h > 0 && Math.abs(h - this.headerH) > 0.5) {
        this.headerH = h;
      }
    })
    .translate({ y: this.topHide ? -this.navP * this.headerH : 0 })
  }
}