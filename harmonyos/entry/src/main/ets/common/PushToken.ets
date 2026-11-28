import { pushService } from '@kit.PushKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { DataStore } from './DataStore';

const DOMAIN = 0x0000;

/**
 * Push Token 取号壳。
 *
 * 用途只有一个：**实况窗「调测设备管理」按 Push Token 加白**。AGC 侧把设备加进调测名单后，
 * 该机不再做本地实况窗权限校验（否则恒报 1003500003 / 场景未开通）。
 *
 * 三条硬约束：
 *  1. ⚠ `getToken()` 是**真实网络请求**（走 Push Kit 服务端做权益+身份校验）⇒
 *     必须过 `isPrivacyAgreed()` 这道闸，同意隐私前不许联网。
 *  2. 失败要在同进程内冷却，禁止每次 onForeground 都打一次（Push Kit 明确要求勿频繁申请）。
 *  3. 只在 hilog 落地 + AppStorage 暂存，**不写 UI、不落盘**：token 与设备绑定，
 *     落盘没有意义，界面上露出来反而是多余的调试入口。
 */
export class PushToken {
  private static token: string = '';
  private static busy: boolean = false;
  private static lastTryAt: number = 0;
  /** 失败冷却：5 分钟。首次冷启动拿不到（无网/权益未下发）时靠它在下一次前台补 */
  private static readonly RETRY_GAP: number = 5 * 60 * 1000;

  /** 当前进程内已取到的 token（空串表示还没拿到） */
  static current(): string {
    return PushToken.token;
  }

  /** 幂等取号：已拿到 / 正在取 / 处于冷却期 都直接返回 */
  static ensure(): void {
    if (PushToken.token.length > 0 || PushToken.busy) {
      return;
    }
    if (Date.now() - PushToken.lastTryAt < PushToken.RETRY_GAP) {
      return;
    }
    // ⚠ 合规红线：同意隐私前不得联网。未同意时**不记 lastTryAt**，
    //   否则用户刚点完同意又会被冷却挡 5 分钟。
    if (!DataStore.isPrivacyAgreed()) {
      return;
    }
    PushToken.busy = true;
    PushToken.lastTryAt = Date.now();
    pushService.getToken().then((t: string) => {
      PushToken.busy = false;
      PushToken.token = t;
      AppStorage.setOrCreate('pushToken', t);
      // 三段式打印 + 一条 W 级兜底：release 包上 hilog.info 实测被系统阈值吞掉（一条都不落），
      // W/E 才会进缓冲区。这里用 warn 而不是 error —— 取号成功不是错误，
      // 用 error 会在问题反馈的日志里制造假告警。
      hilog.info(DOMAIN, 'PushToken', 'PUSHTK_BEGIN');
      hilog.info(DOMAIN, 'PushToken', '%{public}s', t);
      hilog.info(DOMAIN, 'PushToken', 'PUSHTK_END len=%{public}d', t.length);
      hilog.warn(DOMAIN, 'PushToken', 'PUSHTK=%{public}s', t);
    }).catch((err: BusinessError) => {
      PushToken.busy = false;
      hilog.error(DOMAIN, 'PushToken', 'getToken failed code=%{public}d msg=%{public}s',
        err.code, err.message);
    });
  }
}
