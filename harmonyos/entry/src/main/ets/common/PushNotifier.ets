/**
 * 通知发送（系统通知）
 *
 * 能力事实：
 *  - notificationManager.publish 在"通知权限未授予"时**静默失败**（不抛异常），
 *    因此每次发送前用 isNotificationEnabledSync() 预检，失败写日志而非误以为成功；
 *  - 通知槽（Slot）需要在首次发送前创建，否则部分机型会落到默认槽（无声音/无横幅）；
 *  - 点击跳转用 wantAgent，参数与桌面卡片一致走 want.parameters.open，
 *    由 EntryAbility 透传到 AppState.openPageRequest。
 */
import { notificationManager } from '@kit.NotificationKit';
import { wantAgent, WantAgent } from '@kit.AbilityKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LogStore } from './LogStore';
import { BUNDLE_NAME } from './AppIdentity';
import { NotifyPayload, NotifyLevel } from '../model/NotifyModels';

export class PushNotifier {
  /** 通知槽类型：服务信息（课程/成绩这类"通知型"消息） */
  static readonly SLOT_SERVICE: notificationManager.SlotType = notificationManager.SlotType.SERVICE_INFORMATION;
  /**
   * 静默槽：内容资讯 = LEVEL_MIN（只有通知中心图标，无横幅、无铃声）。
   *
   * 为什么要单独一个槽：本 SDK 的 `addSlot` 只接受 `SlotType`，**不能自定义 SlotLevel**，
   * 所以"降低打扰"唯一可控的手段就是**换槽**。SlotType → SlotLevel 是固定映射：
   *   SERVICE_INFORMATION = LEVEL_HIGH（横幅 + 响铃）
   *   CONTENT_INFORMATION = LEVEL_MIN（无声无横幅，只在通知中心）
   * 改前所有通知（含"上课中"常驻卡片、实况窗降级、刷新状态）全走 SERVICE_INFORMATION，
   * 等于每条都弹横幅响铃 —— 一上午四节课就弹四次，这正是"无效打扰"的来源。
   */
  static readonly SLOT_SILENT: notificationManager.SlotType = notificationManager.SlotType.CONTENT_INFORMATION;
  /** 通知 id 分配段：避免与代理提醒的 notificationId 冲突 */
  static readonly ID_BASE_SCORE: number = 1001;
  static readonly ID_BASE_NOTICE: number = 1101;
  static readonly ID_BASE_EXAM: number = 1201;
  static readonly ID_BASE_SESSION: number = 1301;
  static readonly ID_BASE_CLASS_ONGOING: number = 1401;

  private static slotReady: boolean = false;
  private static silentSlotReady: boolean = false;

  /** 等级 → 槽类型（见 NotifyPayload.level 的映射说明） */
  static slotOf(level: NotifyLevel | undefined): notificationManager.SlotType {
    return level === NotifyLevel.SILENT ? PushNotifier.SLOT_SILENT : PushNotifier.SLOT_SERVICE;
  }

  /** 创建通知槽（幂等；失败不阻断，publish 会回落默认槽） */
  static async ensureSlot(): Promise<void> {
    if (PushNotifier.slotReady) {
      return;
    }
    try {
      // ⚠ 本 SDK 的 `addSlot` 只接受 `SlotType`，没有 `{ type, name, description, level }` 那个重载
      //   （写成对象字面量会编译失败：Argument of type '{...}' is not assignable to parameter of type 'SlotType'）。
      //   因此**通知渠道的级别由 SlotType 固定决定，应用改不了** —— 想降打扰就换槽（SILENT 槽见下）。
      await notificationManager.addSlot(PushNotifier.SLOT_SERVICE);
      PushNotifier.slotReady = true;
    } catch (e) {
      LogStore.log('通知', '建槽', '失败', LogStore.errorOf(e as Object));
    }
  }

  /** 创建静默槽（只在真的要用时建，避免给从不用静默通知的用户平添一个渠道）
   *
   * @returns 槽是否可用。**失败必须让调用方知道**：静默槽建不出来时若仍按
   *          `CONTENT_INFORMATION` 发，部分设备会把通知投进一个不存在的渠道而静默丢弃
   *          —— 用户那边就是"这条提醒压根没来"，比"响了一声"严重得多。
   *          所以失败返回 false，由 `push()` 回落到服务槽（宁可响一次，不可漏一条）。
   */
  static async ensureSilentSlot(): Promise<boolean> {
    if (PushNotifier.silentSlotReady) {
      return true;
    }
    try {
      await notificationManager.addSlot(PushNotifier.SLOT_SILENT);
      PushNotifier.silentSlotReady = true;
      return true;
    } catch (e) {
      LogStore.log('通知', '建静默槽', '失败（回落服务槽）', LogStore.errorOf(e as Object));
      return false;
    }
  }

  /** 通知权限是否已授予（同步，避免 await 打乱调用节奏） */
  static enabled(): boolean {
    try {
      return notificationManager.isNotificationEnabledSync();
    } catch (e) {
      return false;
    }
  }

  /** 申请通知权限（必须在 UIAbility 上下文调用，只在设置页/前台触发） */
  static async requestPermission(context: common.UIAbilityContext): Promise<boolean> {
    if (PushNotifier.enabled()) {
      return true;
    }
    try {
      await notificationManager.requestEnableNotification(context);
      return PushNotifier.enabled();
    } catch (e) {
      LogStore.log('通知', '申请权限', '失败', LogStore.errorOf(e as Object));
      return false;
    }
  }

  /**
   * 构造点击跳转（open = score / notice / schedule / home）。
   *
   * requestCode 必须按跳转目标区分：系统按 requestCode 复用同一个 WantAgent，
   * 固定 0 会让「成绩通知」和「课程通知」拿到同一个实例，点哪条都跳到同一个页面。
   */
  private static async clickAgent(open: string): Promise<WantAgent | undefined> {
    const code: number = PushNotifier.codeOf(open);
    try {
      return await wantAgent.getWantAgent({
        wants: [{
          bundleName: BUNDLE_NAME,
          abilityName: 'EntryAbility',
          parameters: { 'open': open }
        }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: code,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
    } catch (e) {
      return undefined;
    }
  }

  /** 跳转目标 → 稳定的 requestCode（1~9999，避免与代理提醒冲突用正数小段） */
  private static codeOf(open: string): number {
    let hash: number = 7;
    const key: string = open.length > 0 ? open : 'home';
    for (let i: number = 0; i < key.length; i++) {
      hash = ((hash << 5) + hash + key.charCodeAt(i)) & 0x7FFFFFFF;
    }
    return hash % 9000 + 1;
  }

  /**
   * 发送一条通知。返回是否真正发出（权限关闭/异常时返回 false）。
   * 注意：不要在后台任务里申请权限，只发。
   */
  static async push(payload: NotifyPayload): Promise<boolean> {
    if (!PushNotifier.enabled()) {
      LogStore.log('通知', '发送', '跳过（未授权）', payload.group);
      return false;
    }
    // 槽必须建成功才能发：静默槽建不出来时回落服务槽，
    // 否则通知会投进一个不存在的渠道被系统静默丢弃（用户看到的是"提醒根本没来"）。
    let slot: notificationManager.SlotType = PushNotifier.slotOf(payload.level);
    if (slot === PushNotifier.SLOT_SILENT) {
      const ok: boolean = await PushNotifier.ensureSilentSlot();
      if (!ok) {
        slot = PushNotifier.SLOT_SERVICE;
      }
    } else {
      await PushNotifier.ensureSlot();
    }
    try {
      const agent: WantAgent | undefined = await PushNotifier.clickAgent(payload.open);
      // 长文案用「长文本」样式：合并多条（等 N 项）时默认两行会被截断
      const content: notificationManager.NotificationContent = {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: payload.title,
          text: payload.text
        }
      };
      if (payload.text.length > 36) {
        content.notificationContentType = notificationManager.ContentType.NOTIFICATION_CONTENT_LONG_TEXT;
        content.longText = {
          title: payload.title,
          text: payload.text,
          expandedTitle: payload.title,
          longText: payload.text,
          briefText: payload.text
        };
      }
      const req: notificationManager.NotificationRequest = {
        id: payload.id,
        notificationSlotType: slot,
        content: content,
        // 同一 id 的重复推送（如常驻的「上课中」刷新）不重复响铃/震动
        isAlertOnce: true,
        groupName: `njmu_${payload.group}`,
        tapDismissed: true,
        wantAgent: agent
      };
      if (payload.ongoing === true) {
        req.isOngoing = true;
        req.isUnremovable = false;
      }
      if (payload.autoDeletedTime !== undefined && payload.autoDeletedTime > 0) {
        // 已过期的时间戳会被系统直接拒收（1600009），至少留 3 秒
        req.autoDeletedTime = Math.max(payload.autoDeletedTime, Date.now() + 3000);
      }
      await notificationManager.publish(req);
      LogStore.log('通知', '发送', '成功',
        `${payload.group}#${payload.id} [${payload.level ?? NotifyLevel.NORMAL}] ${payload.title}`);
      return true;
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      LogStore.log('通知', '发送', '失败', `${err.code ?? ''} ${err.message ?? LogStore.errorOf(e as Object)}`);
      return false;
    }
  }

  /** 合并发送：同一事件多条时只发一条，避免刷屏（>max 折叠为"等 N 项"） */
  static async pushMerged(baseId: number, group: string, title: string,
    items: string[], open: string, max: number = 5, level?: NotifyLevel): Promise<boolean> {
    if (items.length === 0) {
      return false;
    }
    let text: string = '';
    if (items.length <= max) {
      text = items.join('、');
    } else {
      text = `${items.slice(0, max).join('、')} 等 ${items.length} 项`;
    }
    return PushNotifier.push({ id: baseId, group, title, text, open, level });
  }

  /** 撤销某条通知 */
  static async cancel(id: number): Promise<void> {
    try {
      await notificationManager.cancel(id);
    } catch (e) {
      // 通知不存在时忽略
    }
  }

  /** 撤销某分组下的通知（按 id 段） */
  static async cancelRange(baseId: number, count: number): Promise<void> {
    for (let i: number = 0; i < count; i++) {
      await PushNotifier.cancel(baseId + i);
    }
  }

  /** 清空本应用全部通知（退出登录/清数据；代理提醒不受影响，由 ReminderGateway 负责） */
  static async cancelAll(): Promise<void> {
    try {
      await notificationManager.cancelAll();
      LogStore.log('通知', '清空', '完成', '全部通知已撤销');
    } catch (e) {
      LogStore.log('通知', '清空', '失败', LogStore.errorOf(e as Object));
    }
  }
}
