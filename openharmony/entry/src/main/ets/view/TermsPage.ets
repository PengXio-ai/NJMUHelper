/**
 * 用户协议页：Web 组件加载本地 rawfile HTML（与隐私协议页同构）
 * 入口：关于应用页底部「用户协议 & 隐私政策」卡片
 */
import { webview } from '@kit.ArkWeb';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { PageHeader } from './common/UiKit';
import { T } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';
import { PrivacyHosted } from '../common/PrivacyHosted';

@Component
export struct TermsPage {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  private controller: webview.WebviewController = new webview.WebviewController();
  /**
   * 托管侧的用户协议链接（空串 = 用内置正文）。
   * 官方要求应用内隐私/协议入口查询托管链接，不展示非标链接（见 PrivacyPage 同名字段注释）。
   */
  private hostedUrl: string = '';
  /**
   * Web 静止判定定时器。
   *
   * Web 组件只给 `onScroll`（无 `onScrollStop`），拿不到"手指离开"的时刻。
   * 不补这一层的话，进度会停在滑动的中间值上——顶栏卡在半空，既没藏起来也没回来。
   * 这里按"最后一次滚动后 180ms 无新事件"判定静止。
   */
  private idelTimer: number = -1;

  /** 收到滚动后重置静止判定；到点即当作松手收尾 */
  private touchScrollIndle(): void {
    if (this.idelTimer >= 0) {
      clearTimeout(this.idelTimer);
    }
    this.idelTimer = setTimeout(() => {
      this.idelTimer = -1;
      NavImmersive.onScrollStop();
    }, 180);
  }

  aboutToDisappear(): void {
    // 定时器必须显式清理：否则页面已销毁，回调还会去驱动全局沉浸进度
    if (this.idelTimer >= 0) {
      clearTimeout(this.idelTimer);
      this.idelTimer = -1;
    }
  }

  aboutToAppear(): void {
    this.hostedUrl = PrivacyHosted.hostedActive()
      ? PrivacyHosted.linkOf(PrivacyHosted.LINK_TERMS) : '';
  }

  /** Web 源：有托管链接用托管，否则内置正文 */
  private webSrc(): string | Resource {
    return this.hostedUrl.length > 0 ? this.hostedUrl : $rawfile('terms.html');
  }

  build() {
    NavDestination() {
      // 悬浮顶栏：正文(网页)占满全屏，上滑网页内容可从渐变下层透出
      Stack({ alignContent: Alignment.TopStart }) {
        Web({ src: this.webSrc(), controller: this.controller })
          .width('100%')
          .height('100%')
          .backgroundColor(Color.Transparent)
          .darkMode(WebDarkMode.Auto)
          // 沉浸：Web 内部滚动也能喂给顶栏（onScroll 第 2 参是**绝对偏移**，与 onScrollOffset 语义一致）。
          // Web **没有 onScrollStop**：松手后进度会停在半空，所以这里自己做一个静止判定。
          .onScroll((e: OnScrollEvent) => {
            NavImmersive.onScrollOffset('legal-terms', e.yOffset);
            this.touchScrollIndle();
          })
          .onPageEnd(() => {
            const barVp: number = this.getUIContext().px2vp(this.topInsetPx) + 60;
            this.controller.runJavaScript(
              `(function(){var s=document.getElementById('xju_top_spacer');` +
              `if(!s){s=document.createElement('div');s.id='xju_top_spacer';` +
              `s.style.width='100%';s.style.height='0px';s.style.flexShrink='0';` +
              `document.body.insertBefore(s,document.body.firstChild);}` +
              `s.style.height=${barVp}+'px';})()`, () => {
              });
          })
          .onLoadIntercept((event) => {
            if (event && event.data) {
              const url: string = event.data.getRequestUrl();
              if (url.startsWith('http://') || url.startsWith('https://')) {
                AppState.webUrl = url;
                AppState.webTitle = T('GitHub 开源仓库');
                AppState.stack.pushPath({ name: Const.ROUTE_WEB_PAGE });
                return true;
              }
            }
            return false;
          })

        // 统一头部（悬浮层）
        PageHeader({
          title: T('用户协议'),
          onBack: () => {
            AppState.stack.pop();
          }
        })
      }
      .width('100%')
      .height('100%')
    }
    .backgroundColor($r('app.color.bg_page'))
    .hideTitleBar(true)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
    .width('100%')
    .height('100%')
  }
}
