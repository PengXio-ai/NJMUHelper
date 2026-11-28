/**
 * 统一提示出口（toast）。
 *
 * ── 为什么要有这一个类 ──
 * 全项目散着 200+ 处 `getUIContext().getPromptAction().showToast({ message })`，
 * 各处自定 duration、自拟文案，结果：
 *   · 同一个动作在不同页面说法不同（「已保存」/「保存成功」/「操作成功」）；
 *   · 失败提示只说「失败」，不说**哪个动作**失败，用户不知道下一步该干什么；
 *   · 连点 / 多路刷新并发时同一句提示叠着弹，屏幕上一串重复 toast；
 *   · duration 有的 1500 有的 3000，同一屏里"快的还没看清就没了、慢的挡视线"。
 *
 * 本类把三件事定死：**文案模板、显示时长、去重窗口**。
 *
 * ── 四档语义（不要新增第五档）──
 *   ok   已经发生且成功，用户无须行动   → 「已保存为图片」
 *   info 正在进行 / 中性说明            → 「正在生成图片…」
 *   warn 用户需要改一下才能继续          → 「请至少选择一个导出模块」
 *   fail 操作没做成，需要稍后重试        → 「导出失败，请稍后重试」
 *
 * 颜色/图标由系统 toast 统一渲染（HarmonyOS 的 toast 不带图标与配色参数），
 * 所以"样式统一"在这里体现为**时长与语义统一**；页内提示条另见 `OfflineBar` / `NetState`。
 *
 * ⚠ 提示文案一律走 `T()`，禁止在调用点拼英文/中文混排；带变量的用 `{0}` 占位。
 */
import { UIContext } from '@kit.ArkUI';
import { T } from './I18n';
import { LogStore } from './LogStore';

/** 语义等级（字符串常量而不是 enum：跨文件传参时 enum 会被 ArkTS 的严格类型检查卡住） */
export class NotifyLevel {
  static readonly OK: string = 'ok';
  static readonly INFO: string = 'info';
  static readonly WARN: string = 'warn';
  static readonly FAIL: string = 'fail';
}

export class Notify {
  /** info / ok 的展示时长：2s，够扫一眼又不挡内容 */
  static readonly MS_INFO: number = 2000;
  /** warn / fail 的展示时长：2.6s，失败要多留一点读的时间 */
  static readonly MS_WARN: number = 2600;
  /** 同一句文案的去重窗口：连点、多路刷新并发时只弹一次 */
  static readonly DEDUP_MS: number = 1600;

  private static lastMsg: string = '';
  private static lastAt: number = 0;

  /**
   * 底层出口。所有提示都必须经过这里，不要在页面里直接调 showToast。
   *
   * @param level 见 NotifyLevel；未知值按 info 处理（不抛错，提示失败不该再引发失败）
   */
  static show(ctx: UIContext, msg: string, level: string = NotifyLevel.INFO): void {
    const text: string = msg === undefined || msg === null ? '' : msg.trim();
    if (text.length === 0) {
      return;
    }
    const now: number = Date.now();
    if (text === Notify.lastMsg && now - Notify.lastAt < Notify.DEDUP_MS) {
      return;
    }
    Notify.lastMsg = text;
    Notify.lastAt = now;
    const ms: number = level === NotifyLevel.WARN || level === NotifyLevel.FAIL
      ? Notify.MS_WARN : Notify.MS_INFO;
    try {
      ctx.getPromptAction().showToast({ message: text, duration: ms });
    } catch (e) {
      // 提示本身失败不能升级成崩溃：记日志即可（用户少看到一句提示，功能不受影响）
      LogStore.log('提示', level, 'toast 失败', LogStore.errorOf(e as Object));
    }
  }

  /** 成功：只说「做了什么」，不加"成功"二字（中文里"已保存"本身即完成态） */
  static ok(ctx: UIContext, msg: string): void {
    Notify.show(ctx, msg, NotifyLevel.OK);
  }

  /** 进行中 / 中性说明（带省略号的句子归这里） */
  static info(ctx: UIContext, msg: string): void {
    Notify.show(ctx, msg, NotifyLevel.INFO);
  }

  /** 需要用户改一下才能继续（漏选、未填、条件不满足） */
  static warn(ctx: UIContext, msg: string): void {
    Notify.show(ctx, msg, NotifyLevel.WARN);
  }

  /**
   * 失败：统一「<动作>失败，请稍后重试」。
   *
   * 调用点只传动作名（「导出」「保存课表」），不自己拼整句 —— 否则各页会写出
   * 「导出失败」「导出图片失败」「图片导出未成功」三种说法。
   */
  static fail(ctx: UIContext, action: string): void {
    Notify.show(ctx, T('{0}失败，请稍后重试', action), NotifyLevel.FAIL);
  }
}
