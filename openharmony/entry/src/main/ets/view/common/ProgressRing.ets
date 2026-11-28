/**
 * 学业进度环 —— 学业情况页专用的环形完成度指示器。
 *
 * 为什么单独抽一个文件而不是塞进 UiKit：
 *   ① 它只服务于学业页的「学分完成度 / 门数完成度」，属性（百分比、中心数值、副标题、
 *      环色）与通用 StatCell 完全不同，塞进 UiKit 会让那个文件变成杂物筐；
 *   ② 它是**纯绘制**组件（系统 Progress 环 + 文字），不订阅业务数据，
 *      放在 UiKit 里容易被误认为"通用可复用"，实际语义只管学业进度。
 *
 * 实现选择（重要）：
 *   不用 `Canvas` + `arc()`：Canvas 需要在 onReady 里拿 ctx 画，尺寸变化（PC 拖窗口、
 *   折叠屏展开、平板旋转）必须手动重新绘制，一旦漏掉 resize 回调就会残留旧弧线。
 *   这里用系统 `Progress({ type: ProgressType.Ring })`：自带圆角端点、动画、RTL
 *   与深色适配，且跟随尺寸自动重排，不需要任何 onReady / onAreaChange 手动重绘 ——
 *   这是本项目唯一能保证"不同屏幕尺寸下显示正常"的环形进度写法。
 *
 * 2.10.21 颜色与光感改造（改这些先读这段）：
 *   · **颜色必须走资源**（`app.color.*`），不能硬编码 hex：深浅色是两套资源，
 *     硬编码的 `#0A66C2` 在深色卡片上几乎看不见，`#E6E9EE` 底环在深色下亮得刺眼。
 *   · **渐变走 LinearGradient 而不是单一色**：环是圆弧，单色显得平；
 *     同色系「亮 → 深」的扫过感才有金属反光的观感。深浅色各给一组端点。
 *   · 全部颜色都按 `isDarkMode` 分支，不要指望系统替 hex 做对比度补偿。
 *
 * ⚠ **绝对不要给 Progress 挂 `.shadow()`**（曾经踩过）：
 *    Progress 的节点是一个**正方形**，圆环只是画在这个方框里的图形；`.shadow()` 作用在
 *    节点轮廓上而不是圆弧上，于是环的下方会出现一圈「方形阴影的底边」——
 *    表现为环底部多出一条横着的灰影，方框四个角还有残留。
 *    光感改用「同尺寸、更粗、极低透明度的底环」表达：它本身就是圆的，
 *    既不会出现方角，也随尺寸自动缩放，不需要任何测量。
 */
import { AppearanceStore } from '../../common/AppearanceStore';
import { GlassMaterial } from '../../common/GlassMaterial';

/**
 * 环形进度：中心大字号百分比 + 下方说明。
 *
 * 尺寸策略：环直径由调用方通过 `ringSize` 指定（vp），文字绝对定位在环心，
 * 因此环放大时文字不会跟着被拉伸（字号保持在可读区间）。
 */
@Component
export struct ProgressRing {
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  /** 深色模式：环的渐变端点与底环、光晕都要换一套，不能只靠系统对 hex 兜底 */
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 百分比 0~100；< 0 表示无数据（环画成灰色空环，中心显示 --） */
  @Prop percent: number = -1;
  /** 环直径（vp） */
  @Prop ringSize: number = 96;
  /** 环线宽（vp） */
  @Prop strokeWidth: number = 8;
  /** 中心主文字（已格式化好的字符串，如 '32.4%'）；空串则由 percent 自动生成 */
  @Prop caption: string = '';
  /** 中心下方小字（如 '学分' / '门数'） */
  @Prop subLabel: string = '';
  /** 进度环颜色；不传按完成度分档（传了就不做渐变，尊重调用方） */
  color: ResourceColor = '';
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅 */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  /** 灰字广播依赖登记（副标题用灰字色） */
  @StorageProp('grayTick') grayTick: number = 0;

  /** 完成度档位：0 无数据 / 1 <40 / 2 <70 / 3 <95 / 4 ≥95 */
  private band(): number {
    const p: number = this.percent;
    if (p < 0) {
      return 0;
    }
    if (p < 40) {
      return 1;
    }
    if (p < 70) {
      return 2;
    }
    if (p < 95) {
      return 3;
    }
    return 4;
  }

  /** 环色：显式传入优先（单色）；否则按档位给「亮 → 深」渐变。 */
  private ringColor(): ResourceColor | LinearGradient {
    if (this.color !== '') {
      return this.color;
    }
    const band: number = this.band();
    const dark: boolean = this.isDarkMode;
    if (band === 0) {
      // 无数据：不抢眼，用比底环稍深一档的中性色
      return dark ? '#4A5050' : '#C4CAD2';
    }
    if (band === 1) {
      // 低完成度：橙，提示"还差不少"但不刺眼。
      // ⚠ 渐变**两端都要够深**。原来浅色档是 #F0A45C → #D97A18，起点对白卡只有 2.06，
      //   而环是从 12 点方向顺时针长出 —— 进度越小，露出来的恰恰是那段近乎透明的起点，
      //   「刚起步」反而成了最看不见的状态。起点收到 4.63，整段弧都在 3:1 以上。
      //   四档色值统一对齐 pct_*，与本页其它「完成度」着色同一套语言。
      return {
        angle: 135,
        colors: dark
          ? [['#F5A98B', 0.0], ['#F09070', 1.0]]
          : [['#C05426', 0.0], ['#9C3712', 1.0]]
      };
    }
    if (band === 2) {
      // 中段：琥珀
      return {
        angle: 135,
        colors: dark
          ? [['#E0D57A', 0.0], ['#CFC25A', 1.0]]
          : [['#967E12', 0.0], ['#75680A', 1.0]]
      };
    }
    if (band === 3) {
      // 正常推进：南医蓝。深色下整体提亮一档，否则在深底上会"陷进去"
      return {
        angle: 135,
        colors: dark
          ? [['#9CC2F0', 0.0], ['#6BA6F0', 1.0]]
          : [['#2F6FDE', 0.0], ['#0A66C2', 1.0]]
      };
    }
    // 达标：深绿
    return {
      angle: 135,
      colors: dark
        ? [['#7BD9AE', 0.0], ['#4FBE84', 1.0]]
        : [['#1F8A58', 0.0], ['#0B6E3B', 1.0]]
    };
  }

  /** 环外的一圈极淡同色光晕（用「更粗的整环」而不是阴影，见文件头说明） */
  private ringGlow(): string {
    const band: number = this.band();
    const dark: boolean = this.isDarkMode;
    if (band === 0) {
      return 'rgba(0,0,0,0)';
    }
    if (band === 1) {
      return dark ? 'rgba(240,144,112,0.20)' : 'rgba(156,55,18,0.13)';
    }
    if (band === 2) {
      return dark ? 'rgba(207,194,90,0.20)' : 'rgba(117,104,10,0.13)';
    }
    if (band === 3) {
      return dark ? 'rgba(91,154,232,0.24)' : 'rgba(0,91,172,0.13)';
    }
    return dark ? 'rgba(79,190,132,0.22)' : 'rgba(11,110,59,0.13)';
  }

  /** 中心文字：调用方给了就用，否则由百分比生成；无数据显示 -- */
  private centerText(): string {
    if (this.caption.length > 0) {
      return this.caption;
    }
    if (this.percent < 0) {
      return '--';
    }
    return `${this.percent.toFixed(1)}%`;
  }

  /** 中心字号随环直径微调：环 80 以下用 15，96 用 17，≥120 用 20（避免大环里字太小） */
  private centerFontSize(): number {
    if (this.ringSize >= 120) {
      return 20;
    }
    if (this.ringSize >= 96) {
      return 17;
    }
    return 15;
  }

  /**
   * 绘制用的百分比：**钳到 0~100**。
   *
   * Progress 的 `value > total` 在部分版本上会画出一整圈再叠一段，视觉上是"环重叠"；
   * 而学分完成度算出来 103% 是真实存在的（学分认定、提前修读），**文字要显示 103%**，
   * 所以只钳绘制值，不钳文案。
   */
  private drawPercent(): number {
    const p: number = this.percent;
    if (p < 0) {
      return 0;
    }
    return p > 100 ? 100 : p;
  }

  /** 底环色：不用 divider 硬色 —— 深色下 divider 偏亮，会把整圈变成一道白箍 */
  private trackColor(): ResourceColor {
    return this.isDarkMode ? 'rgba(255,255,255,0.09)' : 'rgba(0,0,0,0.06)';
  }

  /** 中心文字拆成「数值 + 单位」两段：数值大号，单位小一号并下沉，比整串同号精致得多 */
  private valueText(): string {
    const t: string = this.centerText();
    const i: number = t.lastIndexOf('%');
    return i > 0 ? t.substring(0, i) : t;
  }

  private unitText(): string {
    return this.centerText().lastIndexOf('%') > 0 ? '%' : '';
  }

  /** 光晕粗细随线宽走：小环（52/5）用 +6 会糊成一坨，按比例给 */
  private glowStroke(): number {
    return this.strokeWidth + Math.max(4, this.strokeWidth * 0.9);
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // 光晕层：一整圈更粗、极低透明度的圆环（**不是** shadow —— shadow 会露出方形底边）
      if (this.band() > 0) {
        Progress({ value: 100, total: 100, type: ProgressType.Ring })
          .width(this.ringSize)
          .height(this.ringSize)
          .color(this.ringGlow())
          .style({ strokeWidth: this.glowStroke() })
      }

      Progress({
        value: this.drawPercent(),
        total: 100,
        type: ProgressType.Ring
      })
        .width(this.ringSize)
        .height(this.ringSize)
        .color(this.ringColor())
        // 底环：按深浅色给一层很淡的中性色（见 trackColor 注释）
        .backgroundColor(this.trackColor())
        .style({
          strokeWidth: this.strokeWidth,
          // 数值变化时让弧线自己补间，而不是瞬间跳过去（学分/门数刷新时尤其明显）
          enableSmoothEffect: true
        })

      Column() {
        // 数值 + 单位分两级：数字撑住视觉重心，% 缩到 0.62 倍并下沉半行
        Row() {
          Text(this.valueText())
            .fontSize(this.centerFontSize())
            .fontWeight(this.fwMode === 'follow'
              ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
            .fontColor(this.percent < 0 ? $r('app.color.text_tertiary') : $r('app.color.text_primary'))
            .maxLines(1)
          if (this.unitText().length > 0) {
            Text(this.unitText())
              .fontSize(Math.round(this.centerFontSize() * 0.62))
              .fontWeight(this.fwMode === 'follow'
                ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
              .fontColor($r('app.color.text_secondary'))
              .maxLines(1)
              .margin({ left: 1, bottom: Math.round(this.centerFontSize() * 0.16) })
          }
        }
        .alignItems(VerticalAlign.Bottom)
        .justifyContent(FlexAlign.Center)

        if (this.subLabel.length > 0) {
          Text(this.subLabel)
            .fontSize(10)
            .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 1 })
        }
      }
      .alignItems(HorizontalAlign.Center)
      // 环内可用宽度：直径 - 两倍线宽 - 余量。长文本靠 Ellipsis 兜底，不撑破环
      .constraintSize({ maxWidth: this.ringSize - this.strokeWidth * 2 - 8 })
    }
    .width(this.ringSize)
    .height(this.ringSize)
  }
}
