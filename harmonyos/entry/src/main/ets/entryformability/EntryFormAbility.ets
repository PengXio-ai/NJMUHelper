/**
 * EntryFormAbility — 桌面卡片生命周期（只做编排，不做业务计算）
 *
 * 数据装配已抽到 ../form/FormDataBuilder（App 进程推卡也用同一份，口径不会分叉）；
 * formId 注册表在 ../form/FormStore（文件持久化，跨进程可见）；文案在 ../form/FormText。
 *
 * 关键点：
 *  1) 卡片是独立进程 → 必须自己 DataStore.init + I18n.init（ensureInit）。
 *  2) 卡片页面渲染在系统的卡片渲染进程，读不到本进程的 I18n 状态 → 文案靠 payload 的 lbl* 下发。
 *  3) view（今天/明天/下次有课日）按 formId 存在注册表里，不再用模块级变量（否则多张卡互相影响、进程回收即归零）。
 *  4) 系统语言/深浅变化不会重跑卡片渲染 → onConfigurationUpdate 里主动重推。
 *  5) **所有回调都必须能返回一份可渲染的 payload**：任何一步抛异常都会让卡片停在「加载中」
 *     或被系统判为添加失败（用户看到的就是"卡片不显示"），因此统一走 payloadOf() 兜底。
 *  6) 卡片尺寸变了必须重推（onSizeChanged），否则 2*2 改成 2*4 后仍是紧凑版式、下半截空白。
 */
import { Want, Configuration, ConfigurationConstant } from '@kit.AbilityKit';
import { formBindingData, FormExtensionAbility, formInfo, formProvider } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DataStore } from '../common/DataStore';
import { I18n, T } from '../common/I18n';
import { buildFormData, nextRefreshMinutes } from '../form/FormDataBuilder';
// 外观契约与解析都在 FormModel：EntryFormAbility 与 FormRefresh 共用同一份，口径不会分叉
import { FormAppearance, FormPayload, FormSize, FormValue, NO_APPEARANCE,
  ResolvedAppearance, resolveAppearance, sizeOf, toPayloadMap } from '../form/FormModel';
import { FormStore, FormRecord } from '../form/FormStore';

const TAG: string = 'EntryFormAbility';
const DOMAIN: number = 0xFF00;
/** 续订失败时的保底间隔（分钟）：系统允许的最小值 */
const NEXT_REFRESH_FALLBACK: number = 5;
/** 卡片可见（onChangeFormVisibility 的状态值） */
const FORM_VISIBLE: number = 1;
/** 课程预告卡的名字（轮播有固定 3 档，其它卡的 view 是「第几场」语义） */
const CARD_CLASS_PREVIEW: string = 'class_preview_2x2';

/**
 * 系统下发的反色色值（`HOST_BG_INVERSE_COLOR_KEY` 的内容）。
 *
 * SDK 里该 key 的注释只给了示例 `"#FF000000"`，而实际机型下发的是这个结构体，
 * 两种形态都存在（不同 API 版本 / 不同 Launcher）。这里按联合形态读，
 * 两个字段都取不到的场合一律当「没下发」——**宁可退回不透明卡底，也不要盲涂白字**。
 */
interface HostInverseColor {
  /** 反色后的主文字色，#RRGGBB 或 #AARRGGBB */
  mTextColor?: string;
  /** 壁纸类型（本应用不用，仅为对齐系统结构） */
  mWallpaperType?: number;
}

/** #RRGGBB / #AARRGGBB 是否是可用色值（长度与十六进制都要对，防把 "{}" 这种脏值涂上去） */
function isColor(v: string): boolean {
  if (v.length !== 7 && v.length !== 9) {
    return false;
  }
  if (v.charAt(0) !== '#') {
    return false;
  }
  for (let i: number = 1; i < v.length; i++) {
    const c: string = v.charAt(i);
    const digit: boolean = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
    if (!digit) {
      return false;
    }
  }
  return true;
}

export default class EntryFormAbility extends FormExtensionAbility {
  private initDone: boolean = false;

  private ensureInit(): void {
    if (!this.initDone) {
      this.initDone = true;
      try {
        DataStore.init(this.context);
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'DataStore.init failed: %{public}s', JSON.stringify(e));
      }
      try {
        // 卡片运行在独立进程：必须自己初始化一次语言，否则预翻译的文案永远停在默认语言
        I18n.init();
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'I18n.init failed: %{public}s', JSON.stringify(e));
      }
    }
  }

  /** 卡片是否用深色：应用内开关优先，未设置则跟随系统 */
  private isDark(): boolean {
    try {
      if (DataStore.hasDarkSetting()) {
        return DataStore.isDarkOn();
      }
    } catch (e) {
      // DataStore 未就绪 → 走系统值
    }
    try {
      return this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } catch (e) {
      return false;
    }
  }

  /** 从 want.parameters 里取字符串参数 */
  private param(want: Want, key: string): string {
    const v: Object | undefined = want.parameters?.[key];
    return typeof v === 'string' ? v as string : '';
  }

  /**
   * 取系统建议的反色主文字色（背板透明卡片专用）。
   *
   * 两种下发形态都要吃：
   *  · 结构体 `{ mTextColor: '#FFFFFFFF', mWallpaperType: n }`（真机实测形态）
   *  · 纯字符串 `'#FFFFFFFF'`（SDK 注释里的示例形态）
   * 取不到 / 格式不对一律返回空串，卡片页据此**保持不透明卡底**——
   * 这是整个透明卡片方案的降级闸门，不能省。
   */
  private textColorOf(params: Record<string, Object> | undefined): string {
    if (params === undefined || params === null) {
      return '';
    }
    try {
      const raw: Object | undefined = params[formInfo.FormParam.HOST_BG_INVERSE_COLOR_KEY];
      if (raw === undefined || raw === null) {
        return '';
      }
      if (typeof raw === 'string') {
        const s: string = raw as string;
        return isColor(s) ? s : '';
      }
      if (typeof raw === 'object') {
        const info: HostInverseColor = raw as HostInverseColor;
        const c: string | undefined = info.mTextColor;
        if (c !== undefined && typeof c === 'string' && isColor(c as string)) {
          return c as string;
        }
      }
    } catch (e) {
      // 结构不符（旧机型下发别的类型）→ 当没下发
    }
    return '';
  }

  /**
   * 装配一份一定可用的下发数据。
   * 数据链（学期/课表/配色/下一节课）任何一步抛异常都退化为最小 payload，
   * 卡片仍会画出标题与空态，而不是白屏。
   *
   * @param ap 这张卡的**用户自定义外观**（注册表里的 ap；没设置过传 NO_APPEARANCE）
   */
  private payloadOf(view: number, size: FormSize, page: number = 0,
    cardName: string = '', textColor: string = '',
    ap: FormAppearance = NO_APPEARANCE): Record<string, FormValue> {
    const dark: boolean = this.isDark();
    const safeSize: FormSize = size === 'unknown' ? '2*2' : size;
    // 外观在这里一次性算清：非法色串（用户手输 `#12`）当场清成空串，
    // 不留给卡片侧 —— 卡片收到非法 backgroundColor 不报错，而是把整张卡画成透明。
    // 解析逻辑与 FormRefresh 共用 FormModel.resolveAppearance，避免两处口径分叉。
    const look: ResolvedAppearance = resolveAppearance(cardName, ap, textColor);
    const solid: boolean = look.solid;
    const bg: string = look.bg;
    const effTc: string = look.textColor;
    let payload: FormPayload;
    try {
      // cardName 只用来裁掉这张卡不读的数据块（考试卡不必解析课表、课程卡不必解析成绩），
      // 是「点一下卡片箭头多久能看到变化」的主要开销所在
      payload = buildFormData({
        view: view, page: page, size: safeSize, isDark: dark, cardName: cardName,
        textColor: effTc, cardBg: bg, solid: solid
      });
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'buildFormData failed: %{public}s', JSON.stringify(e));
      payload = new FormPayload();
      payload.formSize = safeSize;
      payload.isDark = dark;
      payload.view = view;
      payload.page = page;
      // 反色必须一起兜底：漏了它，异常路径下卡片会退回不透明底（不会白屏，但会突然变实）
      payload.textColor = effTc;
      payload.cardBg = bg;
      payload.solid = solid;
      // 兜底文案（卡片页拿不到 T()，这里能用就用）
      try {
        payload.lblClassPreview = '课程预告';
        payload.lblTodayCourses = '今日课程';
        payload.lblExamCountdown = '考试倒计时';
        payload.lblScoreTitle = '学业成绩';
        payload.lblWeeklyTitle = '本周课表';
        payload.lblNextClassTitle = '下一节课';
        payload.lblNoCourseData = '暂无课程数据';
        payload.lblOpenSchedule = '点击进入应用课程表';
        payload.refreshLabel = T('更新于 {0}', I18n.hm(new Date()));
      } catch (e2) {
        // 文案失败也不影响结构
      }
    }
    return toPayloadMap(payload);
  }

  /**
   * 续订系统定时刷新（setFormNextRefreshTime 是**一次性**的，每次推完必须重新排）。
   * @param formId 卡片 id
   * @param forceMins >0 时强制用该间隔（失败重试用），否则按上下课边界算
   */
  private arm(formId: string, forceMins: number): void {
    if (formId.length === 0) {
      return;
    }
    let mins: number = forceMins;
    if (mins <= 0) {
      try {
        mins = nextRefreshMinutes();
      } catch (e) {
        mins = NEXT_REFRESH_FALLBACK;
      }
    }
    formProvider.setFormNextRefreshTime(formId, mins).catch((_: Error) => {
      hilog.warn(DOMAIN, TAG, 'setFormNextRefreshTime %{public}s failed', formId);
    });
  }

  /**
   * 推送一张卡片（统一入口，带日志与兜底）。
   *
   * @param ap 该卡的注册表外观记录。调用方手里通常已经有 `FormRecord`，
   *   直接 `apOfRec(rec)` 传进来即可 —— **不要让本方法自己去读盘**：
   *   push 处在「点一下卡片多久有反应」的关键路径上，多一次 `registry.json` 反序列化
   *   就是肉眼可见的一次卡顿。
   */
  private push(formId: string, view: number, size: FormSize, reason: string, page: number = 0,
    cardName: string = '', textColor: string = '',
    ap: FormAppearance = NO_APPEARANCE): void {
    if (formId.length === 0) {
      return;
    }
    try {
      const data: Record<string, FormValue> =
        this.payloadOf(view, size, page, cardName, textColor, ap);
      formProvider.updateForm(formId, formBindingData.createFormBindingData(data))
        .then(() => {
          hilog.info(DOMAIN, TAG, 'push ok: %{public}s (%{public}s)', formId, reason);
          // 续订下一次系统刷新（放在推送之后，卡片已就绪才不会失败）
          this.arm(formId, -1);
        })
        .catch((err: Error) => {
          hilog.error(DOMAIN, TAG, 'push failed: %{public}s %{public}s', formId, JSON.stringify(err));
          // 推送失败也要续订，否则这条卡片的定时刷新链就断了（只能等用户手动刷新）
          this.arm(formId, NEXT_REFRESH_FALLBACK);
        });
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'push threw: %{public}s %{public}s', formId, JSON.stringify(e));
    }
  }

  /** 记录的尺寸（注册表里没有就给 2*2，卡片仍能渲染） */
  private sizeOfRec(rec: FormRecord | null): FormSize {
    if (rec === null || rec.size === undefined || rec.size.length === 0) {
      return '2*2';
    }
    return rec.size;
  }

  private viewOfRec(rec: FormRecord | null): number {
    return rec === null ? 0 : rec.view;
  }

  private nameOfRec(rec: FormRecord | null): string {
    return rec === null || rec.name === undefined ? '' : rec.name;
  }

  /** 记录的「第几屏」（老注册表没有 page 字段 → 按 0 处理） */
  private pageOfRec(rec: FormRecord | null): number {
    if (rec === null || rec.page === undefined) {
      return 0;
    }
    return rec.page;
  }

  /** 记录的反色（老注册表没有 tc 字段 → 空串＝没下发过，卡片保持不透明） */
  private tcOfRec(rec: FormRecord | null): string {
    if (rec === null || rec.tc === undefined) {
      return '';
    }
    return rec.tc;
  }

  /**
   * 记录里的外观（老注册表没有 ap 字段 → 返回空外观 = 用默认配色）。
   * 只读取已拿到的 rec，不读盘 —— push 在热路径上，见 {@link push} 的说明。
   */
  private apOfRec(rec: FormRecord | null): FormAppearance {
    if (rec === null || rec.ap === undefined || rec.ap === null) {
      return NO_APPEARANCE;
    }
    return rec.ap;
  }

  onAddForm(want: Want): formBindingData.FormBindingData {
    const view: number = 0;
    let size: FormSize = '2*2';
    let formId: string = '';
    // 卡片名要在 try 外拿到：payloadOf 用它做按卡裁剪（try 里声明会出作用域）
    let name: string = '';
    // 反色同理：try 里失败也要有值可用（空串＝不透明卡底，安全方向）
    let textColor: string = '';
    try {
      this.ensureInit();
      formId = this.param(want, formInfo.FormParam.IDENTITY_KEY);
      name = this.param(want, formInfo.FormParam.NAME_KEY);
      size = sizeOf(want.parameters?.[formInfo.FormParam.DIMENSION_KEY]);
      if (size === 'unknown') {
        size = '2*2';
      }
      textColor = this.textColorOf(want.parameters);
      if (formId.length > 0) {
        const rec: FormRecord = {
          id: formId,
          name: name,
          size: size,
          view: 0,
          page: 0,
          tc: textColor,
          addedAt: Date.now()
        };
        FormStore.upsert(this.context, rec);
      }
      hilog.info(DOMAIN, TAG, 'onAddForm %{public}s name=%{public}s size=%{public}s tc=%{public}s',
        formId, name, size, textColor.length > 0 ? textColor : '(none)');
    } catch (e) {
      // 注册表写失败也要把卡片渲染出来
      hilog.error(DOMAIN, TAG, 'onAddForm setup failed: %{public}s', JSON.stringify(e));
    }
    const data: Record<string, FormValue> = this.payloadOf(view, size, 0, name, textColor);
    if (formId.length > 0) {
      // 首次加卡就排好下一次系统刷新，否则卡片会一直停在添加时的内容
      this.arm(formId, -1);
    }
    return formBindingData.createFormBindingData(data);
  }

  /**
   * 系统定时刷新：wantParams 里带最新反色（壁纸换了之后系统会在这里下发新值）。
   * 所以这条路径必须**优先用新值**，并把变化写回注册表 —— 否则换了壁纸之后，
   * 卡片仍按旧反色着色，在深色壁纸上会变成"黑底黑字"。
   */
  onUpdateForm(formId: string, wantParams?: Record<string, Object>): void {
    this.ensureInit();
    // 注册表一读一用：之前 view/size 各查一次，等于一次刷新读 3 遍磁盘
    const rec: FormRecord | null = FormStore.find(this.context, formId);
    const fresh: string = this.textColorOf(wantParams);
    let tc: string = this.tcOfRec(rec);
    if (fresh.length > 0 && fresh !== tc) {
      tc = fresh;
      if (rec !== null) {
        rec.tc = fresh;
        FormStore.upsert(this.context, rec);
      }
    }
    this.push(formId, this.viewOfRec(rec), this.sizeOfRec(rec), 'timer', this.pageOfRec(rec),
      this.nameOfRec(rec), tc, this.apOfRec(rec));
  }

  /**
   * 尺寸变化（2*2 ↔ 2*4 ↔ 4*4）：注册表要跟着改，并立刻重推。
   * 不实现这个回调时，用户把卡片拉大后仍是紧凑版式，看着像"卡片坏了/没内容"。
   */
  onSizeChanged(formId: string, newDimension: formInfo.FormDimension, newRect: formInfo.Rect): void {
    this.ensureInit();
    const size: FormSize = sizeOf(`${newDimension}`);
    hilog.info(DOMAIN, TAG, 'onSizeChanged %{public}s -> %{public}s', formId, size);
    const rec: FormRecord | null = FormStore.find(this.context, formId);
    if (size !== 'unknown') {
      if (rec !== null) {
        rec.size = size;
        FormStore.upsert(this.context, rec);
      }
    }
    this.push(formId, this.viewOfRec(rec), size === 'unknown' ? this.sizeOfRec(rec) : size, 'resize',
      this.pageOfRec(rec), this.nameOfRec(rec), this.tcOfRec(rec), this.apOfRec(rec));
  }

  /**
   * 卡片进入/离开桌面可视区：重新可见时补一次刷新。
   * 否则用户从应用里切回桌面，看到的还是几小时前的课表。
   */
  onChangeFormVisibility(newStatus: Record<string, number>): void {
    this.ensureInit();
    try {
      const ids: string[] = Object.keys(newStatus);
      if (ids.length === 0) {
        return;
      }
      // 一次性读出注册表并按 id 建索引，避免每张可见卡片都去读一遍文件
      const all: FormRecord[] = FormStore.list(this.context);
      const index: Map<string, FormRecord> = new Map<string, FormRecord>();
      for (let i: number = 0; i < all.length; i++) {
        index.set(all[i].id, all[i]);
      }
      for (let i: number = 0; i < ids.length; i++) {
        const formId: string = ids[i];
        if (newStatus[formId] !== FORM_VISIBLE) {
          continue;
        }
        const rec: FormRecord | undefined = index.get(formId);
        const hit: FormRecord | null = rec === undefined ? null : rec;
        this.push(formId, this.viewOfRec(hit), this.sizeOfRec(hit), 'visible', this.pageOfRec(hit),
          this.nameOfRec(hit), this.tcOfRec(hit), this.apOfRec(hit));
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'onChangeFormVisibility failed: %{public}s', JSON.stringify(e));
    }
  }

  /**
   * 卡片交互（全部由卡片 postCardAction(action:'message', params:{msgTest}) 触发）：
   *  - toggle  点日期胶囊：课程卡 今天 → 明天 → 下次有课日
   *  - next    向下/左滑、点「下一场」：统一「轮到下一个」
   *  - prev    向上/右滑、点「上一场」
   *  - jump    params.idx 直接定位（考试卡点页码点，跨多场时不用点很多下）
   *  - pageNext / pagePrev / pageJump   课程卡同一天课多于一屏时翻屏（params.pc = 总屏数）
   *  - refresh 点右下角刷新标签：原地重算（不改轮播位置）
   *
   * 取模上限按卡片类型区分：课程卡固定 3 档；考试卡的场数由卡片在 params.ec 里带上来，
   * 这里的 setView 直接按它取模（拿不到时才传 0，交给 buildFormData 用 `view % examCount` 归一化）。
   */
  onFormEvent(formId: string, message: string): void {
    this.ensureInit();
    let action: string = '';
    let jumpTo: number = -1;
    // 卡片自己带上来的总条目数（考试卡 = 待考场数）：Ability 读不到待考列表，
    // 没有它就只好让 view 无限增长、靠 buildFormData 事后取模，删减考试后下标会乱跳。
    let itemCount: number = 0;
    // 课程预告卡带上来的总屏数（一天课超过一屏时卡片才画翻页条 → 只有那时会带）
    let pageTotal: number = 0;
    try {
      const parsed: Record<string, Object> = JSON.parse(message) as Record<string, Object>;
      if (typeof parsed['msgTest'] === 'string') {
        action = parsed['msgTest'] as string;
      } else if (parsed['params'] !== undefined &&
        typeof (parsed['params'] as Record<string, Object>)['msgTest'] === 'string') {
        action = (parsed['params'] as Record<string, Object>)['msgTest'] as string;
      }
      const bag: Record<string, Object> | null = parsed['params'] === undefined
        ? null : parsed['params'] as Record<string, Object>;
      const rawIdx: Object | undefined = bag === null ? parsed['idx'] : bag['idx'];
      if (typeof rawIdx === 'number') {
        jumpTo = Math.floor(rawIdx as number);
      }
      const rawEc: Object | undefined = bag === null ? parsed['ec'] : bag['ec'];
      if (typeof rawEc === 'number') {
        const n: number = Math.floor(rawEc as number);
        if (n > 0) {
          itemCount = n;
        }
      }
      // 课程卡带上来的屏数（同一天课超过一屏时才有意义）
      const rawPc: Object | undefined = bag === null ? parsed['pc'] : bag['pc'];
      if (typeof rawPc === 'number') {
        const n: number = Math.floor(rawPc as number);
        if (n > 0) {
          pageTotal = n;
        }
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'onFormEvent parse failed');
    }
    // 一次读盘完成「读当前位置 → 按动作算目标 → 只在真变化时写回」。
    // 原先是 find + moveTo：注册表被读两遍、JSON.parse 两遍，而且全在 updateForm
    // 之前的同步链路上跑完，卡片点一下箭头的等待主要就来自这里。
    // 取模上限只能在拿到 rec.name 之后才知道（课程卡 3 档 / 考试卡按场数），所以必须在回调里算。
    let view: number = 0;
    let page: number = 0;
    let size: FormSize = '2*2';
    let name: string = '';
    // 反色从注册表里带出来：这条路径（点卡片箭头 / 刷新）拿不到 wantParams，
    // 不带上就会把透明卡推成不透明底，用户看到的是「点一下卡片就变实了」
    let tc: string = '';
    const rec: FormRecord | null = FormStore.edit(this.context, formId, (r: FormRecord): boolean => {
      name = r.name === undefined ? '' : r.name;
      tc = r.tc === undefined ? '' : r.tc;
      size = this.sizeOfRec(r);
      const curView: number = r.view === undefined ? 0 : r.view;
      const curPage: number = r.page === undefined ? 0 : r.page;
      // 课程卡固定 3 档（今天/明天/下次有课日）；考试卡优先用卡片带上的场数，
      // 拿不到（老版本卡片、或还没数据）时用 0，由 buildFormData 用 view % examCount 兜底。
      const mod: number = name === CARD_CLASS_PREVIEW ? 3 : (itemCount > 0 ? itemCount : 0);
      let wantView: number = curView;
      let wantPage: number = curPage;
      if (action === 'pageNext' || action === 'pagePrev') {
        // 同一天课多于一屏：翻屏不换日期档，只动 page
        wantPage = FormStore.wrap(curPage + (action === 'pageNext' ? 1 : -1), pageTotal);
      } else if (action === 'pageJump' && jumpTo >= 0) {
        wantPage = FormStore.wrap(jumpTo, pageTotal);
      } else if (action === 'jump' && jumpTo >= 0) {
        wantView = FormStore.wrap(jumpTo, mod);
        wantPage = 0;
      } else if (action === 'toggle' || action === 'next') {
        wantView = FormStore.wrap(curView + 1, mod);
        wantPage = 0;
      } else if (action === 'prev') {
        wantView = FormStore.wrap(curView - 1, mod);
        wantPage = 0;
      } else {
        // refresh / 未知动作：位置不动，只重算 payload（不写盘）
        view = curView;
        page = curPage;
        return false;
      }
      // 换档时 page 归零：当天课程条数可能完全不同，留着旧页码会停在「第 3 屏」看空内容
      const dirty: boolean = wantView !== curView || wantPage !== curPage;
      r.view = wantView;
      r.page = wantPage;
      view = wantView;
      page = wantPage;
      return dirty;
    });
    if (rec === null) {
      // 注册表里没这张卡（刚被移除 / 首次点击）：绝对跳转还能尽力还原，
      // 相对翻档无从计算当前位置，从第一档开始；name 留空 = payload 走全量装配，不会白卡
      name = '';
      size = '2*2';
      view = action === 'jump' && jumpTo >= 0 ? jumpTo : 0;
      page = 0;
    }
    // 手动刷新：用户明确要求，别被 1.5s 节流挡掉（push 内部走 formProvider 直推，不受节流影响）
    // 外观从注册表记录里带出来：没有记录（卡片刚被移除）时用空外观，
    // 这样即使卡片还在渲染上一帧，也不会因为读不到配置而闪成默认配色
    this.push(formId, view, size, `event:${action}`, page, name, tc, this.apOfRec(rec));
  }

  /**
   * 系统语言 / 深浅色变化：卡片渲染进程不会重跑 T()，必须重推一次 payload，
   * 否则改系统语言后卡片文案仍是旧语言。
   */
  onConfigurationUpdate(newConfig: Configuration): void {
    this.ensureInit();
    try {
      I18n.init();
    } catch (e) {
      // 忽略：语言初始化失败时沿用旧文案
    }
    const forms: FormRecord[] = FormStore.list(this.context);
    for (let i: number = 0; i < forms.length; i++) {
      this.push(forms[i].id, this.viewOfRec(forms[i]), this.sizeOfRec(forms[i]), 'config',
        this.pageOfRec(forms[i]), this.nameOfRec(forms[i]), this.tcOfRec(forms[i]),
        this.apOfRec(forms[i]));
    }
  }

  onRemoveForm(formId: string): void {
    this.ensureInit();
    FormStore.remove(this.context, formId);
    hilog.info(DOMAIN, TAG, 'onRemoveForm %{public}s', formId);
  }
}
