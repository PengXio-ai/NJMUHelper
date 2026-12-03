/**
 * 考试安排（二级页）：学年/学期选择 + 考试列表 + 点开查看详情 + 导入日历
 *
 * 卡片外观接入（照首页 HomeView / 关于页 AboutPage 的写法推广）：
 *  - 页面级卡片（顶部提示卡 / 考试卡）统一用 `MaterialCard` 承载（材质层在卡片内部、位于内容之下），
 *    材质生效时卡片自身的底色/磨砂/亮边/阴影一并让出，每张卡只有一层视觉；
 *    关闭光感回落为原来的纯色/毛玻璃卡片；
 *  - 原卡片上的 `.padding(...)` / `.borderRadius(...)` / `.margin(...)` / `.opacity(...)` / `.onClick(...)`
 *    一律改走 `cardPadding` / `cardRadius` / `cardMargin` / `cardOpacity` / `cardOnClick`
 *    （尾随闭包初始化的自定义组件之后不能再链式加属性）；
 *  - 弹窗内容套 `MaterialSheetPanel`，`bindSheet` 显式 `backgroundColor: Color.Transparent` +
 *    `blurStyle: sheetBlurStyle()`；弹窗**内部**的列表行保持原 Row 写法（面板本身已是材质，
 *    再包 MaterialCard 会在同一区域叠第二层材质）。
 */
import { componentSnapshot } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { SheetUtil } from '../common/SheetUtil';
import { common, Want, wantConstant } from '@kit.AbilityKit';
import { JwApi } from '../api/JwApi';
import { AppState } from '../common/AppState';
import { CalendarUtil } from '../common/CalendarUtil';
import { CalendarExport } from '../common/CalendarExport';
import { Const } from '../common/Constants';
import { DataStore } from '../common/DataStore';
import { NetState } from '../common/NetState';
import { FormRefresh } from '../form/FormRefresh';
import { FormStore } from '../form/FormStore';
import { LogStore } from '../common/LogStore';
import { DateUtil } from '../common/DateUtil';
import { Theme } from '../common/ThemeUtil';
import { AppearanceStore } from '../common/AppearanceStore';
import { GlassMaterial } from '../common/GlassMaterial';
import { WallpaperTone } from '../common/WallpaperTone';
import { Immersive } from './common/Immersive';
import { ExamItem, TermInfo } from '../model/Models';
import { EmptyTip, LoadingTip, TagChip } from './common/UiKit';
import { OfflineBar } from './common/OfflineBar';
import { BackButton } from './common/BackButton';
import { WallpaperFill } from './common/WallpaperFill';
// 沉浸光感：页面级卡片统一走 MaterialCard（材质承载层在卡片内容之下，材质生效时卡片底色/磨砂/亮边/阴影
// 一并让出，每张卡只剩一层视觉），胶囊小按钮走 MaterialButton，半模态弹窗内容走 MaterialSheetPanel
import { MaterialCard, MaterialSheetPanel } from './common/MaterialCard';
import { MaterialButton } from './common/MaterialButton';
import { ImmersiveShift } from './common/ImmersiveShift';
import { sheetBlurStyle } from '../common/SystemMaterial';
import { ImageExport, ExportResult } from '../common/ScoreImageExport';
import { T } from '../common/I18n';
import { DeviceForm } from '../common/DeviceForm';
import { NavImmersive } from '../common/NavImmersive';
import { ExamOverlay, ExamPatch } from '../common/ExamOverlay';
import { ExamEditSheet } from './ExamEditSheet';
import { ExportStudio } from './common/ExportStudio';
import { ExportStyle } from '../common/ExportStyle';
import { ExportCheckRow } from './common/ExportSheetKit';
import { Notify } from '../common/Notify';

/**
 * 导出元素位掩码（工坊参数面板逐位勾选）
 * 用户勾掉哪一项，导出图里对应那一行/那一块就整块不渲染 —— 不是隐藏成空行。
 */
const EX_STATS: number = 1 << 0;
const EX_PROFILE: number = 1 << 1;
const EX_DATE_BADGE: number = 1 << 2;
const EX_COUNTDOWN: number = 1 << 3;
const EX_TYPE: number = 1 << 4;
const EX_SEAT: number = 1 << 5;
const EX_TEACHER: number = 1 << 6;
const EX_FOOTER: number = 1 << 7;
/** 默认全开（= 老版本的观感） */
const EX_ALL: number = 0xFF;
/** 导出元素选择的持久化键 */
const KEY_EXPORT_BITS: string = 'exam_export_bits';

/** 考试提醒时长选择弹窗（自定义，支持多档） */
@CustomDialog
struct ExamReminderDialog {
  /** 界面语言版本号：切换语言后重建，避免对话框文案滞后 */
  @StorageProp('langRev') langRev: number = 0;
  controller?: CustomDialogController;
  /** 当前选中（分钟字符串，'0' = 不提醒） */
  @State picked: string = '1440';
  /** 确认回调 */
  onConfirm: (minutes: string) => void = () => {
  };

  private readonly options: string[] = ['0', '30', '60', '1440', '2880'];
  private readonly labels: string[] = [T('不提醒'), T('提前 30 分钟'), T('提前1小时'), T('提前1天'), T('提前2天')];

  aboutToAppear(): void {
    // 默认选中上次使用的提醒时长
    const last: string = DataStore.get('exam_reminder_min');
    if (last.length > 0) {
      this.picked = last;
    }
  }

  build() {
    Column() {
      Text(T('设置考试提醒'))
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .width('100%')

      Text(T('提醒会写入系统日历，按所选时间提前通知'))
        .fontSize(11)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: 4 })

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.options, (v: string, idx: number) => {
          Text(this.labels[idx])
            .fontSize(13)
            .fontColor(this.picked === v ? '#FFFFFF' : $r('app.color.text_secondary'))
            .padding({ left: 14, right: 14, top: 7, bottom: 7 })
            .backgroundColor(this.picked === v ? $r('app.color.brand') : $r('app.color.bg_chip'))
            .borderRadius(16)
            .margin({ right: 8, bottom: 8 })
            .onClick(() => {
              this.picked = v;
            })
        }, (v: string) => v)
      }
      .width('100%')
      .margin({ top: 14 })

      Row({ space: 10 }) {
        Text(T('取消'))
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .height(38)
          .textAlign(TextAlign.Center)
          .backgroundColor($r('app.color.bg_chip'))
          .borderRadius(19)
          .onClick(() => {
            this.controller?.close();
          })
        Text(T('确定'))
          .fontSize(14)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
          .height(38)
          .textAlign(TextAlign.Center)
          .backgroundColor($r('app.color.brand'))
          .borderRadius(19)
          .onClick(() => {
            this.onConfirm(this.picked);
            this.controller?.close();
          })
      }
      .width('100%')
      .margin({ top: 18 })
    }
    .width('86%')
    .padding(20)
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius(18)
  }
}

/**
 * 导出元素位 → 展示文案（页面的工坊参数面板用）。
 *
 * 常量 `EX_*` 与 `ExamExportDialog` 原本是"一个弹窗自带一套文案"，工坊接过来后
 * 弹窗整个删掉了，文案挪到模块级：参数面板只关心"哪一位、叫什么、影响图里哪块"。
 */
function exportBitLabel(bit: number): string {
  if (bit === EX_PROFILE) {
    return T('个人信息');
  }
  if (bit === EX_DATE_BADGE) {
    return T('导出日期');
  }
  if (bit === EX_STATS) {
    return T('统计概览');
  }
  if (bit === EX_COUNTDOWN) {
    return T('每场倒计时');
  }
  if (bit === EX_TYPE) {
    return T('考试性质');
  }
  if (bit === EX_SEAT) {
    return T('座位号');
  }
  if (bit === EX_TEACHER) {
    return T('任课教师');
  }
  return T('页脚署名');
}

function exportBitDesc(bit: number): string {
  if (bit === EX_PROFILE) {
    return T('姓名 · 班级 · 专业');
  }
  if (bit === EX_DATE_BADGE) {
    return T('标题右侧的日期徽章');
  }
  if (bit === EX_STATS) {
    return T('总场次 / 最近一场 / 待考');
  }
  if (bit === EX_COUNTDOWN) {
    return T('「N 天后」与「已结束」');
  }
  if (bit === EX_TYPE) {
    return T('正考 / 补考 / 缓考');
  }
  if (bit === EX_SEAT) {
    return T('每场的座位号');
  }
  if (bit === EX_TEACHER) {
    return T('单场图里的教师行');
  }
  return T('南依助手 · 生成时间');
}

@Component
export struct ExamPage {
  /** 窗口档位：超宽窗口下内容列收窄居中 */
  @StorageProp('uiSizeClass') uiSizeClass: string = '';
  /** 界面语言版本号：切换语言后自增，订阅它即可重建本组件 */
  @StorageProp('langRev') langRev: number = 0;
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  /** 灰字广播订阅：颜色表达式需传 this.grayTick 才登记响应式依赖（否则改色不实时刷新） */
  @StorageProp('grayTick') grayTick: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  /** 壁纸亮度（顶栏文字自适应用） */
  @StorageProp('wallpaperTone') wallpaperTone: number = -1;
  /** 全局字重响应式订阅：表达式读 this.fwMode 才登记依赖，fwValue 声明即订阅（custom 调值触发重渲染） */
  @StorageProp('fontWeightMode') fwMode: string = 'follow';
  @StorageProp('fontWeightValue') fwValue: number = 400;
  @StorageProp('themeColor') themeColor: string = 'green';
  @StorageProp('barStyle') barStyle: string = 'new';
  @StorageProp('immersiveEffect') immersiveEffect: boolean = false;
  /** 响应式依赖：玻璃/灰字设置变化时即时刷新本页（取值经 GlassMaterial 静态方法读取） */
  @StorageProp('glassStrength') glassStrength: number = 70;
  @StorageProp('cardMaterial') cardMaterial: boolean = false;
  /** 卡片沾色底色（广播键）：沾色开关变化时由 AppearanceStore.broadcastDerived() 重写 */
  @StorageProp('cardTintBg') tintBg: string = '';
  @StorageProp('grayTextMode') grayTextMode: string = 'default';
  @StorageProp('grayTextColor') grayTextColor: string = '';
  @StorageProp('subtitleColor') subtitleColor: string = '';
  @State terms: TermInfo[] = [];
  @State selectedTermIndex: number = 0;
  @State exams: ExamItem[] = [];
  @State loading: boolean = true;
  /**
   * 网络状态（AppStorage 由 EntryAbility 维护，见 common/NetState.ets）。
   * 两个用途：① 无网时在页面顶部给出「显示的是本机缓存 + 数据年龄」；
   * ② `@Watch` 在网络恢复时重跑一次 `load()`——课表/考试/成绩这类页面由 refreshAll 统一刷新，
   *    但页面 state 不会自动跟着变（只有学业页订阅了 dataRefreshTick），重跑一次才真正上屏。
   */
  @StorageProp('netOnline') @Watch('onNetBack') netOnline: boolean = true;
  /** 后台刷新完成信号：只重读缓存（本页常驻，不订阅就永远停在进页面那一刻的考试列表） */
  @StorageProp('dataRefreshTick') @Watch('onRefreshTick') refreshTick: number = 0;
  @State showTermSheet: boolean = false;
  @State showDetail: boolean = false;
  /**
   * 防窥遮罩**盖不住 bindSheet**（SDK 原文：OverlayManager 在页面之上，但在 Dialog /
   * Popup / Menu / BindSheet / BindContentCover / Toast 之下），所以遮罩出现时若弹层还开着，
   * 旁人看到的就是那张没打码的弹层。这里在进入窥屏隐藏态的瞬间把弹层收掉。
   */
  @StorageProp('peepHidden') @Watch('onPeepHidden') peepHidden: boolean = false;

  private onPeepHidden(): void {
    if (!this.peepHidden) {
      return;
    }
    this.showDetail = false;
    this.showTermSheet = false;
    this.showEdit = false;
  }

  @State selectedExam: ExamItem | null = null;
  /** 桌面卡片挑考试弹窗 */
  @State showPickExam: boolean = false;
  /** 当前用作桌面卡片倒计时的考试 id（空=用最近一场） */
  @State pickedExamId: string = '';
  @State refreshing: boolean = false;
  /** 正在生成导出图片 */
  /** 导出工坊：是否展开 */
  @State showExportStudio: boolean = false;
  /**
   * 导出目标：null = 整份清单；非空 = 只导这一场（长按单卡进入）。
   * 工坊只有一个 `card` 插槽，靠它决定渲染哪张卡。
   */
  @State exportOne: ExamItem | null = null;
  /** 导出参数版本号：改一个勾选就 +1，工坊据此重画预览 */
  /** 导出图外观（工坊里拨的，见 common/ExportStyle）：卡内直接读，值变即重画 */
  @StorageProp('exportStyleSign') exportSignRaw: string = '1';
  @StorageProp('exportStyleRound') exportRoundRaw: string = '1';
  @StorageProp('exportStylePad') exportPadRaw: string = ExportStyle.PAD_NORMAL;
  /** 导出图主题色：只作用于导出卡头部，不动 App 内样式 */
  @StorageProp('exportStyleTint') exportTintRaw: string = ExportStyle.TINT_BLUE;
  /** 署名 / 圆角：卡内 @Builder 里要用布尔，直接在这里派生（字符串到布尔只算一次） */
  private get exportSignOn(): boolean {
    return ExportStyle.live(ExportStyle.KEY_SIGN, this.exportSignRaw) !== '0';
  }
  private get exportRoundOn(): boolean {
    return ExportStyle.live(ExportStyle.KEY_ROUND, this.exportRoundRaw) !== '0';
  }
  private get exportPadMode(): string {
    return ExportStyle.padMode(ExportStyle.live(ExportStyle.KEY_PAD, this.exportPadRaw));
  }
  /** 留白/圆角的算法只在 ExportStyle 里有一份（纯函数）；这里只负责把本页订阅到的值传进去 */
  private exportPadH(base: number): number {
    return ExportStyle.padHOf(this.exportPadMode, base);
  }

  // ── 导出图主题色 ────────────────────────────────────────────────
  //
  // 一律"现算"而不是存 @State：三个派生的浅色文字都是纯函数的结果，
  // 存成字段就要在 @Watch 里手动维护 5 个同步点，漏一个就是"换了色、文字还是旧色"。
  // 计算量是 3 次 hex 解析，相对一次离屏快照可以忽略。
  private exportTint(): string {
    return ExportStyle.tintOf(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }

  /** 头部渐变三段色标（0 / 0.55 / 1） */
  private exportTintStops(): [ResourceColor, number][] {
    const s: string[] = ExportStyle.tintStops(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
    return [[s[0], 0.0], [s[1], 0.55], [s[2], 1.0]];
  }

  /** 单场/整份卡的第二档渐变（0.6 处略浅，视觉上与整份卡区分开） */
  private exportTintStopsSoft(): [ResourceColor, number][] {
    const s: string[] = ExportStyle.tintStops(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
    return [[s[0], 0.0], [s[1], 0.6], [s[2], 1.0]];
  }

  /** 卡片纯色底（不画渐变的卡用） */
  private exportTintBase(): string {
    return ExportStyle.tintBase(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }

  /** 头部浅色文字（副标题/日期/统计说明） */
  private exportTintSoft(): string {
    return ExportStyle.onTintSoft(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }

  /** 头部更淡的文字（9~10vp 脚注） */
  private exportTintFaint(): string {
    return ExportStyle.onTintFaint(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }

  /** 头部强调色（进度条/数值高亮） */
  private exportTintAccent(): string {
    return ExportStyle.onTintAccent(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }

  /** 头部渐变上的分隔线 */
  private exportTintLine(): string {
    return ExportStyle.onTintLine();
  }

  /** 浅底（白卡/浅色胶囊）上的强调色 —— 卡片主体用，不是头部 */
  private exportTintOnLight(): string {
    return ExportStyle.onTintOnLight(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }

  /** 浅色胶囊/徽章底（跟着主题走，避免绛红卡上冒出一块浅蓝） */
  private exportTintWash(): string {
    return ExportStyle.onTintWash(ExportStyle.live(ExportStyle.KEY_TINT, this.exportTintRaw));
  }
  private exportRadius(v: number): number {
    return ExportStyle.radiusOf(this.exportRoundOn, v);
  }
  @State exportRev: number = 0;
  /** 正在写入日历 */
  @State addingCalendar: boolean = false;
  /** 编辑 / 新建面板是否可见 */
  @State showEdit: boolean = false;
  /** 编辑目标（null = 新建） */
  @State editTarget: ExamItem | null = null;
  /** 新建时预填的日期（点空态「添加」时给今天） */
  @State editInitDate: string = '';
  /** 导出元素位掩码（决定导出图里出现哪些块） */
  @State exportBits: number = EX_ALL;
  /** 被用户隐藏掉的教务考试数量（列表底部「恢复」入口据此显隐） */
  @State hiddenCount: number = 0;
  /** 详情弹窗进入「再点一次确认删除」状态（2.5s 后自动收回） */
  @State deleteArmed: boolean = false;
  /** 待写入日历的考试（null = 全部） */
  private calendarTarget: ExamItem | null = null;
  /**
   * 距今天数缓存。
   * 每张考试卡在 build 里要读 6~8 次 daysLeft()，原来每次都要 new Date() + DateUtil.parse
   * （字符串解析 + 时区换算），20 场考试就是 160 次/帧 —— 滑动明显掉帧。
   * 天数在一次页面停留内是常量，按 id 缓存即可；数据一变就 invalidateDays() 清掉。
   */
  private daysCache: Map<string, number> = new Map<string, number>();
  /** 被用户改过的教务考试 id（build 里只查这个 Set） */
  private editedIds: Set<string> = new Set<string>();
  /** 删除确认的自动收回定时器 */
  private disarmTimer: number = -1;
  /** 「详情 → 编辑」的转场定时器（先让详情面板关完再开编辑面板） */
  private editTimer: number = -1;
  /** 提醒选择弹窗控制器 */
  private reminderDialog: CustomDialogController = new CustomDialogController({
    builder: ExamReminderDialog({
      onConfirm: (minutes: string) => {
        this.applyCalendarReminder(minutes);
      }
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    customStyle: true
  });
  /** 进入方式：是否由桌面卡片点过来 */
  private enterFromCard: boolean = false;

  /** 页面出现：加载考试数据 */
  aboutToAppear(): void {
    // 灰字高级调整：本页成为活动页（每页单独灰字色生效）
    GlassMaterial.setPageActive('exam');
    this.pickedExamId = DataStore.getPickedExamId();
    // 导出元素选择：上次勾选的组合直接复用（没存过或已损坏则全开）
    const rawBits: number = Number.parseInt(DataStore.get(KEY_EXPORT_BITS), 10);
    this.exportBits = isNaN(rawBits) || rawBits < 0 ? EX_ALL : (rawBits & EX_ALL);
    // 桌面卡片跳转 → 进入 picker 模式，加载完后自动弹
    this.enterFromCard = AppState.openPageRequest === 'exam-pick';
    if (this.enterFromCard) {
      // 清空意图避免下次进入时反复触发
      AppState.openPageRequest = '';
    }
    this.load();
  }

  /** 页面消失：恢复活动页上下文为当前 Tab 页（避免回落后 Tab 的单独灰字色失效） */
  aboutToDisappear(): void {
    GlassMaterial.restoreTabPage();
    // 定时器必须收：页面被 pop 掉后回调还在跑会去改已销毁组件的 @State
    if (this.disarmTimer >= 0) {
      clearTimeout(this.disarmTimer);
      this.disarmTimer = -1;
    }
    if (this.editTimer >= 0) {
      clearTimeout(this.editTimer);
      this.editTimer = -1;
    }
  }

  /** 加载完成回调（用于桌面卡片模式自动弹 picker） */
  private afterLoaded(): void {
    this.loading = false;
    this.invalidateDays();
    this.hiddenCount = ExamOverlay.hiddenCount(this.currentTermId());
    if (this.enterFromCard) {
      this.enterFromCard = false;
      // 始终弹出选考试弹窗，让用户主动确认
      this.showPickExam = true;
    }
  }

  /** 选中要倒计时的考试 */
  private pickExamForCard(item: ExamItem | null): void {
    const id: string = item === null ? '' : item.id;
    DataStore.setPickedExamId(id);
    this.pickedExamId = id;
    // 刚选的那场会被 FormDataBuilder 排到待考列表最前，把卡片翻页位置归零才指向它；
    // 不归零的话卡片会停在「上次翻到第几场」，用户选完看不到变化。
    try {
      FormStore.resetViewOfName(getContext(this) as common.Context, FormStore.NAME_EXAM);
    } catch (e) {
      LogStore.log('考试', '卡片翻页', '归零失败', LogStore.errorOf(e as Object));
    }
    // 桌面「考试倒计时」卡片立刻换成刚选的这场。
    // force=true：这是用户的显式操作，不能落进 1.5s 节流窗口被吃掉 ——
    // 进页面时的数据刷新几乎必然刚推过一次，不强制的话「换了一场考试，卡片还是旧的」。
    FormRefresh.refreshAll('pick-exam', true).catch(() => {
    });
    if (item !== null) {
      this.getUIContext().getPromptAction().showToast({ message: `已设置《${item.courseName}》为桌面卡片倒计时` });
    } else {
      this.getUIContext().getPromptAction().showToast({ message: T('已恢复为最近一场考试自动倒计时') });
    }
  }

  /** 根据 pickedExamId 查找课程名称（展示用） */
  private pickedExamName(): string {
    for (const ex of this.exams) {
      if (ex.id === this.pickedExamId) {
        return ex.courseName;
      }
    }
    return this.pickedExamId;
  }

  /** 当前选中的学期 id（未选时回退全局当前学期） */
  private currentTermId(): string {
    if (this.selectedTermIndex >= 0 && this.selectedTermIndex < this.terms.length) {
      return this.terms[this.selectedTermIndex].id;
    }
    return AppState.term.id;
  }

  /**
   * 导出考试安排为图片（与学业情况页同一套框架：离屏渲染 → 系统相册确认框）。
   *
   * 用 ImageExport.exportBuilder 而不是组件快照：考试多时列表会超出屏幕高度，
   * 直接快照会被截断；离屏 Builder 按内容完整渲染，导出的是整份清单。
   */
  /**
   * 一键把考试写入系统日历（提前 1 天 + 提前 1 小时各提醒一次）。
   * 与课程表导出共用 CalendarExport 的权限申请逻辑。
   */
  private async addExamsToCalendar(onlyItem: ExamItem | null = null): Promise<void> {
    if (this.addingCalendar) {
      return;
    }
    const list: ExamItem[] = onlyItem !== null ? [onlyItem] : this.exams;
    if (list.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: T('暂无考试可添加') });
      return;
    }
    // 先让用户选提醒方式（记住上次选择作为默认）
    this.calendarTarget = onlyItem;
    this.reminderDialog.open();
  }

  /** 提醒时长文案 */
  private reminderLabel(minutes: string): string {
    if (minutes === '30') {
      return T('提前 30 分钟');
    }
    if (minutes === '60') {
      return T('提前 1 小时');
    }
    if (minutes === '1440') {
      return T('提前 1 天');
    }
    if (minutes === '2880') {
      return T('提前 2 天');
    }
    return '不';
  }

  /** 用户选好提醒时长后真正写入日历 */
  private async applyCalendarReminder(minutes: string): Promise<void> {
    DataStore.put('exam_reminder_min', minutes);
    const n: number = Number.parseInt(minutes, 10);
    const reminder: number[] = isNaN(n) || n <= 0 ? [] : [n];
    const list: ExamItem[] = this.calendarTarget !== null ? [this.calendarTarget] : this.exams;
    this.addingCalendar = true;
    this.getUIContext().getPromptAction().showToast({ message: T('正在写入系统日历…') });
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const count: number = await CalendarExport.exportExams(ctx, list, reminder);
      const tip: string = reminder.length === 0
        ? `已添加 ${count} 场考试到日历（不提醒）`
        : `已添加 ${count} 场考试到日历（${this.reminderLabel(minutes)}提醒）`;
      this.getUIContext().getPromptAction().showToast({ message: tip, duration: 2600 });
    } catch (e) {
      LogStore.log('考试', '加入日历', '失败', LogStore.errorOf(e as Object));
      this.getUIContext().getPromptAction().showToast({ message: T('添加失败，请确认已授予日历权限') });
    } finally {
      this.addingCalendar = false;
    }
  }

  /** 打开工坊：整份清单 */
  private openExportAll(): void {
    if (this.exams.length === 0) {
      Notify.warn(this.getUIContext(), T('暂无考试安排可导出'));
      return;
    }
    this.exportOne = null;
    this.showExportStudio = true;
  }

  /** 打开工坊：只看这一场（长按单卡） */
  private openExportOne(item: ExamItem): void {
    this.exportOne = item;
    this.showExportStudio = true;
  }

  /** 导出文件名前缀 */
  private exportFilePrefix(): string {
    if (this.exportOne !== null) {
      return `考试_${this.exportOne.courseName}`;
    }
    const now: Date = new Date();
    const dateStr: string = `${now.getFullYear()}${String(now.getMonth() + 1).padStart(2, '0')}`
      + `${String(now.getDate()).padStart(2, '0')}`;
    return `考试安排_${dateStr}`;
  }

  /** 工坊渲染目标：整份清单 / 单场（工坊只有一个 card 插槽） */
  @Builder
  exportCard() {
    if (this.exportOne === null) {
      this.examExportCard()
    } else {
      this.examExportSingleCard(this.exportOne)
    }
  }

  /** 工坊底部提示：勾了几项 + 这一张是整份还是单场 */
  private exportHint(): string {
    let on: number = 0;
    for (let i = 0; i < this.exportItemsOrder.length; i++) {
      if ((this.exportBits & this.exportItemsOrder[i]) !== 0) {
        on++;
      }
    }
    const total: number = this.exportItemsOrder.length;
    if (on === 0) {
      return T('一项都没勾选，图片里只会剩下标题');
    }
    return this.exportOne === null
      ? T('已选 {0} / {1} 项 · 改完即时更新预览', on, total)
      : T('单场图同样按右侧勾选渲染 · 已选 {0} / {1} 项', on, total);
  }

  /** 参数位顺序 = 导出图从上到下的元素顺序 */
  private readonly exportItemsOrder: number[] =
    [EX_PROFILE, EX_DATE_BADGE, EX_STATS, EX_COUNTDOWN, EX_TYPE, EX_SEAT, EX_TEACHER, EX_FOOTER];

  /** 勾/取消某个元素位：落盘 + 通知工坊重画 */
  private toggleExportBit(bit: number): void {
    const on: boolean = (this.exportBits & bit) === 0;
    const next: number = on ? (this.exportBits | bit) : (this.exportBits & ~bit);
    this.exportBits = next & EX_ALL;
    DataStore.put(KEY_EXPORT_BITS, `${this.exportBits}`);
    this.exportRev++;
  }

  /** 工坊参数面板：逐个导出元素开关 */
  @Builder
  exportParams() {
    Column() {
      Row() {
        Text(T('图片里包含哪些内容'))
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.exportBits === EX_ALL ? T('清空') : T('全选'))
          .fontSize(12)
          .fontColor($r('app.color.brand'))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .border({ width: 1, color: $r('app.color.brand') })
          .borderRadius(12)
          .margin({ left: 10 })
          .maxLines(1)
          .onClick(() => {
            this.exportBits = this.exportBits === EX_ALL ? 0 : EX_ALL;
            DataStore.put(KEY_EXPORT_BITS, `${this.exportBits}`);
            this.exportRev++;
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 4, right: 4, top: 2, bottom: 6 })

      ForEach(this.exportItemsOrder, (bit: number) => {
        ExportCheckRow({
          title: exportBitLabel(bit),
          desc: exportBitDesc(bit),
          checked: (this.exportBits & bit) !== 0,
          divider: true,
          onToggle: (): void => {
            this.toggleExportBit(bit);
          }
        })
        // key 带勾选态：checked 写在生成器里，key 不变则节点复用、勾选永远显示旧的
      }, (bit: number) => `ex_${bit}_${(this.exportBits & bit) !== 0 ? 'y' : 'n'}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 4, right: 4 })
  }

  /** 导出卡顶部日期 */
  private exportDateLabel(): string {
    const d: Date = new Date();
    return `${d.getFullYear()}/${d.getMonth() + 1}/${d.getDate()}`;
  }

  /** 导出卡：待考场次 */
  private upcomingCount(): number {
    let n: number = 0;
    for (const e of this.exams) {
      if (this.daysLeft(e) >= 0) {
        n++;
      }
    }
    return n;
  }

  /** 导出卡：最近一场剩余天数（无则 -1） */
  private nearestDays(): number {
    let best: number = -1;
    for (const e of this.exams) {
      const d: number = this.daysLeft(e);
      if (d >= 0 && (best < 0 || d < best)) {
        best = d;
      }
    }
    return best;
  }

  /** 离屏导出卡：整份考试清单（深蓝渐变头 + 白色主体） */
  @Builder
  examExportCard() {
    Column() {
      Column() {
        Row() {
          Column() {
            Text(T('考试安排'))
              .fontSize(21)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
            Text(this.currentTermLabel())
              .fontSize(11)
              .fontColor(this.exportTintSoft())
              .margin({ top: 3 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          if ((this.exportBits & EX_DATE_BADGE) !== 0) {
            Text(this.exportDateLabel())
              .fontSize(10)
              .fontColor(this.exportTintSoft())
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .backgroundColor('rgba(255,255,255,0.16)')
              .borderRadius(9)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)

        if ((this.exportBits & EX_PROFILE) !== 0 && AppState.profile !== null) {
          Text(`${AppState.profile.name} · ${AppState.profile.className} · ${AppState.profile.major}`)
            .fontSize(11)
            .fontColor(this.exportTintSoft())
            .margin({ top: 8 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }

        if ((this.exportBits & EX_STATS) !== 0) {
          Row() {
            this.exportStat(`${this.exams.length}`, '总场次')
            Column().width(1).height(22).backgroundColor('rgba(255,255,255,0.18)')
            this.exportStat(this.nearestDays() >= 0 ? `${this.nearestDays()}` : '--', '最近一场(天)')
            Column().width(1).height(22).backgroundColor('rgba(255,255,255,0.18)')
            this.exportStat(`${this.upcomingCount()}`, '待考')
          }
          .width('100%')
          .margin({ top: 14 })
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 20, bottom: 18 })
      .linearGradient({ angle: 135, colors: this.exportTintStops() })

      Column() {
        ForEach(this.exams, (item: ExamItem) => {
          this.examExportRow(item)
        }, (item: ExamItem) => `${item.id}_${item.date}_${item.timeRange}_${item.location}_${item.examType}`)

        if ((this.exportBits & EX_FOOTER) !== 0) {
          Row() {
            // 署名受两个开关共同控制：勾选「页脚」+ 外观里「底部署名」都开才显示
            if (this.exportSignOn) {
              Text(T('南依助手'))
                .fontSize(9)
                .fontColor('#9AA6B4')
            }
            Blank()
            Text(`共 ${this.exams.length} 场 · ${this.exportDateLabel()}`)
              .fontSize(9)
              .fontColor('#9AA6B4')
          }
          .width('100%')
          .margin({ top: 14, bottom: 2 })
        }
      }
      .width('100%')
      .padding({
        left: this.exportPadH(16), right: this.exportPadH(16), top: 12, bottom: 14
      })
      .backgroundColor('#FFFFFF')
    }
    .width(360)
    .borderRadius(this.exportRadius(16))
    .clip(true)
  }

  /** 导出卡统计格 */
  @Builder
  exportStat(value: string, label: string) {
    Column() {
      Text(value)
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
      Text(label)
        .fontSize(9)
        .fontColor(this.exportTintSoft())
        .margin({ top: 2 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  /** 导出卡一行考试：日期徽章 + 课程 + 时间地点 + 状态 */
  @Builder
  examExportRow(item: ExamItem) {
    Row() {
      Column() {
        Text(`${DateUtil.parse(item.date).getMonth() + 1}月`)
          .fontSize(8)
          .fontColor(this.daysLeft(item) >= 0 ? this.exportTintOnLight() : '#9AA6B4')
        Text(`${DateUtil.parse(item.date).getDate()}`)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.daysLeft(item) >= 0 ? this.exportTintBase() : '#9AA6B4')
      }
      .width(38)
      .padding({ top: 4, bottom: 4 })
      .backgroundColor(this.daysLeft(item) >= 0 ? this.exportTintWash() : '#F2F4F7')
      .borderRadius(8)
      .alignItems(HorizontalAlign.Center)

      Column() {
        Row() {
          Text(item.courseName)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.daysLeft(item) >= 0 ? '#101820' : '#7A8A9E')
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if ((this.exportBits & EX_COUNTDOWN) !== 0) {
            Text(this.daysLeft(item) >= 0 ? `${this.daysLeft(item)} 天后` : '已结束')
              .fontSize(9)
              .fontColor(this.daysLeft(item) >= 0 ? '#E07B00' : '#9AA6B4')
          }
        }
        .width('100%')

        Text(item.location.length > 0 ? `${item.timeRange} · ${item.location}` : item.timeRange)
          .fontSize(9)
          .fontColor('#6B7684')
          .width('100%')
          .margin({ top: 2 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        if ((this.exportBits & (EX_TYPE | EX_SEAT)) !== 0) {
          Row({ space: 6 }) {
            if ((this.exportBits & EX_TYPE) !== 0) {
              Text(item.examType)
                .fontSize(8)
                .fontColor(this.exportTintOnLight())
                .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                .backgroundColor(this.exportTintWash())
                .borderRadius(4)
                // 与右侧「座位」同排：考试类型全称（如「全国大学英语四级考试（CET4）」）
                // 在窄屏会把座位顶出去，Row 子节点 flexShrink 默认 0，必须自己限宽
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: '62%' })
            }
            if ((this.exportBits & EX_SEAT) !== 0 && item.seat.length > 0) {
              Text(`座位 ${item.seat}`)
                .fontSize(8)
                .fontColor('#9AA6B4')
            }
          }
          .width('100%')
          .margin({ top: 3 })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 10 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ top: 9, bottom: 9 })
    .border({ width: { bottom: 1 }, color: '#EFF2F6' })
  }

  /** 离屏导出卡：单场考试（长按卡片时用） */
  @Builder
  examExportSingleCard(item: ExamItem) {
    Column() {
      Column() {
        Text(T('考试安排'))
          .fontSize(11)
          .fontColor(this.exportTintSoft())
          .width('100%')
        Text(item.courseName)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .width('100%')
          .margin({ top: 6 })
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row() {
          Text(this.daysLeft(item) >= 0 ? `还有 ${this.daysLeft(item)} 天` : '已结束')
            .fontSize(10)
            .fontColor('#FFFFFF')
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .backgroundColor(this.daysLeft(item) >= 0 ? 'rgba(255,197,107,0.28)' : 'rgba(255,255,255,0.16)')
            .borderRadius(8)
          Blank()
          if ((this.exportBits & EX_TYPE) !== 0) {
            Text(item.examType)
              .fontSize(10)
              .fontColor(this.exportTintSoft())
              // 导出卡片的单行：左侧是「还有 N 天」胶囊，中间 Blank 推开，
              // 类型全称过长会从左边界溢出卡片，故限宽 + 省略
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: '58%' })
          }
        }
        .width('100%')
        .margin({ top: 10 })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 18, bottom: 16 })
      .linearGradient({ angle: 135, colors: this.exportTintStopsSoft() })

      Column() {
        this.exportDetailRow('日期', `${item.date}（${Const.WEEK_LABELS[DateUtil.weekdayOf(DateUtil.parse(item.date)) - 1]}）`)
        this.exportDetailRow(T('时间'), item.timeRange)
        // 空字段整行不渲染：用户补录时只填了课程名＋日期，导出图上不该出现「考场 ：」这种空标签
        if (item.location.length > 0) {
          this.exportDetailRow(T('考场'), item.location)
        }
        if ((this.exportBits & EX_SEAT) !== 0 && item.seat.length > 0) {
          this.exportDetailRow(T('座位'), item.seat)
        }
        if ((this.exportBits & EX_TEACHER) !== 0 && item.teacher.length > 0) {
          this.exportDetailRow(T('教师'), item.teacher)
        }
        if ((this.exportBits & EX_FOOTER) !== 0) {
          Row() {
            Text(T('南依助手'))
              .fontSize(9)
              .fontColor('#9AA6B4')
            if ((this.exportBits & EX_DATE_BADGE) !== 0) {
              Blank()
              Text(this.exportDateLabel())
                .fontSize(9)
                .fontColor('#9AA6B4')
            }
          }
          .width('100%')
          .margin({ top: 12 })
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 14, bottom: 16 })
      .backgroundColor('#FFFFFF')
    }
    .width(320)
    .borderRadius(16)
    .clip(true)
  }

  /** 单场导出卡的明细行 */
  @Builder
  exportDetailRow(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(10)
        .fontColor('#7A8A9E')
        .width(42)
      Text(value)
        .fontSize(12)
        .fontColor('#101820')
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .border({ width: { bottom: 1 }, color: '#F2F4F7' })
  }

  /** 后台刷新完成：把磁盘上的新考试读进来，不发请求 */
  private onRefreshTick(): void {
    const cached: ExamItem[] = JwApi.loadCachedExams(this.currentTermId());
    if (cached.length > 0) {
      this.invalidateDays();
      this.setExams(cached);
      this.loading = false;
    }
  }

  /**
   * 网络恢复：重跑一次 load()。
   *
   * 只调 load()（不是强制 fetch）：load 内部先读缓存再按 `examsFresh` 决定要不要发请求，
   * 所以「refreshAll 已经把新数据写好」时这里只是把磁盘上的新值读到 state 里，
   * 不会产生第二次网络请求。
   */
  private onNetBack(): void {
    if (!this.netOnline) {
      return;
    }
    this.load();
  }

  private async load(): Promise<void> {
    // ★ 缓存先行：本地有考试就直接上屏，**不再先盖一层骨架屏**。
    //   `loading` 的语义只能是「没有任何东西可显示」，它同时是骨架屏的唯一开关；
    //   改前无条件 `= true` 且放在 `await getTerms()` 之前，等于把磁盘上现成的考试
    //   再盖一层 LoadingTip 去等一次本地计算 —— 用户看到的就是"进页面先空一下"。
    const cached: ExamItem[] = JwApi.loadCachedExams(this.currentTermId());
    if (cached.length > 0) {
      this.invalidateDays();
      this.setExams(cached);
      this.loading = false;
    } else {
      this.loading = true;
    }
    // 学期列表是纯本地生成（buildLocalTerms），放在缓存回填之后不影响首屏
    this.terms = await JwApi.getTerms();
    for (let i = 0; i < this.terms.length; i++) {
      if (this.terms[i].id === AppState.term.id) {
        this.selectedTermIndex = i;
        break;
      }
    }
    // ★ 进页面 ≠ 必须发请求：该学期的考试缓存 10 分钟内有效就直接用本地数据。
    //   `getExams()` 本体不做 TTL（切学期 / 下拉刷新 / 手动刷新必须能真拉），
    //   节流放在这里。改前每次进考试页都会 POST 一次，考点与座位号当天根本不会变。
    //   注意：只有「本次是进页面」才走这条快捷路，下拉刷新与切学期都是显式调用，不受影响。
    try {
      if (!JwApi.examsFresh(this.currentTermId())) {
        await this.fetchSelectedTerm();
      }
    } catch (e) {
      // 网络异常保持缓存
    }
    this.afterLoaded();
  }

  /** 下拉刷新：重新加载考试安排 */
  private async onRefresh(): Promise<void> {
    // ★ 必须 finally：load() 里的 `await JwApi.getTerms()` 在 try 之外，
    //   抛异常时刷新圈会永远转下去（用户只能杀进程）。
    try {
      await this.load();
    } finally {
      this.refreshing = false;
    }
  }

  private async fetchSelectedTerm(): Promise<void> {
    if (this.selectedTermIndex < 0 || this.selectedTermIndex >= this.terms.length) {
      return;
    }
    const term: TermInfo = this.terms[this.selectedTermIndex];
    const list: ExamItem[] = await JwApi.getExams(term.id);
    this.invalidateDays();
    // 排序交给 setExams（待考在前），这里不再按日期升序原地排
    this.setExams(list);
  }

  private async selectTerm(index: number): Promise<void> {
    this.selectedTermIndex = index;
    this.showTermSheet = false;
    this.loading = true;
    try {
      await this.fetchSelectedTerm();
    } catch (e) {
      // ignore
    } finally {
      this.loading = false;
      this.invalidateDays();
      this.hiddenCount = ExamOverlay.hiddenCount(this.currentTermId());
    }
  }

  /**
   * 统一赋值入口：**待考在前（近的在上）、已结束在后（刚结束的在上）**。
   *
   * 教务返回的顺序是按日期升序，学期过半以后打开这一页，满屏都是「已结束」的老考试，
   * 真正要准备的那一场被挤到中间。这里按「还有没有意义」重排一次，
   * 排序只影响展示与导出图顺序，不改动缓存里的原始顺序。
   */
  private setExams(list: ExamItem[]): void {
    const up: ExamItem[] = [];
    const past: ExamItem[] = [];
    for (let i = 0; i < list.length; i++) {
      const it: ExamItem = list[i];
      if (this.daysLeft(it) >= 0) {
        up.push(it);
      } else {
        past.push(it);
      }
    }
    up.sort((a: ExamItem, b: ExamItem) => this.daysLeft(a) - this.daysLeft(b));
    past.sort((a: ExamItem, b: ExamItem) => this.daysLeft(b) - this.daysLeft(a));
    // concat 一定产生新数组：ForEach 靠引用变化重排
    this.exams = up.concat(past);
  }

  /** 数据源变了：重读「教务缓存 + 覆盖层」，并作废天数缓存 */
  private reloadList(): void {
    this.invalidateDays();
    const fresh: ExamItem[] = JwApi.loadCachedExams(this.currentTermId());
    this.setExams(fresh);
    this.hiddenCount = ExamOverlay.hiddenCount(this.currentTermId());
  }

  /** 打开「新增考试」面板 */
  private openCreate(): void {
    this.editTarget = null;
    this.editInitDate = DateUtil.format(new Date());
    this.showEdit = true;
  }

  /** 打开「修改考试」面板 */
  private openEdit(item: ExamItem): void {
    this.editTarget = item;
    this.editInitDate = '';
    this.showEdit = true;
  }

  /** 从详情弹窗进编辑：先关详情，等面板收起再开编辑（两层 Sheet 同时开会被框架拦掉一个） */
  private editFromDetail(item: ExamItem): void {
    this.showDetail = false;
    if (this.editTimer >= 0) {
      clearTimeout(this.editTimer);
    }
    this.editTimer = setTimeout(() => {
      this.editTimer = -1;
      this.openEdit(item);
    }, 220);
  }

  /** 编辑 / 删除后的统一收尾 */
  private onExamChanged(): void {
    this.showEdit = false;
    this.reloadList();
    // 首页「近期考试」与学业页都是 Tabs 保活的，不广播就一直是旧数据
    AppState.notifyDataChanged(AppState.DATA_EXAM);
    // 桌面卡片倒计时可能正指着刚改 / 刚删的那一场
    FormRefresh.refreshAll('exam-edit').catch(() => {
    });
  }

  /** 详情弹窗里的删除（两步确认，不弹系统对话框：对话框压在半模态面板上观感很跳） */
  private deleteFromDetail(): void {
    const item: ExamItem | null = this.selectedExam;
    if (item === null) {
      return;
    }
    if (!this.deleteArmed) {
      this.deleteArmed = true;
      if (this.disarmTimer >= 0) {
        clearTimeout(this.disarmTimer);
      }
      this.disarmTimer = setTimeout(() => {
        this.disarmTimer = -1;
        this.deleteArmed = false;
      }, 2500);
      return;
    }
    if (this.disarmTimer >= 0) {
      clearTimeout(this.disarmTimer);
      this.disarmTimer = -1;
    }
    this.deleteArmed = false;
    const isCustom: boolean = ExamOverlay.isCustom(item);
    ExamOverlay.remove(this.currentTermId(), item);
    this.showDetail = false;
    this.selectedExam = null;
    this.reloadList();
    AppState.notifyDataChanged(AppState.DATA_EXAM);
    FormRefresh.refreshAll('exam-delete').catch(() => {
    });
    this.getUIContext().getPromptAction().showToast({
      message: isCustom ? T('已删除这场考试') : T('已从列表隐藏，可在底部恢复')
    });
  }

  /** 恢复被隐藏的教务考试 */
  private restoreHiddenExams(): void {
    const n: number = ExamOverlay.restoreHidden(this.currentTermId());
    if (n <= 0) {
      return;
    }
    this.reloadList();
    AppState.notifyDataChanged(AppState.DATA_EXAM);
    this.getUIContext().getPromptAction().showToast({ message: T('已恢复 {0} 场考试', n) });
  }

  /** 顶栏「导出」：打开工坊（参数 + 实时预览同屏） */
  private openExportOptions(): void {
    this.openExportAll();
  }

  /** 当前学期展示文案 */
  private currentTermLabel(): string {
    if (this.terms.length === 0 || this.selectedTermIndex >= this.terms.length) {
      return AppState.term.label;
    }
    return this.terms[this.selectedTermIndex].label;
  }

  /** 考试距今天数（正数=还有几天，0=今天，负数=已过去）—— 带缓存，见 daysCache 注释 */
  private daysLeft(item: ExamItem): number {
    const hit: number | undefined = this.daysCache.get(item.id);
    if (hit !== undefined) {
      return hit;
    }
    const v: number = DateUtil.diffDays(new Date(), DateUtil.parse(item.date));
    this.daysCache.set(item.id, v);
    return v;
  }

  /** 数据变了（刷新 / 增删改 / 切学期）→ 天数缓存与「已修改」标记必须整体作废 */
  private invalidateDays(): void {
    if (this.daysCache.size > 0) {
      this.daysCache.clear();
    }
    this.refreshMarks();
  }

  /**
   * 重建「被改过」的 id 集合。
   * 每张卡都要判断自己是不是改过的，直接把 ExamOverlay.isEdited() 写进 build 里
   * 就是「每卡每帧一次 JSON.parse + Preferences 读」—— 20 场考试直接卡成幻灯片。
   * 这里一次算好，build 只查 Set。
   */
  private refreshMarks(): void {
    this.editedIds.clear();
    const patches: ExamPatch[] = ExamOverlay.patchList(this.currentTermId());
    for (let i = 0; i < patches.length; i++) {
      if (!patches[i].deleted) {
        this.editedIds.add(patches[i].id);
      }
    }
  }

  /** 这场是不是被用户改过（只查缓存，不读存储） */
  private isEditedExam(item: ExamItem): boolean {
    return this.editedIds.has(item.id);
  }

  /** 倒计时 TagChip 文字颜色（按剩余天数分级：≤3天红紧急、≤7天黄中等、>7天绿充足；已结束灰） */
  private daysTagColor(d: number): ResourceColor {
    if (d < 0) {
      return GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'));
    }
    if (d <= 3) {
      return $r('app.color.state_danger');
    }
    if (d <= 7) {
      return $r('app.color.state_warn');
    }
    return $r('app.color.state_success');
  }

  /** 待考场次数（未开始的考试数量） */
  private comingCount(): number {
    let n: number = 0;
    for (const e of this.exams) {
      if (this.daysLeft(e) >= 0) {
        n++;
      }
    }
    return n;
  }

  /** 最近一场考试的倒计时/时间文案 */
  private nextExamText(): string {
    for (const e of this.exams) {
      const d: number = this.daysLeft(e);
      if (d >= 0) {
        return d === 0 ? `今天有《${e.courseName}》考试，加油！` : `距离《${e.courseName}》还有 ${d} 天`;
      }
    }
    return T('本学期考试已全部结束');
  }

  @Builder
  examCard(item: ExamItem) {
    // MaterialCard 承载：材质层是卡片内部底层、与卡片同尺寸同圆角，材质生效时卡片底色/磨砂/亮边/阴影让出；
    // 原 14vp 内边距走 cardPadding、16vp 圆角走 cardRadius、12vp 下间距走 cardMargin、
    // 已结束考试的 0.6 透明度走 cardOpacity、整卡点击走 cardOnClick
    // （尾随闭包初始化的自定义组件之后不能再链式加属性）。
    MaterialCard({
      cardRadius: 16,
      cardPadding: 14,
      cardBg: GlassMaterial.homeCardBg($r('app.color.bg_card')),
      cardBlur: GlassMaterial.cardBlur(),
      cardBorderW: GlassMaterial.cardBorderWidth(),
      cardBorderC: GlassMaterial.borderColor(),
      cardShadow: GlassMaterial.cardShadowStyle(),
      cardMargin: { bottom: 12 },
      cardOpacity: this.daysLeft(item) < 0 ? 0.6 : 1,
      // 智慧屏：考试卡可获焦，遥控器「确定」即打开考试详情
      cardFocusable: true,
      cardOnClick: () => {
        this.selectedExam = item;
        // 每次打开详情都从「删除这场」的干净状态开始，避免上一次的二次确认状态残留
        this.deleteArmed = false;
        this.showDetail = true;
      }
    }) {
    Row() {
      Column() {
        Text(`${DateUtil.parse(item.date).getMonth() + 1}`)
          .fontSize(11)
          .fontColor(this.daysLeft(item) < 0 ? GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')) : $r('app.color.accent_orange'))
        Text(`${DateUtil.parse(item.date).getDate()}`)
          .fontSize(22)
          .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
          .fontColor(this.daysLeft(item) < 0 ? GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')) : $r('app.color.accent_orange'))
        Text(Const.WEEK_LABELS[DateUtil.weekdayOf(DateUtil.parse(item.date)) - 1])
          .fontSize(10)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .margin({ top: 2 })
      }
      .width(60)
      .padding({ top: 10, bottom: 10 })
      .backgroundColor($r('app.color.bg_chip')).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
      .borderRadius(12)

      Column() {
        Row() {
          Text(item.courseName)
            .fontSize(16)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
            .fontColor(this.daysLeft(item) < 0 ? GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary')) : $r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.daysLeft(item) < 0) {
            TagChip({ text: T('已结束'), color: GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')), bg: $r('app.color.bg_chip') })
          } else if (this.daysLeft(item) === 0) {
            TagChip({ text: T('今天'), color: $r('app.color.brand_on'), bg: $r('app.color.state_danger') })
          } else {
            // 倒计时按远近分级配色：≤3天红(紧急)、≤7天黄(中等)、>7天绿(充足)
            TagChip({
              text: `${this.daysLeft(item)} 天后`,
              color: this.daysTagColor(this.daysLeft(item)),
              bg: $r('app.color.bg_chip')
            })
          }
        }
        .width('100%')

        Row() {
          Column()
            .width(6)
            .height(6)
            .borderRadius(3)
            .backgroundColor(this.examTypeColor(item.examType))
            .margin({ right: 5 })
          Text(item.timeRange)
            .fontSize(12)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .margin({ left: 4 })
            // 时间是不可压缩信息，长考场名只能去占后面的剩余宽度
            .flexShrink(0)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Column()
            .width(6)
            .height(6)
            .borderRadius(3)
            .backgroundColor(this.examTypeColor(item.examType))
            .margin({ left: 12, right: 5 })
          Text(item.location)
            .fontSize(12)
            .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
            .margin({ left: 4 })
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .margin({ top: 8 })

        Row() {
          TagChip({ text: item.examType, color: Theme.colorOf(this.themeColor), bg: Theme.rgba(Theme.colorOf(this.themeColor), 0.12) })
          if (item.seat.length > 0) {
            Text(`座位号 ${item.seat}`)
              .fontSize(11)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
              .margin({ left: 8 })
          }
          // 自建 / 已修改：让用户一眼分清哪几条是自己的，教务刷新后不会误以为「数据没同步」
          if (ExamOverlay.isCustom(item)) {
            Text(T('自建'))
              .fontSize(10)
              .fontColor($r('app.color.state_success'))
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .backgroundColor($r('app.color.bg_chip'))
              .borderRadius(6)
              .margin({ left: 8 })
          } else if (this.isEditedExam(item)) {
            Text(T('已修改'))
              .fontSize(10)
              .fontColor($r('app.color.state_warn'))
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .backgroundColor($r('app.color.bg_chip'))
              .borderRadius(6)
              .margin({ left: 8 })
          }
          Blank()
        }
        .width('100%')
        .margin({ top: 8 })
      }
      .layoutWeight(1)
      .margin({ left: 12 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    // 手势分享：长按单张卡片生成图片并分享（id 供 componentSnapshot 精确截图）
    .id(`examCard_${item.id}`)
    .gesture(LongPressGesture({ repeat: false, duration: 450 })
      .onAction(() => {
        this.openExportOne(item);
      }))
    }
  }

  @Builder
  detailSheet() {
    // 弹窗内容套 MaterialSheetPanel：bindSheet 自身的 systemMaterial 挂在面板上、内容区不生效，
    // 由 MaterialSheetPanel 的 Toggle 承载层渲染材质；配套硬要求（见 build 的 bindSheet 选项）
    // 是显式 backgroundColor: Color.Transparent（默认白底会把材质整块盖住）。
    // 高度随内容（SheetSize.FIT_CONTENT）→ panelFillHeight: false；内层 20/8/24vp 内边距原样保留。
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelFillHeight: false, panelTitle: T('考试详情'), panelShowClose: true, panelOnClose: (): void => { this.showDetail = false; } }) {
    Column() {
      if (this.selectedExam !== null) {
        Row() {
          Column()
            .width(4)
            .height(20)
            .borderRadius(2)
            .backgroundColor($r('app.color.accent_orange'))
          Text(this.selectedExam.courseName)
            .fontSize(19)
            .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
            .fontColor($r('app.color.text_primary'))
            .margin({ left: 8 })
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (ExamOverlay.isCustom(this.selectedExam)) {
            Text(T('自建'))
              .fontSize(10)
              .fontColor($r('app.color.state_success'))
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor($r('app.color.bg_chip'))
              .borderRadius(6)
          } else if (this.isEditedExam(this.selectedExam)) {
            Text(T('已修改'))
              .fontSize(10)
              .fontColor($r('app.color.state_warn'))
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor($r('app.color.bg_chip'))
              .borderRadius(6)
          }
        }
        .width('100%')
        .margin({ bottom: 16 })

        this.sheetRow('考试日期', `${this.selectedExam.date}（${Const.WEEK_LABELS[DateUtil.weekdayOf(DateUtil.parse(this.selectedExam.date)) - 1]}）`, this.examTypeColor(this.selectedExam.examType))
        this.sheetRow(T('考试时间'), this.selectedExam.timeRange, this.examTypeColor(this.selectedExam.examType))
        this.sheetRow(T('考试地点'), this.selectedExam.location, this.examTypeColor(this.selectedExam.examType))
        this.sheetRow(T('座位号'), this.selectedExam.seat, this.examTypeColor(this.selectedExam.examType))
        this.sheetRow(T('考试性质'), this.selectedExam.examType, this.examTypeColor(this.selectedExam.examType))

        // 编辑 / 删除：浅底文字按钮，视觉比主操作轻一档（主操作仍是「导入日历」）
        Row({ space: 10 }) {
          Text(T('编辑这场'))
            .fontSize(13)
            .fontColor(Theme.colorOf(this.themeColor))
            .layoutWeight(1)
            .height(38)
            .textAlign(TextAlign.Center)
            .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.10))
            .borderRadius(19)
            .onClick(() => {
              if (this.selectedExam !== null) {
                this.editFromDetail(this.selectedExam);
              }
            })
          Text(this.deleteArmed ? T('再点一次确认删除') : T('删除这场'))
            .fontSize(13)
            .fontColor(this.deleteArmed ? Theme.onColor('#DB5252') : '#DB5252')
            .layoutWeight(1)
            .height(38)
            .textAlign(TextAlign.Center)
            .backgroundColor(this.deleteArmed ? '#DB5252' : 'rgba(219,82,82,0.10)')
            .borderRadius(19)
            .onClick(() => {
              this.deleteFromDetail();
            })
        }
        .width('100%')
        .margin({ top: 14 })

        if (this.selectedExam !== null && this.isEditedExam(this.selectedExam)) {
          Text(T('恢复教务原样'))
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .height(34)
            .textAlign(TextAlign.Center)
            .margin({ top: 6 })
            .onClick(() => {
              if (this.selectedExam === null) {
                return;
              }
              ExamOverlay.revert(this.currentTermId(), this.selectedExam.id);
              this.showDetail = false;
              this.selectedExam = null;
              this.reloadList();
              FormRefresh.refreshAll('exam-revert').catch(() => {
              });
              this.getUIContext().getPromptAction().showToast({ message: T('已恢复为教务原始内容') });
            })
        }

        Row() {
          // 导入日历：材质走 MaterialButton 的 Toggle 承载层（普通 Button 直接挂材质真机不渲染）；
          // MaterialButton 的 Stack 内部 layoutWeight 不生效 → 把 layoutWeight 移到外层 Column，
          // 内容自己写 width('100%') / height(44) 把点击区撑满（与我的页备份弹窗同一写法）。
          Column() {
            MaterialButton({
              btnRadius: 12,
              btnBg: Theme.rgba(Theme.colorOf(this.themeColor), 0.12),
              btnBlur: BlurStyle.NONE,
              btnOnClick: () => {
                if (this.selectedExam !== null) {
                  const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
                  CalendarUtil.addExamToCalendar(this.selectedExam, ctx);
                }
              }
            }) {
              Text(T('导入日历'))
                .fontSize(15)
                .fontColor(Theme.colorOf(this.themeColor))
                .width('100%')
                .height(44)
                .textAlign(TextAlign.Center)
            }
          }
          .layoutWeight(1)
          Column() {
            // 红底语义按钮（同 pickExamSheet 红关闭先例）：immersive 开时加磨砂，关时纯实底
            MaterialButton({
              btnRadius: 12,
              btnBg: '#DB5252',
              btnBlur: (this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE,
              btnBorderW: 1,
              btnBorderC: 'rgba(255,255,255,0.28)',
              btnOnClick: () => {
                this.showDetail = false;
              }
            }) {
              Text(T('关闭'))
                .fontSize(15)
                // 红底上的文字黑白自适应
                .fontColor($r('sys.color.font_primary'))
                .width('100%')
                .height(44)
                .textAlign(TextAlign.Center)
            }
          }
          .layoutWeight(1)
          .margin({ left: 12 })
        }
        .width('100%')
        .margin({ top: 18 })
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 24 })
    }
  }

  /** 新增 / 修改考试面板 */
  @Builder
  editSheet() {
    MaterialSheetPanel({
      panelRadius: 20,
      panelPadding: 0,
      panelFillHeight: false,
      panelTitle: this.editTarget === null ? T('添加考试') : T('编辑考试'),
      panelShowClose: true,
      panelOnClose: (): void => {
        this.showEdit = false;
      }
    }) {
      ExamEditSheet({
        termId: this.currentTermId(),
        origin: this.editTarget,
        initDate: this.editInitDate,
        onClose: () => {
          this.showEdit = false;
        },
        onSaved: (item: ExamItem) => {
          this.onExamChanged();
          this.getUIContext().getPromptAction().showToast({
            message: ExamOverlay.isCustom(item)
              ? T('已添加《{0}》', item.courseName)
              : T('已保存《{0}》的修改', item.courseName)
          });
        }
      })
    }
  }

  @Builder
  termPickerSheet() {
    // 弹窗内容套 MaterialSheetPanel（同考试详情弹窗）：材质由 Toggle 承载层渲染，bindSheet 必须显式透明底；
    // 高度随内容（FIT_CONTENT）→ panelFillHeight: false；内层 20/8/24vp 内边距原样保留。
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelFillHeight: false, panelTitle: T('选择学年-学期'), panelShowClose: true, panelOnClose: (): void => { this.showTermSheet = false; } }) {
    Column() {
      if (this.terms.length === 0) {
        Text(T('暂无可查询的学期'))
          .fontSize(13)
          .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .width('100%')
          .textAlign(TextAlign.Center)
      } else {
        Scroll() {
          Column() {
            ForEach(this.terms, (term: TermInfo, index: number) => {
              // 学期行保留实色底：选中态靠实色背景（选中=主题色 / 未选中=浅灰）表达，
              // 沉浸光感材质会让出底色、把选中态吃掉，故不改为材质按钮。
              Row() {
                Text(term.label)
                  .fontSize(14)
                  .fontColor(this.selectedTermIndex === index ? $r('app.color.brand_on') : $r('app.color.text_primary'))
                  .layoutWeight(1)
                if (this.selectedTermIndex === index) {
                  Image($r('app.media.checkmark_circle'))
                    .width(16)
                    .height(16)
                    .fillColor($r('app.color.brand_on'))
                }
              }
              .width('100%')
              .height(46)
              .padding({ left: 16, right: 16 })
              .backgroundColor(this.selectedTermIndex === index ? Theme.colorOf(this.themeColor) : $r('app.color.bg_chip'))
              .borderRadius(10)
              .margin({ bottom: 8 })
              .onClick(() => {
                this.selectTerm(index);
              })
            }, (term: TermInfo) => term.id)
          }
          .width('100%')
        }
        .scrollBar(BarState.Off)
        .constraintSize({ maxHeight: 360 })
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 24 })
    }
  }

  @Builder
  sheetRow(label: string, value: string, dotColor: string) {
    Row() {
      Column()
        .width(6)
        .height(6)
        .borderRadius(3)
        .backgroundColor(dotColor)
        .margin({ right: 10 })
      Text(label)
        .fontSize(13)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .width(72)
      Text(value)
        .fontSize(13)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 7, bottom: 7 })
  }

  /**
   * 内联「＋」图标（两根圆角细条交叠）。
   * 不新增 `app.media` 里的 SVG：资源目录不在双端同步脚本范围内，
   * 多一个文件就多一处漂移风险；这个形状零成本、任意 DPI 都清晰。
   */
  @Builder
  plusIcon() {
    Stack() {
      Column()
        .width(12)
        .height(2)
        .borderRadius(1)
        .backgroundColor(Theme.colorOf(this.themeColor))
      Column()
        .width(2)
        .height(12)
        .borderRadius(1)
        .backgroundColor(Theme.colorOf(this.themeColor))
    }
    .width(15)
    .height(15)
  }

  /** 考试性质配色（互不冲突）：正考=南医蓝 / 补考重修=橙 / 缓考=蓝 / 其他=灰 */
  private examTypeColor(examType: string): string {
    if (examType === '正考' || examType === '正常考试') {
      return '#0A66C2';
    }
    if (examType === '补考' || examType === '重修') {
      return '#FF9800';
    }
    if (examType === '缓考') {
      return '#3B82F6';
    }
    return '#9E9E9E';
  }

  /**
   * 桌面卡片"选择倒计时考试"弹窗：列出未来未开始的考试，让用户主动选一场
   * 作为桌面卡片显示；点击即生效。
   */
  @Builder
  pickExamSheet() {
    // 弹窗内容套 MaterialSheetPanel（同详情/学期弹窗）：材质由 Toggle 承载层渲染，bindSheet 必须显式透明底；
    // 高度随内容（SheetSize.LARGE 固定高）→ 保持 panelFillHeight 默认 true，让材质裹住整块面板。
    MaterialSheetPanel({ panelRadius: 20, panelPadding: 0, panelFillHeight: false, panelTitle: T('选择桌面卡片倒计时'), panelShowClose: true, panelOnClose: (): void => { this.showPickExam = false; } }) {
    Column() {
      // 顶部说明（去掉重复标题"桌面卡片倒计时"，sheet 自身 title 已显示）
      Text(T('选一场考试作为桌面卡片的倒计时对象'))
        .fontSize(12)
        .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .width('100%')
        .margin({ bottom: 4 })
      Text(T('不选则自动显示最近一场未开始的考试'))
        .fontSize(11)
        .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
        .width('100%')
        .margin({ bottom: 14 })

      // 当前选择状态
      Row() {
        Text(this.pickedExamId.length === 0 ? '当前: 最近一场考试自动倒计时' : `当前: ${this.pickedExamName()}`)
          .fontSize(12)
          .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.pickedExamId.length > 0) {
          // 清除选择：胶囊小按钮，材质走 MaterialButton 的 Toggle 承载层（btnBg 保留原蓝色浅底；
          // 原按钮无边框、无磨砂 → 光感关闭时按原样回落）
          MaterialButton({
            btnRadius: 4,
            btnBg: 'rgba(44,95,168,0.10)',
            btnBlur: BlurStyle.NONE,
            btnOnClick: () => {
              this.pickExamForCard(null);
              this.showPickExam = false;
            }
          }) {
            Text(T('清除选择'))
              .fontSize(11)
              .fontColor(this.exportTintOnLight())
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          }
        }
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .backgroundColor($r('app.color.bg_chip')).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
      .borderRadius(10)
      .margin({ bottom: 12 })

      // 未来未开始的考试列表
      Scroll() {
        Column() {
          if (this.exams.length === 0) {
            Text(T('本学期暂无考试安排，刷新后重试'))
              .fontSize(12)
              .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding(20)
          } else {
            ForEach(this.exams, (item: ExamItem) => {
              if (this.daysLeft(item) >= 0) {
                Row() {
                  Column() {
                    Text(item.courseName)
                      .fontSize(14)
                      .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`${item.date} ${item.timeRange} · ${item.location}`)
                      .fontSize(11)
                      .fontColor(GlassMaterial.graySecondary(this.grayTick, $r('app.color.text_secondary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                      .margin({ top: 4 })
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  .margin({ right: 8 })

                  if (this.pickedExamId === item.id) {
                    // 「当前使用」是选中态标签（无点击）：保留实色底——选中态靠实色背景表达，
                    // 材质会让出底色、把选中态吃掉，故不改为材质按钮。
                    Text(T('当前使用'))
                      .fontSize(11)
                      .fontColor($r('app.color.brand_on'))
                      .backgroundColor(Theme.colorOf(this.themeColor)).backgroundBlurStyle((this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE).border({ width: 1, color: 'rgba(255,255,255,0.28)' }).shadow({ radius: 6, color: 'rgba(0,0,0,0.10)', offsetY: 1 }).clip(true)
                      .height(24)
                      .padding({ left: 8, right: 8 })
                      .borderRadius(12)
                      .textAlign(TextAlign.Center)
                  } else {
                    // 用作倒计时：胶囊小按钮，材质走 MaterialButton 的 Toggle 承载层
                    MaterialButton({
                      btnRadius: 12,
                      btnBg: Theme.rgba(Theme.colorOf(this.themeColor), 0.12),
                      btnBlur: GlassMaterial.cardBlur(),
                      btnBorderW: GlassMaterial.cardBorderWidth(),
                      btnBorderC: GlassMaterial.borderColor(),
                      btnOnClick: () => {
                        this.pickExamForCard(item);
                        this.showPickExam = false;
                      }
                    }) {
                      Text(T('用作倒计时'))
                        .fontSize(11)
                        .fontColor(Theme.colorOf(this.themeColor))
                        .height(24)
                        .padding({ left: 8, right: 8 })
                        .textAlign(TextAlign.Center)
                    }
                  }
                }
                .width('100%')
                .padding({ left: 12, right: 12, top: 10, bottom: 10 })
                .backgroundColor(this.pickedExamId === item.id ? Theme.rgba(Theme.colorOf(this.themeColor), 0.12) : (this.tintBg.length > 0 ? this.tintBg : GlassMaterial.homeCardBg($r('app.color.bg_card')))).backgroundBlurStyle(GlassMaterial.cardBlur()).border({ width: GlassMaterial.cardBorderWidth(), color: GlassMaterial.borderColor() }).shadow(GlassMaterial.cardShadowStyle()).clip(true)
                .borderRadius(10)
                .margin({ bottom: 6 })
              }
              // key 带选中态：否则换了倒计时考试后，列表仍显示旧的「当前使用」
            }, (item: ExamItem) => `${item.id}_${this.pickedExamId === item.id ? 1 : 0}`)
          }
        }
        .width('100%')
      }
      .scrollBar(BarState.Off)
      .constraintSize({ maxHeight: 380 })
      .edgeEffect(EdgeEffect.Spring)

      // 底部关闭按钮
      Row() {
        // 关闭：材质走 MaterialButton；原 Button 的 layoutWeight 移到外层 Column
        // （MaterialButton 的 Stack 内部 layoutWeight 不生效），内容自己撑满点击区。
        Column() {
          MaterialButton({
            btnRadius: 10,
            // 底部矩形关闭按钮改红色（用户澄清：是这里，不是右上角 ✕）
            btnBg: '#DB5252',
            btnBlur: (this.immersiveEffect) ? BlurStyle.Thin : BlurStyle.NONE,
            btnBorderW: 1,
            btnBorderC: 'rgba(255,255,255,0.28)',
            btnOnClick: () => {
              this.showPickExam = false;
            }
          }) {
            Text(T('关闭'))
              .fontSize(14)
              // 红底上的文字黑白自适应
              .fontColor($r('sys.color.font_primary'))
              .width('100%')
              .height(40)
              .textAlign(TextAlign.Center)
          }
        }
        .layoutWeight(1)
      }
      .width('100%')
      .margin({ top: 14 })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 24 })
    }
  }

  /**
   * 超宽窗口的内容最大宽度；返回 '100%' 表示不限制。
   * 必须真读一次 this.uiSizeClass —— 静态值不在响应式依赖图里，不读就不重排。
   */
  private contentCap(): Length {
    const s: string = this.uiSizeClass;
    const cap: number = DeviceForm.contentMaxWidth();
    return cap > 0 ? cap : '100%';
  }

  build() {
    NavDestination() {
      // Stack 包裹：让"桌面卡片选考试"弹窗单独挂载在独立组件上，
      // 与外层 showTermSheet / 内层 showDetail 三种弹窗互不冲突
      Stack() {
        // 二级页壁纸底层（无壁纸回 bg_page，不透下层）
        WallpaperFill()
      Column() {
        // 顶栏（两层）：内容(底)/主题渐变(顶)；模糊层已取消
        ImmersiveShift({ shiftH: this.getUIContext().px2vp(this.topInsetPx) + 60, shiftZ: 2 }) {
          Stack({ alignContent: Alignment.TopStart }) {
            Column()
              .width('100%')
              .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
              .linearGradient({
                angle: 180,
                colors: Theme.barGradient(this.themeColor, this.barStyle)
              })
              .backgroundBlurStyle(Immersive.blur(BlurStyle.Thin, this.barStyle === 'legacy'))
          Row() {
            BackButton({ onBack: () => { AppState.stack.pop(); } })

            Column() {
              Text(T('考试查询'))
                .fontSize(20)
                .fontWeight(this.fwMode === 'follow' ? FontWeight.Bold : AppearanceStore.fontWeight(FontWeight.Bold))
                .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                .height(28)
                .lineHeight(28)
                // 固定 28 高（与顶栏基线对齐）：不限行时多语言长标题会垂直被裁
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
  Row() {
                // 学期名 + 场数：德语/俄语的学年学期串比中文长一倍，而外层 Row 定死 15vp，
                // 不限行时会折成两行、下半行被裁掉（表现为"待考 3 场"只剩半截字）。
                // Row 子节点 flexShrink 默认 0，所以还必须给宽度上限，否则它会把右侧箭头顶出顶栏。
                Text(`${this.currentTermLabel()} · 待考 ${this.comingCount()} 场`)
                  .fontSize(11)
                  .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .constraintSize({ maxWidth: '92%' })
                Image($r('app.media.list_bullet'))
                  .width(14)
                  .height(14)
                  .fillColor(this.subtitleColor.length > 0 ? this.subtitleColor :
                    (this.barStyle === 'legacy' ? 'rgba(255,255,255,0.92)' :
                      // 透明顶栏没有底色托着，白色箭头会糊在浅色页面上 → 跟壁纸明暗反色
                      (this.barStyle === 'clear' ? WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode) :
                        (this.isDarkMode ? GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')) : '#CCFFFFFF'))))
                  .margin({ left: 3 })
              }
              .height(15)
              .margin({ top: 2 })
              .onClick(() => {
                this.showTermSheet = true;
              })
            }
            .alignItems(HorizontalAlign.Start)
            .margin({ left: 6 })
            .layoutWeight(1)

            // 右上："桌面卡片"快捷按钮（触发选考试弹窗）→ MaterialButton（Toggle 承载层，btnPersistent 常驻：
            // 不随全局沉浸光感开关关闭而消失；光感关闭回落原白玻璃胶囊）。原 34 高胶囊由内容 Text height(34) 撑出，
            // 视觉与左侧返回按钮统一；微阴影随材质统一让出。
            // 保存为图片：SaveButton 安全控件 —— 点击即授权并直接落相册，
            // 不再弹「选择打开方式」选择器（用户反馈那条路径很难用）。
            // 导出：与学业情况页同一套（离屏渲染整份清单 → 系统相册确认框）
            MaterialButton({
              btnRadius: 17,
              btnPersistent: true,
              btnBg: this.isDarkMode ? 'rgba(255,255,255,0.16)' : 'rgba(255,255,255,0.24)',
              btnBlur: Immersive.blur(BlurStyle.Thin, this.immersiveEffect),
              btnBorderW: 1,
              btnBorderC: 'rgba(255,255,255,0.28)',
              btnMargin: { right: 8 },
              btnOnClick: () => {
                this.openExportOptions();
              }
            }) {
              Text(T('导出'))
                .fontSize(13)
                .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                .height(34)
                .padding({ left: 14, right: 14 })
                .textAlign(TextAlign.Center)
            }
            MaterialButton({
              btnRadius: 17,
              btnPersistent: true,
              btnBg: this.isDarkMode ? 'rgba(255,255,255,0.16)' : 'rgba(255,255,255,0.24)',
              btnBlur: Immersive.blur(BlurStyle.Thin, this.immersiveEffect),
              btnBorderW: 1,
              btnBorderC: 'rgba(255,255,255,0.28)',
              btnOnClick: () => {
                this.showPickExam = true;
              }
            }) {
              Text(T('桌面卡片'))
                .fontSize(13)
                .fontColor(WallpaperTone.onWallpaper(this.wallpaperTone, this.isDarkMode))
                .height(34)
                .padding({ left: 14, right: 14 })
                .textAlign(TextAlign.Center)
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .padding({ left: 10, right: 16, bottom: 12, top: this.getUIContext().px2vp(this.topInsetPx) + 12 })
          .height(this.getUIContext().px2vp(this.topInsetPx) + 60)
          }
          .width('100%')
          // 顶栏悬浮：正文可滚入其渐变下层透出
          .position({ x: 0, y: 0 })
          .zIndex(2)
        }

        // 编辑面板单独挂一层 Stack：bindSheet 是「一个节点一个」，
        // 与详情弹层分开挂才能各自独立开关（同节点挂两个只有最后一个生效）
        Stack() {
        // 考试详情弹层挂在内层容器，与外层"选择学期"弹层分离
        Column() {
          if (this.loading) {
            LoadingTip()
          } else {
            Refresh({ refreshing: $$this.refreshing }) {
            Scroll() {
              Column() {
                // 顶栏悬浮让位（正文默认从顶栏下方开始，上滑才滚入渐变下层）
                Column().width('100%').height(this.getUIContext().px2vp(this.topInsetPx) + 60)
                // 离线提示：无网时考试数据全部来自磁盘缓存，不给提示用户会把上周的安排当实时值
                if (!this.netOnline && !JwApi.USE_MOCK) {
                  OfflineBar({
                    detail: NetState.cacheAgeDetail([DataStore.KEY_EXAMS], T('考试安排')),
                    onAction: () => {
                      this.load();
                    }
                  })
                }
                // MaterialCard 承载：材质层是卡片内部底层，材质生效时卡片底色让出；
                // 原 14vp 内边距走 cardPadding、16vp 圆角走 cardRadius、14vp 下间距走 cardMargin；
                // 卡片底色是主题色淡底（材质不可用时回落它，观感与原卡片一致）
                MaterialCard({
                  cardRadius: 16,
                  cardPadding: 14,
                  cardBg: Theme.rgba(Theme.colorOf(this.themeColor), 0.12),
                  cardBlur: GlassMaterial.cardBlur(),
                  cardBorderW: GlassMaterial.cardBorderWidth(),
                  cardBorderC: GlassMaterial.borderColor(),
                  cardShadow: GlassMaterial.cardShadowStyle(),
                  cardMargin: { bottom: 14 }
                }) {
                Row() {
                  Column() {
                    Text(this.nextExamText())
                      .fontSize(14)
                      .fontWeight(this.fwMode === 'follow' ? FontWeight.Medium : AppearanceStore.fontWeight(FontWeight.Medium))
                      .fontColor($r('app.color.text_primary'))
                    Text(T('考试须携带学生证与身份证，提前 15 分钟入场'))
                      .fontSize(11)
                      .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary'))).fontStyle(GlassMaterial.styleItalic(this.grayTick)).fontWeight(GlassMaterial.styleWeight(this.grayTick)).linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                      .margin({ top: 4 })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                }
                .width('100%')
                }

                if (this.exams.length === 0) {
                  EmptyTip({
                    ico: $r('app.media.exam_arrange'),
                    text: NetState.emptyText(T('本学期暂无考试安排'), [DataStore.KEY_EXAMS])
                  })
                  // 空态直接给「添加」，否则用户以为这里只能看、不能录
                  Row({ space: 6 }) {
                    this.plusIcon()
                    Text(T('添加一场考试'))
                      .fontSize(13)
                      .fontColor(Theme.colorOf(this.themeColor))
                  }
                  .width('100%')
                  .height(44)
                  .justifyContent(FlexAlign.Center)
                  .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.10))
                  .borderRadius(12)
                  .margin({ top: 4, bottom: 4 })
                  .onClick(() => {
                    this.openCreate();
                  })
                } else {
                  // key 带上内容摘要：只按 id 做 key 时，改了日期/课程的卡片会被 ForEach 判成同一节点而**不重建**，
                  // 表现为「保存了但卡片没变」。带摘要后只重建真正变过的那几张。
                  ForEach(this.exams, (item: ExamItem) => {
                    this.examCard(item)
                  }, (item: ExamItem) => `${item.id}|${item.date}|${item.timeRange}|${item.courseName}|${item.location}`)

                  // 添加考试
                  Row({ space: 6 }) {
                    this.plusIcon()
                    Text(T('添加一场考试'))
                      .fontSize(13)
                      .fontColor(Theme.colorOf(this.themeColor))
                  }
                  .width('100%')
                  .height(42)
                  .justifyContent(FlexAlign.Center)
                  .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.10))
                  .borderRadius(12)
                  .margin({ top: 2, bottom: 8 })
                  .onClick(() => {
                    this.openCreate();
                  })

                  // 一键加入日历（含提前 1 天 / 1 小时提醒）
                  Row({ space: 6 }) {
                    Image($r('app.media.calendar'))
                      .width(15)
                      .height(15)
                      .fillColor(Theme.colorOf(this.themeColor))
                    Text(this.addingCalendar ? T('正在写入日历…') : T('全部加入系统日历（自动提醒）'))
                      .fontSize(13)
                      .fontColor(Theme.colorOf(this.themeColor))
                  }
                  .width('100%')
                  .height(42)
                  .justifyContent(FlexAlign.Center)
                  .backgroundColor(Theme.rgba(Theme.colorOf(this.themeColor), 0.10))
                  .borderRadius(12)
                  .margin({ bottom: 4 })
                  .onClick(() => {
                    this.addExamsToCalendar(null);
                  })

                  Text(T('长按卡片可导出单场图片；点开卡片可编辑或删除'))
                    .fontSize(10)
                    .fontColor(GlassMaterial.grayTertiary(this.grayTick, $r('app.color.text_tertiary')))
                    .fontStyle(GlassMaterial.styleItalic(this.grayTick))
                    .fontWeight(GlassMaterial.styleWeight(this.grayTick))
                    .linearGradient({ angle: 90, colors: GlassMaterial.styleGlowColors(this.grayTick) })
                    .width('100%')
                    .textAlign(TextAlign.Center)
                    .margin({ top: 10, bottom: 2 })
                }

                // 被隐藏的教务考试：给一条明确的回退路径，避免「删了就再也找不回来」。
                // 放在 if/else 之外 —— 把全部考试都隐藏掉时列表是空的，这条入口若藏在 else 里会一起消失。
                if (this.hiddenCount > 0) {
                  Text(T('已隐藏 {0} 场教务考试 · 点击恢复', this.hiddenCount))
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                    .width('100%')
                    .height(38)
                    .textAlign(TextAlign.Center)
                    .margin({ top: 2 })
                    .onClick(() => {
                      this.restoreHiddenExams();
                    })
                }

                Column()
                  .height(this.getUIContext().px2vp(this.bottomInsetPx) + 16)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14 })
              .id('examShareArea')
            }
            .scrollBar(BarState.Off)
            .layoutWeight(1)
            .align(Alignment.Top)
            .onScroll((_x: number, y: number) => { NavImmersive.onScrollStep(y); })
            .onScrollStop(() => { NavImmersive.onScrollStop(); })
            .onReachStart(() => { NavImmersive.revealFromEdge(); })
            .edgeEffect(EdgeEffect.Spring)
            }
            .layoutWeight(1)
            .height('100%')
            .pullToRefresh(false)
          .onRefreshing(() => { this.onRefresh(); })
          }
        }
        .width('100%')
        // 高度交给外层 Stack 撑满（原 layoutWeight 在 Stack 内不生效，会退化成内容高度）
        .height('100%')
        .bindSheet($$this.showDetail, this.detailSheet(), {
          width: SheetUtil.sheetWidth(),
          preferType: SheetType.BOTTOM,
          height: SheetSize.FIT_CONTENT,
          dragBar: true,
          // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
          showClose: false,
          // 必须显式透明：BindOptions.backgroundColor 默认是 Color.White，
          // 而沉浸光感的视觉层级位于 backgroundColor **之下**，白底会把 MaterialSheetPanel 的材质整块盖住。
          backgroundColor: Color.Transparent,
          blurStyle: sheetBlurStyle()
        })
        }
        .width('100%')
        .layoutWeight(1)
        // 超宽窗口：内容列收窄居中（顶栏 Stack 在这个 Column 之外，仍满宽）。
        // 副作用是正向的：examShareArea 导出长图也跟着收窄，不会出现 2560 宽的横条。
        .constraintSize({ maxWidth: this.contentCap() })
        .bindSheet($$this.showEdit, this.editSheet(), {
          width: SheetUtil.sheetWidth(),
          preferType: SheetType.BOTTOM,
          height: SheetSize.FIT_CONTENT,
          dragBar: true,
          showClose: false,
          backgroundColor: Color.Transparent,
          blurStyle: sheetBlurStyle()
        })
      }
      .width('100%')
      .height('100%')
      // 全局壁纸：二级页根背景透明，透出主框架底层壁纸（无壁纸时由 MainView 底层纯色兜底）
      .backgroundColor(Color.Transparent)
      .bindSheet($$this.showTermSheet, this.termPickerSheet(), {
        width: SheetUtil.sheetWidth(),
        preferType: SheetType.BOTTOM,
        height: SheetSize.FIT_CONTENT,
        dragBar: true,
        // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
        showClose: false,
        // 同考试详情弹窗：显式透明底 + 材质模糊（否则默认白底盖住 MaterialSheetPanel 的材质）
        backgroundColor: Color.Transparent,
        blurStyle: sheetBlurStyle()
      })

        // 导出工坊（全屏层）：参数 + 实时预览同屏。
        // 改前是「弹窗挑元素 → 生成 → 系统相册框」，看不到结果、也没法边改边看。
        if (this.showExportStudio) {
          ExportStudio({
            title: this.exportOne === null ? T('导出考试安排') : T('导出单场考试'),
            filePrefix: this.exportFilePrefix(),
            rev: this.exportRev,
            hint: this.exportHint(),
            disabled: this.exportBits === 0,
            // 箭头包一层：未绑定的方法引用在离屏快照里 this 为 undefined（见 AcademicPage 同款注释）
            params: (): void => {
              this.exportParams();
            },
            card: (): void => {
              this.exportCard();
            },
            onClose: (): void => {
              this.showExportStudio = false;
            }
          })
        }
      }
      // pickSheet 挂在最外 Stack 上，独立组件避免与 showTermSheet/showDetail 互相覆盖
      .width('100%')
      .height('100%')
      .bindSheet($$this.showPickExam, this.pickExamSheet(), {
        width: SheetUtil.sheetWidth(),
        preferType: SheetType.BOTTOM,
        // 高度自适应内容（此前 LARGE 固定高，内容少时面板下半截空一大块）
        height: SheetSize.FIT_CONTENT,
        dragBar: true,
        // 关闭按钮由 MaterialSheetPanel 自绘（沉浸光感），系统 showClose 必须关掉避免双按钮
        showClose: false,
        // 同考试详情弹窗：显式透明底 + 材质模糊（否则默认白底盖住 MaterialSheetPanel 的材质）
        backgroundColor: Color.Transparent,
        blurStyle: sheetBlurStyle()
      })
    }
    .backgroundColor($r('app.color.bg_page'))
    .hideTitleBar(true)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
  }
}