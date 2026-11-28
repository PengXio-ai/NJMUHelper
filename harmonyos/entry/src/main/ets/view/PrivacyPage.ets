/**
 * 隐私协议页：Web 组件加载本地 rawfile HTML（参考本地项目 xndcourse 的 privacy.html 写法）
 * 入口：关于页（MineView/AboutPage）底部「隐私协议」入口
 */
import { webview } from '@kit.ArkWeb';
import { AppState } from '../common/AppState';
import { Const } from '../common/Constants';
import { PageHeader } from './common/UiKit';
import { T } from '../common/I18n';
import { NavImmersive } from '../common/NavImmersive';
import { PrivacyHosted } from '../common/PrivacyHosted';

@Component
export struct PrivacyPage {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  private controller: webview.WebviewController = new webview.WebviewController();
  /**
   * 托管侧的隐私声明链接（空串 = 用内置正文）。
   *
   * 官方 FAQ：「应用内（如设置、关于我们）的隐私声明链接需要调用 `getAppPrivacyMgmtInfo` 查询」
   * 「应用内不应出现非标隐私声明的相关链接」。内置 `rawfile/privacy.html` 就是非标链接 ——
   * 托管接管后必须展示托管那一条，否则正文与系统弹窗里的不是同一份，审核会当成两套协议。
   * 取不到（未接托管 / 未配）时回落内置正文，未接托管的设备仍有合法入口。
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
    // 只在托管真正接管时改用托管链接：type 必须是 FULL_MODE。
    // `linkOf` 失败返回空串，自动回落内置正文（未接托管的场景照常可看）。
    this.hostedUrl = PrivacyHosted.hostedActive()
      ? PrivacyHosted.linkOf(PrivacyHosted.LINK_PRIVACY) : '';
  }

  /** Web 源：有托管链接用托管，否则内置正文（两处唯一入口，避免重复写三元） */
  private webSrc(): string | Resource {
    return this.hostedUrl.length > 0 ? this.hostedUrl : $rawfile('privacy.html');
  }

  build() {
    NavDestination() {
      // 悬浮顶栏：正文(网页)占满全屏，上滑网页内容可从渐变下层透出
      Stack({ alignContent: Alignment.TopStart }) {
        // 协议正文（本地 rawfile HTML）：悬浮顶栏 + 网页全屏；加载完成后在文档头部注入可随滚动移动的留白段
        Web({ src: this.webSrc(), controller: this.controller })
          .width('100%')
          .height('100%')
          .backgroundColor(Color.Transparent)
          .darkMode(WebDarkMode.Auto)
          // 沉浸：Web 内部滚动也能喂给顶栏（onScroll 第 2 参是**绝对偏移**，与 onScrollOffset 语义一致）。
          // Web **没有 onScrollStop**：松手后进度会停在半空，所以这里自己做一个静止判定。
          .onScroll((e: OnScrollEvent) => {
            NavImmersive.onScrollOffset('legal-privacy', e.yOffset);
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
          title: T('隐私政策'),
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
