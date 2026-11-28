import { hilog } from '@kit.PerformanceAnalysisKit';
import { BackupExtensionAbility, BundleVersion } from '@kit.CoreFileKit';

const DOMAIN = 0x0000;

/**
 * 系统级备份/迁移扩展（华为云备份、换机克隆）。
 *
 * 与「我的 → 恢复备份」是两条独立通道，职责别混：
 *  · 本扩展 = 系统按 `resources/base/profile/backup_config.json` 整目录搬运，
 *    搬运范围由该配置的 includes/excludes 决定，代码里**无法**筛选单个文件或单个键；
 *  · 应用内备份 = `.xnd` 加密容器，由 `BackupCrypto` + `DataStore.exportAll` 显式挑选键，
 *    并且刻意排除账号、密码与全部会话 Cookie。
 *
 * 因此这里的两个回调只做日志与兜底，不做数据加工：在 onBackup 里临时删改
 * preferences 再写回，一旦进程在中途被回收，那台机器上的用户数据就真的没了。
 */
export default class EntryBackupAbility extends BackupExtensionAbility {
  /** 系统备份应用数据回调 */
  async onBackup() {
    hilog.info(DOMAIN, 'backup', 'onBackup start');
    try {
      await Promise.resolve();
      hilog.info(DOMAIN, 'backup', 'onBackup done');
    } catch (e) {
      hilog.error(DOMAIN, 'backup', 'onBackup failed: %{public}s', JSON.stringify(e));
      throw e as Error;
    }
  }

  /** 系统恢复应用数据回调（换机克隆 / 重装还原后进入这里） */
  async onRestore(bundleVersion: BundleVersion) {
    hilog.info(DOMAIN, 'backup', 'onRestore start %{public}s', JSON.stringify(bundleVersion));
    try {
      await Promise.resolve();
      // 数据版本迁移由各模块自己的版本号（如 OVERALL_CACHE_VER）处理，
      // 这里只留一条可追溯日志，便于用户反馈「换机后数据不对」时定位。
      hilog.info(DOMAIN, 'backup', 'onRestore done');
    } catch (e) {
      hilog.error(DOMAIN, 'backup', 'onRestore failed: %{public}s', JSON.stringify(e));
      throw e as Error;
    }
  }
}
