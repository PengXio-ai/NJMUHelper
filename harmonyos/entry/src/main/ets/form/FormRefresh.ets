/**
 * 卡片刷新（FormRefresh）—— 应用内数据变了，让桌面卡片立刻跟上
 *
 * 之前的问题：全工程只有 EntryFormAbility 调 formProvider，App 侧从不推卡。
 * 结果用户下拉刷新课表/成绩后，桌面卡片最长要等 30 分钟（setFormNextRefreshTime）才变。
 *
 * 做法：App 进程读 FormStore 的 formId 注册表，自己算 payload（buildFormData）再 updateForm。
 * 卡片进程完全不参与，因此不受两个进程 Preferences 快照不一致的影响。
 *
 * 三层兜底：① 失败 300ms 后重试一次；② 失败也不抛给调用方；③ 仍失败由 30 分钟定时刷新兜住。
 * 约定：调用方一律 fire-and-forget（`FormRefresh.refreshAll('xxx').catch(() => {})`），
 *      卡片刷新失败绝不能影响应用主流程。
 */
import { common } from '@kit.AbilityKit';
import { formBindingData, formProvider } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DataStore } from '../common/DataStore';
import { FormStore, FormRecord } from './FormStore';
import { buildFormData, nextRefreshMinutes } from './FormDataBuilder';
import { FormAppearance, FormPayload, FormValue, NO_APPEARANCE, ResolvedAppearance,
  resolveAppearance, toPayloadMap } from './FormModel';

const TAG: string = 'FormRefresh';
const DOMAIN: number = 0xFF00;
/** 节流窗口：连续触发（下拉刷新 + 广播回调）只推一次 */
const THROTTLE_MS: number = 1500;

export class FormRefresh {
  private static ctx: common.Context | null = null;
  private static lastAt: number = 0;
  private static lastResult: string = '';
  /**
   * 被节流挡下的那次刷新挂在哪儿。
   *
   * 以前节流命中就 `return` 静默丢弃。真实场景：进考试页会触发一次数据刷新，
   * 用户紧接着点「用作倒计时」—— 这一次正好落在 1.5s 窗口里被吃掉，
   * 表现就是「在应用里换了倒计时考试，桌面卡片没变」，得再点一次或等半小时。
   * 现在改成：窗口末尾补推一次，用户的显式操作一定落得了地。
   */
  private static pendingReason: string = '';
  private static pendingTimer: number = -1;

  /** EntryAbility.onCreate 注入 Context（其余调用点无需关心） */
  static attach(ctx: common.Context): void {
    FormRefresh.ctx = ctx;
    try {
      DataStore.init(ctx);
    } catch (e) {
      // 已初始化过则忽略
    }
  }

  /** 最近一次刷新结果（卡片管理页用来给用户反馈） */
  static result(): string {
    return FormRefresh.lastResult;
  }

  /** 应用内深色开关优先，其次跟随系统 */
  static isDark(): boolean {
    try {
      if (DataStore.hasDarkSetting()) {
        return DataStore.isDarkOn();
      }
    } catch (e) {
      // 未初始化时按系统值
    }
    return AppStorage.get<boolean>('isDarkMode') ?? false;
  }

  /** 当前桌面上的卡片数量（0 表示没添加过，无需推） */
  static count(): number {
    const ctx: common.Context | null = FormRefresh.ctx;
    return ctx === null ? 0 : FormStore.list(ctx).length;
  }

  /**
   * 节流命中时排一次「补推」：等窗口过去立刻真推一次（force），
   * 多次命中只保留最后一次的原因，避免连点攒出一串重复推送。
   */
  private static armCatchUp(reason: string, waitMs: number): void {
    FormRefresh.pendingReason = reason;
    if (FormRefresh.pendingTimer >= 0) {
      return;
    }
    const delay: number = waitMs > 0 ? waitMs + 40 : THROTTLE_MS;
    FormRefresh.pendingTimer = setTimeout(() => {
      FormRefresh.pendingTimer = -1;
      const why: string = FormRefresh.pendingReason.length > 0 ? FormRefresh.pendingReason : 'catch-up';
      FormRefresh.pendingReason = '';
      FormRefresh.lastAt = 0;
      FormRefresh.refreshAll(`${why}:late`, true).catch((_: Object) => {
      });
    }, delay);
  }

  /**
   * 撤掉还没触发的补推。
   *
   * 场景：用户的操作落在节流窗口里 → 排了一次补推；紧接着（force 的）显式刷新把数据真推了一遍。
   * 此时补推已无意义，不清掉就会在窗口末尾再推一次完全相同的数据（白跑一轮 IPC）。
   */
  private static clearCatchUp(): void {
    if (FormRefresh.pendingTimer >= 0) {
      clearTimeout(FormRefresh.pendingTimer);
      FormRefresh.pendingTimer = -1;
    }
    FormRefresh.pendingReason = '';
  }

  /**
   * 推送全部卡片。
   * @param reason 触发原因（只用于日志）
   * @param force  跳过节流（用户手动点「立即刷新」时必须真刷新，不能回放上一次的结果）
   */
  static async refreshAll(reason: string, force: boolean = false): Promise<void> {
    const ctx: common.Context | null = FormRefresh.ctx;
    if (ctx === null) {
      return;
    }
    const now: number = Date.now();
    if (!force && now - FormRefresh.lastAt < THROTTLE_MS) {
      FormRefresh.armCatchUp(reason, THROTTLE_MS - (now - FormRefresh.lastAt));
      return;
    }
    // 走到这里说明这一轮真的会推：把之前排的补推撤掉，避免同一份数据推两遍
    FormRefresh.clearCatchUp();
    FormRefresh.lastAt = now;
    try {
      const list: FormRecord[] = FormStore.list(ctx);
      if (list.length === 0) {
        FormRefresh.lastResult = 'none';
        return;
      }
      // 先把新数据落盘：卡片进程 onUpdateForm 自己算时读到的才是新值
      DataStore.flushNow();
      // 续订间隔按上下课边界算一次（所有卡片共用；卡片进程可能已被回收，
      // 续订链不能只靠 EntryFormAbility 自己维持，否则断了就只能等用户手动刷新）
      let armMins: number = 30;
      try {
        armMins = nextRefreshMinutes();
      } catch (e) {
        armMins = 30;
      }
      // 并行推：多张卡时各卡的 updateForm 是独立 IPC，串行 await 等于把延迟累加。
      // 配合 buildFormData 的按卡裁剪（每张卡只装配自己那几个字段），卡片多的桌面也能一次推完。
      const dark: boolean = FormRefresh.isDark();
      const jobs: Promise<boolean>[] = [];
      for (let i: number = 0; i < list.length; i++) {
        jobs.push(FormRefresh.pushOne(list[i], dark, armMins));
      }
      const results: boolean[] = await Promise.all(jobs);
      let ok: number = 0;
      for (let i: number = 0; i < results.length; i++) {
        if (results[i]) {
          ok++;
        }
      }
      FormRefresh.lastResult = `${ok}/${list.length}`;
      hilog.info(DOMAIN, TAG, 'refresh(%{public}s) %{public}s', reason, FormRefresh.lastResult);
      if (ok === 0) {
        // 一张都没成功：卡片服务可能刚被拉起，稍后重试一次
        setTimeout(() => {
          FormRefresh.lastAt = 0;
          FormRefresh.refreshAll(`${reason}-retry`).catch((_: Object) => {
          });
        }, 300);
      }
    } catch (e) {
      FormRefresh.lastResult = 'fail';
      hilog.warn(DOMAIN, TAG, 'refresh(%{public}s) skipped: %{public}s', reason, JSON.stringify(e));
    }
  }

  /** 推一张卡（独立 try/catch：一张失败不影响其它卡），返回是否成功 */
  private static async pushOne(r: FormRecord, dark: boolean, armMins: number): Promise<boolean> {
    const size: string = r.size !== undefined && r.size.length > 0 ? r.size : '2*2';
    const page: number = r.page === undefined ? 0 : r.page;
    try {
      // 外观与 EntryFormAbility 走同一个解析入口：否则会出现「应用内改完是深蓝、
      // 等系统定时刷新一次又变回白卡」这种两个进程口径分叉的问题。
      const ap: FormAppearance = r.ap === undefined || r.ap === null ? NO_APPEARANCE : r.ap;
      const look: ResolvedAppearance = resolveAppearance(r.name, ap, r.tc === undefined ? '' : r.tc);
      const payload: FormPayload = buildFormData({
        view: r.view, page: page, size: size, isDark: dark,
        // 按卡裁剪：考试卡不算课表、课程卡不算成绩，这是「点一下多久看到变化」的主要开销
        cardName: r.name, textColor: look.textColor, cardBg: look.bg, solid: look.solid
      });
      // 注意：必须转纯对象再下发（类实例在部分系统版本会丢字段 → 卡片白屏）
      const data: Record<string, FormValue> = toPayloadMap(payload);
      await formProvider.updateForm(r.id, formBindingData.createFormBindingData(data));
      // setFormNextRefreshTime 是一次性的：每次推完都重排，卡片才会自动跟上课程变化
      formProvider.setFormNextRefreshTime(r.id, armMins).catch((_: Error) => {
      });
      return true;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'updateForm %{public}s failed: %{public}s', r.name, JSON.stringify(e));
      // 推失败也续订，避免这张卡片彻底失去自动刷新
      formProvider.setFormNextRefreshTime(r.id, 5).catch((_: Error) => {
      });
      return false;
    }
  }
}
