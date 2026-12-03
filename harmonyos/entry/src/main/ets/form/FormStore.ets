/**
 * 卡片注册表（FormStore）—— 记录「桌面上到底有哪些卡片」
 *
 * 为什么用文件而不是 Preferences：
 *  FormExtensionAbility 与 UIAbility 是**两个进程**，各自的 preferences 实例持有独立内存快照。
 *  卡片进程 onAddForm 写入的新 formId，App 进程 getSync 读不到（反之亦然），
 *  所以 formId 注册表必须落在应用沙箱文件（filesDir/forms/registry.json），进程间立即可见。
 *
 * 记录里带 view（课程预告卡的今天/明天/下次有课日）与 size（2*2 / 2*4 / 4*4），
 * 这样「切一张卡不会带动另一张」「App 侧推卡也知道用哪种版式」。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
// 外观接口定义在 FormModel（契约层，两个进程都引它），这里只引用不重复声明
import { FormAppearance, NO_APPEARANCE } from './FormModel';

export interface FormRecord {
  /** formId（系统分配，字符串化数字） */
  id: string;
  /** class_preview_2x2 / weekly_grid_4x4 … */
  name: string;
  /** 2*2 / 2*4 / 4*4 */
  size: string;
  /** 课程预告卡的轮播视图 0/1/2（今天/明天/下次有课日；其它卡恒 0） */
  view: number;
  /**
   * 课程预告卡的「第几屏」：一天课多于一屏（2*2 两条、2*4 四条）时靠它翻页看下面的课。
   * 老版本注册表里没有这个字段 → 读出来是 undefined，一律按 0 处理（见 EntryFormAbility.pageOfRec）。
   */
  page?: number;
  /**
   * 系统下发的反色主文字色（背板透明卡片用，`HOST_BG_INVERSE_COLOR_KEY` 的 mTextColor）。
   *
   * 必须落盘：反色只在 onAddForm / onUpdateForm 的 wantParams 里来，
   * 而 onFormEvent（点卡片箭头）、onConfigurationUpdate（切语言）、onChangeFormVisibility
   * （卡片重新可见）这些高频路径**拿不到 wantParams**。
   * 只存内存的话，进程被回收后卡片会退回不透明底，用户看到的是"卡片突然不透明了"。
   * 空/缺省 = 没下发过 ⇒ 卡片页保持不透明卡底（安全方向）。
   */
  tc?: string;
  /**
   * 用户自定义外观（2.10.43 新增；缺省 = 全部用默认配色）。
   *
   * 为什么放在注册表而不是 Preferences：卡片渲染进程要读它，而两个进程的
   * Preferences 内存快照互不可见（见文件头）。registry.json 是两个进程都读的同一个文件，
   * App 侧改完下一个 onUpdateForm 就能读到，不需要额外的"推送配置"协议。
   */
  ap?: FormAppearance;
  addedAt: number;
}

export class FormStore {
  private static readonly DIR: string = 'forms';
  private static readonly FILE: string = 'registry.json';

  /** 卡片名（与 module.json5 / CardManagePage 的 name 必须一致，集中一处免得改漏） */
  static readonly NAME_EXAM: string = 'exam_countdown_2x2';
  static readonly NAME_CLASS: string = 'class_preview_2x2';

  private static dir(ctx: common.Context): string {
    return `${ctx.filesDir}/${FormStore.DIR}`;
  }

  private static path(ctx: common.Context): string {
    return `${FormStore.dir(ctx)}/${FormStore.FILE}`;
  }

  /** 读全部记录（文件缺失/损坏返回空数组，绝不抛异常） */
  static list(ctx: common.Context): FormRecord[] {
    const direct: FormRecord[] | null = FormStore.readFile(FormStore.path(ctx));
    if (direct !== null) {
      return direct;
    }
    // 主文件损坏（写入中途被系统杀进程）→ 回退上一次成功写入的备份，
    // 否则「已添加卡片」会突然变 0，App 侧再也不推卡（卡片看着像「不显示」）
    const bak: FormRecord[] | null = FormStore.readFile(`${FormStore.path(ctx)}.bak`);
    return bak === null ? [] : bak;
  }

  private static readFile(path: string): FormRecord[] | null {
    try {
      if (!fileIo.accessSync(path)) {
        return null;
      }
      const text: string = fileIo.readTextSync(path);
      if (text.length === 0) {
        return null;
      }
      const arr: FormRecord[] = JSON.parse(text) as FormRecord[];
      return Array.isArray(arr) ? arr : null;
    } catch (e) {
      return null;
    }
  }

  /** 按 formId 找记录（找不到返回 null） */
  static find(ctx: common.Context, id: string): FormRecord | null {
    const list: FormRecord[] = FormStore.list(ctx);
    for (let i: number = 0; i < list.length; i++) {
      if (list[i].id === id) {
        return list[i];
      }
    }
    return null;
  }

  /**
   * 写注册表：先写临时文件 + fsync，再改名覆盖，并留一份 .bak。
   * 直接覆盖写有两个坑：① 写到一半进程被杀 → JSON 半截，下次读取解析失败；
   * ② rename 在同一文件系统内是原子的，读到的永远是完整文件。
   */
  private static write(ctx: common.Context, list: FormRecord[], strong: boolean = true): void {
    try {
      const dir: string = FormStore.dir(ctx);
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir);
      }
      const target: string = FormStore.path(ctx);
      const tmp: string = `${target}.tmp`;
      const text: string = JSON.stringify(list);
      const f: fileIo.File = fileIo.openSync(tmp,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.READ_WRITE);
      fileIo.writeSync(f.fd, text);
      // strong=false：翻页位置这类「丢了也只是回到第一档」的写入不做 fsync。
      // rename 本身已经保证不会读到半截文件，fsync 只是防掉电丢内容；
      // 而它是这条链上最贵的一步（每次点卡片箭头都白等一次刷盘）。
      if (strong) {
        try {
          fileIo.fsyncSync(f.fd);
        } catch (e) {
          // fsync 不支持时忽略：rename 仍能保证「不出现半截文件」
        }
      }
      fileIo.closeSync(f);
      // 覆盖前把旧文件留成备份（失败也无所谓，下次写入会再试）
      try {
        if (fileIo.accessSync(target)) {
          fileIo.copyFileSync(target, `${target}.bak`);
        }
      } catch (e) {
        // 备份失败不影响主流程
      }
      fileIo.renameSync(tmp, target);
    } catch (e) {
      // 写失败不影响卡片本身（只是 App 侧推卡会少记录）
    }
  }

  /** 新增或更新一条记录 */
  static upsert(ctx: common.Context, rec: FormRecord): void {
    const list: FormRecord[] = FormStore.list(ctx);
    let hit: boolean = false;
    for (let i: number = 0; i < list.length; i++) {
      if (list[i].id === rec.id) {
        list[i] = rec;
        hit = true;
        break;
      }
    }
    if (!hit) {
      list.push(rec);
    }
    FormStore.write(ctx, list);
  }

  /** 删除记录（卡片被移除时调用） */
  static remove(ctx: common.Context, id: string): void {
    const list: FormRecord[] = FormStore.list(ctx);
    const keep: FormRecord[] = [];
    for (let i: number = 0; i < list.length; i++) {
      if (list[i].id !== id) {
        keep.push(list[i]);
      }
    }
    if (keep.length !== list.length) {
      FormStore.write(ctx, keep);
    }
  }

  /** 读某张卡的外观（没设过返回全空串 = 用默认配色） */
  static appearanceOf(ctx: common.Context, id: string): FormAppearance {
    const rec: FormRecord | null = FormStore.find(ctx, id);
    if (rec === null || rec.ap === undefined || rec.ap === null) {
      return { bg: '', fg: '' };
    }
    return { bg: rec.ap.bg ?? '', fg: rec.ap.fg ?? '' };
  }

  /**
   * 写某张卡的外观。
   *
   * 只覆盖 `ap` 一个字段，其余（view / page / size / tc）原样保留 ——
   * 走整条 `upsert` 的话，改个颜色会顺手把用户当前翻到的日期档与屏位重置回第一屏。
   *
   * ⚠ 必须 **strong=true**（fsync）：翻页位置丢了最多回到第一档，而外观是用户
   *   一步步调色挑出来的显式选择，丢一次就是"我明明改过，怎么又变回去了"。
   *   这也是 2.10.44「调整外观无效」的一个隐形来源 —— 写完立刻被系统杀进程，
   *   rename 没落盘，下一次读注册表还是旧值。
   *
   * @returns 是否真的写进了注册表（找不到这条记录 / 值没变化都为 false）
   */
  static setAppearance(ctx: common.Context, id: string, ap: FormAppearance): boolean {
    let hit: boolean = false;
    const rec: FormRecord | null = FormStore.edit(ctx, id, (r: FormRecord): boolean => {
      hit = true;
      const cur: FormAppearance = r.ap === undefined || r.ap === null
        ? NO_APPEARANCE : r.ap;
      // 值没变就不写盘（用户点进来又原样保存是最常见的操作）
      if ((cur.bg ?? '') === ap.bg && (cur.fg ?? '') === ap.fg) {
        return false;
      }
      r.ap = { bg: ap.bg, fg: ap.fg };
      return true;
    }, true);
    return rec !== null && hit;
  }

  /**
   * 回读校验：注册表里这张卡的外观是否已经是 `ap`。
   *
   * 有了它，保存流程才敢说"改完了" —— 原先 `setAppearance` 内部把写盘异常吞掉，
   * 页面只能凭「没抛错」推断成功，于是写失败时用户照样看到「已保存」，
   * 桌面却一点没变（2.10.44 用户报的"调整外观无效"）。
   */
  static appearanceIs(ctx: common.Context, id: string, ap: FormAppearance): boolean {
    const cur: FormAppearance = FormStore.appearanceOf(ctx, id);
    return (cur.bg ?? '') === (ap.bg ?? '') && (cur.fg ?? '') === (ap.fg ?? '');
  }

  /**
   * 把任意整数夹进 [0, mod)；mod<=0 时只做非负钳制。
   * 卡片侧的 view/page 都会被「负一下再取模」搞成负数，统一走这里，别各写一遍。
   */
  static wrap(v: number, mod: number): number {
    const n: number = Math.floor(v);
    if (mod <= 0) {
      return n < 0 ? 0 : n;
    }
    return ((n % mod) + mod) % mod;
  }

  /**
   * 读一次盘 → 交给调用方改 → 只在真变化时写一次盘，返回改完的记录（找不到返回 null）。
   *
   * 为什么需要它：`onFormEvent` 原先先 `find`（读盘 + JSON.parse 整个注册表）拿到当前
   * view/page，再 `moveTo`（又读一次盘）落盘 —— 卡片上点一下箭头，这份同步 IO 要跑两遍，
   * 跑完才开始装配 payload 推送。改成「一次读盘、回调里算、一次写盘」后少掉一整次反序列化，
   * 而这段代码全在 `updateForm` 之前同步执行，省下的时间直接体现在「点了多久有反应」。
   *
   * 回调直接改 rec 的字段并返回「是否真的变了」：返回 false 就不写盘
   * （考试卡只有一场时 view 恒为 0，点箭头不该产生一次落盘）。
   *
   * @param strong 是否 fsync。翻页位置这类「丢了只是回到第一档」的写入传 false（默认）；
   *   用户显式改的外观传 true —— 见 {@link setAppearance}。
   */
  static edit(ctx: common.Context, id: string, fn: (rec: FormRecord) => boolean,
    strong: boolean = false): FormRecord | null {
    const list: FormRecord[] = FormStore.list(ctx);
    for (let i: number = 0; i < list.length; i++) {
      const rec: FormRecord = list[i];
      if (rec.id !== id) {
        continue;
      }
      let dirty: boolean = false;
      try {
        dirty = fn(rec);
      } catch (e) {
        // 回调算炸了就当没改过：宁可位置不动，也别把注册表写坏
        return rec;
      }
      if (dirty) {
        // strong 默认 false：翻页位置掉了最多回到第一档，不值得每次点击都刷盘
        FormStore.write(ctx, list, strong);
      }
      return rec;
    }
    return null;
  }

  /**
   * 一次性更新「第几档 + 第几屏」，只读一次盘、只在真变化时写一次盘。
   *
   * 原来 onFormEvent 里 setView + setPage 各调一次：读文件 2 次 + 写文件 2 次，
   * 而每次 write 还带 fsync、旧文件备份拷贝和 rename —— 卡片点一下箭头，
   * 这一串同步 IO 全跑完才开始装配 payload 推送，体感就是「点了要愣一下」。
   *
   * 值没变时直接返回、不写盘：考试卡只有一场时 mod=1，view 恒为 0，
   * 点箭头（其实点不到）或刷新都不该产生一次落盘。
   *
   * ⚠ 调用方必须**先** `find` 一次才能算出 wantView（取模上限要按 rec.name 区分），
   * 于是这条路一共读两遍盘。新代码一律用 {@link FormStore.edit}（一次读盘）。
   *
   * @param viewMod >0 时按此取模；<=0 时只做非负钳制
   * @param pageMod 同上（课程卡的屏数）
   * @returns 更新后的记录（调用方据此拿 size/name，省掉再 find 一次）；找不到返回 null
   */
  static moveTo(ctx: common.Context, id: string, view: number, viewMod: number,
    page: number, pageMod: number): FormRecord | null {
    const list: FormRecord[] = FormStore.list(ctx);
    for (let i: number = 0; i < list.length; i++) {
      const rec: FormRecord = list[i];
      if (rec.id !== id) {
        continue;
      }
      const nv: number = viewMod > 0
        ? ((Math.floor(view) % viewMod) + viewMod) % viewMod
        : Math.max(0, Math.floor(view));
      const np: number = pageMod > 0
        ? ((Math.floor(page) % pageMod) + pageMod) % pageMod
        : Math.max(0, Math.floor(page));
      const curView: number = rec.view === undefined ? 0 : rec.view;
      const curPage: number = rec.page === undefined ? 0 : rec.page;
      if (nv === curView && np === curPage) {
        return rec;
      }
      rec.view = nv;
      rec.page = np;
      // strong=false：翻页位置掉了最多回到第一档，不值得每次点击都刷盘
      FormStore.write(ctx, list, false);
      return rec;
    }
    return null;
  }

  /**
   * 更新某张卡的轮播位置，返回归一化后的值。
   * @param mod 取值上限：课程预告卡是 3（今天/明天/下次有课日）；
   *            考试卡传 0 = 不在这里取模（场数由 FormDataBuilder 现场算，Ability 不可能知道），
   *            交给 buildFormData 用 `view % examCount` 归一化。
   */
  static setView(ctx: common.Context, id: string, view: number, mod: number = 3): number {
    const v: number = Math.floor(view);
    const next: number = mod > 0 ? ((v % mod) + mod) % mod : (v < 0 ? 0 : v);
    const list: FormRecord[] = FormStore.list(ctx);
    for (let i: number = 0; i < list.length; i++) {
      if (list[i].id === id) {
        list[i].view = next;
        FormStore.write(ctx, list);
        return next;
      }
    }
    return next;
  }

  /**
   * 更新某张卡片的「第几屏」（课程预告卡一天课超过一屏时翻页）。
   * 与 setView 分开存：view 是日期档（今天/明天/下次有课日），page 是当天课程的分屏，
   * 两个维度互不干扰 —— 合成一个数字会出现「换日期后页码串味」。
   * @param mod 屏数（由卡片按当前尺寸算好带上来）；<=0 时只做非负钳制
   */
  static setPage(ctx: common.Context, id: string, page: number, mod: number): number {
    const v: number = Math.floor(page);
    const next: number = mod > 0 ? ((v % mod) + mod) % mod : (v < 0 ? 0 : v);
    const list: FormRecord[] = FormStore.list(ctx);
    for (let i: number = 0; i < list.length; i++) {
      if (list[i].id === id) {
        list[i].page = next;
        FormStore.write(ctx, list);
        return next;
      }
    }
    return next;
  }

  /**
   * 把某一类卡片的翻页位置全部归零。
   *
   * 用在「用户在应用里主动选了某场考试」这种场景：此时该场会被 FormDataBuilder
   * unshift 到待考列表最前，view=0 正好指向它；但卡片记录里可能还留着上次翻到的
   * 3、5 之类的值，不归零的话用户选完看一眼卡片还是别的场，会以为「选了没用」。
   * @returns 实际被改写的卡片数量（0 表示无需写盘）
   */
  static resetViewOfName(ctx: common.Context, name: string): number {
    const list: FormRecord[] = FormStore.list(ctx);
    let changed: number = 0;
    for (let i: number = 0; i < list.length; i++) {
      let dirty: boolean = false;
      if (list[i].name === name && list[i].view !== 0) {
        list[i].view = 0;
        dirty = true;
      }
      // 分屏页也一起归零：换了日期档，当天课程条数变了，旧的页码没有意义
      if (list[i].name === name && list[i].page !== undefined && list[i].page !== 0) {
        list[i].page = 0;
        dirty = true;
      }
      if (dirty) {
        changed++;
      }
    }
    if (changed > 0) {
      FormStore.write(ctx, list);
    }
    return changed;
  }
}
