/**
 * NavHotZone — 沉浸态下的「叫回底栏」热区
 *
 * 底栏跟手藏起来后有个死结：用户如果已经滚到页面底部，就没有内容可以再往上滑，
 * 也就再没有任何手势能把底栏叫回来（`onScroll` 收不到负增量）。
 * 这块贴底的透明热区就是那个兜底入口：轻点一下，底栏滑回。
 *
 * 只在隐藏过半时才渲染——不隐藏时高度为 0，连节点都不存在，不影响点击与滚动。
 * 高度取 24 + 安全区：够手指点到，又不至于把列表底部的滚动区域吃掉太多。
 */
import { NavImmersive } from '../../common/NavImmersive';
import { DeviceForm } from '../../common/DeviceForm';

@Component
export struct NavHotZone {
  @StorageProp('navProgress') navProgress: number = 0;
  /** 与底栏同一个底部留白（含系统导航条安全区） */
  @Prop bottomMargin: number = 4;

  private active(): boolean {
    return this.navProgress > 0.5;
  }

  /**
   * 热区高度：24vp（含安全区留白）+ 底栏边距。
   *
   * 只盖住最底一条，不往下扩展 —— 底栏藏起来时这块区域会吃掉列表底部的点击，
   * 而列表底部本来就留了 100vp 的空白，24 够点、也不会挡住正文。
   */
  private zoneHeight(): number {
    return this.active() ? 28 + this.bottomMargin : 0;
  }

  build() {
    Column() {
      if (this.active()) {
        Column()
          .width('100%')
          .height(this.zoneHeight())
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            NavImmersive.show(true);
          })
          // PC / 平板接鼠标：指针移到底部就唤出。触屏没有 hover，这段自然不生效
          .onHover((isHover: boolean) => {
            if (!isHover || !DeviceForm.hoverEnabled()) {
              return;
            }
            NavImmersive.show(true);
          })
      }
    }
    .width('100%')
    .height(this.zoneHeight())
    /**
     * 必须显式抬高层级。
     *
     * 本组件在 MainView 的 `Stack(Alignment.Bottom)` 里声明在 HdsTabs **之后**，
     * 而 native 模式下 Tabs 自己渲染底栏（排在 Tabs 内部更靠上的位置）。
     * 热区虽然靠布局贴底、不与 bar 重叠，但一旦底栏滑到半途、或系统给 bar 挂了
     * 阴影/材质层，点击就可能被 bar 抢走 —— 表现是"藏一半时点底部没反应"。
     * 抬高 zIndex 是安全的：底栏显示时热区高度为 0，不会挡住任何 Tab 点击。
     */
    .zIndex(2)
  }
}
