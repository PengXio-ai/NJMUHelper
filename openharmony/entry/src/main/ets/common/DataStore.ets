/**
 * 本地持久化存储（@ohos.data.preferences）
 * 用途：
 *  1. 历史登录账号列表（登录页快速填充）
 *  2. 登录成功后的数据缓存（profile / 课表 / 成绩 / 考试 / 学业 / 消息），下次启动秒开
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { UserProfile } from '../model/Models';
import { DateUtil } from './DateUtil';

/** 外观设置组合：背景壁纸 + 顶栏主题色 + 副标题颜色 */
export interface ThemeCombo {
  name: string;
  wallpaper: string;
  theme: string;
  subtitle: string;
}

/** 自定义字体条目：alias = 注册到系统字体库的别名，fileName = 应用沙箱内的文件名 */
export interface CustomFontItem {
  alias: string;
  fileName: string;
}

/** 备份导入统计：applied = 真正写入的键数，skipped = 被白名单/长度挡下的条数 */
export interface ImportResult {
  applied: number;
  skipped: number;
  bytes: number;
}

export class DataStore {
  private static pref: preferences.Preferences | null = null;
  /** Ability Context（init 注入；大值文件存储需要 filesDir） */
  private static ctx: common.Context | null = null;
  /** flush 防抖：高频写入合并成一次落盘，降低 IO 开销（setTimeout 句柄） */
  private static flushTimer: number = -1;
  /** flush 防抖延迟（毫秒）：窗口内多次 put/remove 只落盘一次 */
  private static readonly FLUSH_DEBOUNCE_MS: number = 120;
  /**
   * Preferences 单 string 值硬上限 8192 字节（ArkData 限制），超限 putSync 直接抛异常。
   * 课表 116 节 / 成绩 / 通知等 JSON 远超此值 → 此前被 catch 吞掉 → 缓存从未写入 → 首页永远读不到课表。
   * 超过该阈值改为写文件（filesDir/kv_big），读取时透明回退。
   */
  private static readonly PREF_VALUE_MAX: number = 7000;
  /**
   * 单个值导入上限（字符）。
   * 正常设置项几百字节，最大的课表/成绩缓存也就几百 KB；4MB 已远超正常范围，
   * 再大基本是损坏或被改过的备份 —— 写进去只会让此后每次读取都变慢。
   */
  private static readonly IMPORT_VALUE_MAX: number = 4 * 1024 * 1024;
  /** 大值文件存储目录名（filesDir 下） */
  private static readonly BIG_DIR: string = 'kv_big';

  /** 需在 Ability onCreate 后调用一次，注入 context */
  static init(context: common.Context): void {
    DataStore.ctx = context;
    try {
      const options: preferences.Options = { name: 'njmu_helper' };
      DataStore.pref = preferences.getPreferencesSync(context, options);
    } catch (e) {
      DataStore.pref = null;
    }
  }

  /** 大值目录绝对路径（无 Context 时返回空串） */
  private static bigDir(): string {
    const c: common.Context | null = DataStore.ctx;
    return c === null ? '' : `${c.filesDir}/${DataStore.BIG_DIR}`;
  }

  /** 大值文件路径 */
  private static bigPath(key: string): string {
    const d: string = DataStore.bigDir();
    return d.length > 0 ? `${d}/${key}.json` : '';
  }

  /**
   * 写大值文件（自动建目录；失败返回 false）。
   *
   * **原子写**：先写 `<key>.json.tmp` 并 fsync，再把现有文件备份成 `.bak`，最后 rename 覆盖。
   * 旧实现直接 `CREATE|TRUNC` 打开目标文件——如果写到一半进程被杀 / 断电，
   * 磁盘上就只剩半截 JSON，下次读取解析失败等于「课表、成绩、通知全丢」（只能重新抓教务）。
   * 现在任何时刻磁盘上至少有一份完整文件（旧的或新的）。
   */
  private static writeBig(key: string, value: string): boolean {
    const p: string = DataStore.bigPath(key);
    if (p.length === 0) {
      return false;
    }
    const tmp: string = `${p}.tmp`;
    const bak: string = `${p}.bak`;
    try {
      const d: string = DataStore.bigDir();
      if (d.length > 0 && !fileIo.accessSync(d)) {
        fileIo.mkdirSync(d);
      }
      const f: fileIo.File = fileIo.openSync(tmp,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.READ_WRITE);
      try {
        fileIo.writeSync(f.fd, value);
        // 落盘后再 rename：否则 rename 之后断电仍可能丢内容
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
      // 旧文件留一份 .bak（rename 会覆盖目标，先备份才能保底）
      try {
        if (fileIo.accessSync(p)) {
          fileIo.copyFileSync(p, bak);
        }
      } catch (e) {
        // 备份失败不影响主流程
      }
      fileIo.renameSync(tmp, p);
      return true;
    } catch (e) {
      try {
        if (fileIo.accessSync(tmp)) {
          fileIo.unlinkSync(tmp);
        }
      } catch (e2) {
        // ignore
      }
      return false;
    }
  }

  /** 读大值文件：主文件解析不了（半截 JSON）时回退 `.bak`，仍失败返回空串 */
  private static readBig(key: string): string {
    const p: string = DataStore.bigPath(key);
    if (p.length === 0) {
      return '';
    }
    const bak: string = `${p}.bak`;
    try {
      if (fileIo.accessSync(p)) {
        const main: string = fileIo.readTextSync(p);
        if (main.length > 1) {
          return main;
        }
      }
    } catch (e) {
      // 落到 .bak
    }
    try {
      if (fileIo.accessSync(bak)) {
        return fileIo.readTextSync(bak);
      }
    } catch (e) {
      // ignore
    }
    return '';
  }

  /** 删除大值文件 */
  private static removeBig(key: string): void {
    const p: string = DataStore.bigPath(key);
    if (p.length === 0) {
      return;
    }
    const paths: string[] = [p, `${p}.bak`, `${p}.tmp`];
    for (let i = 0; i < paths.length; i++) {
      try {
        if (fileIo.accessSync(paths[i])) {
          fileIo.unlinkSync(paths[i]);
        }
      } catch (e) {
        // ignore
      }
    }
  }

  private static store(): preferences.Preferences {
    if (DataStore.pref === null) {
      throw new Error('DataStore not initialized');
    }
    return DataStore.pref;
  }

  /** 防抖落盘：多次写入合并为一次 flush（避免高频 put 反复同步 IO） */
  private static scheduleFlush(): void {
    if (DataStore.flushTimer >= 0) {
      return; // 已有待执行的落盘任务
    }
    DataStore.flushTimer = setTimeout(() => {
      DataStore.flushTimer = -1;
      try {
        DataStore.store().flush();
      } catch (e) {
        // ignore
      }
    }, DataStore.FLUSH_DEBOUNCE_MS);
  }

  /** 立即落盘（用于退出/登出等必须立刻持久化的场景） */
  static flushNow(): void {
    if (DataStore.flushTimer >= 0) {
      clearTimeout(DataStore.flushTimer);
      DataStore.flushTimer = -1;
    }
    try {
      DataStore.store().flush();
    } catch (e) {
      // ignore
    }
  }

  /** 写入本地键值缓存（string）。putSync 已写内存，落盘由防抖合并完成。
   *  超过 Preferences 单值上限（8KB）的大数据自动改走文件，避免静默写失败。 */
  static put(key: string, value: string): void {
    // 写路径必须先失效内存副本：否则同一进程内后续 get() 还会命中旧内容
    DataStore.memoDrop(key);
    if (value.length > DataStore.PREF_VALUE_MAX) {
      if (DataStore.writeBig(key, value)) {
        // 成功写入文件：清掉 Preferences 里的同名旧值，避免读到过期小数据
        try {
          DataStore.store().deleteSync(key);
          DataStore.scheduleFlush();
        } catch (e) {
          // ignore
        }
        DataStore.memoPut(key, value);
        return;
      }
      // 文件写入失败则继续尝试 Preferences（可能截断但至少有数据）
    }
    try {
      DataStore.store().putSync(key, value);
      DataStore.scheduleFlush();
    } catch (e) {
      // 忽略持久化失败
    }
    if (value.length <= DataStore.PREF_VALUE_MAX) {
      DataStore.removeBig(key);
    }
  }

  /** 读取本地键值缓存，不存在返回空串（Preferences 未命中时回退大值文件） */
  static get(key: string): string {
    try {
      const v: string = DataStore.store().getSync(key, '') as string;
      if (v.length > 0) {
        return v;
      }
    } catch (e) {
      // ignore
    }
    // 大值走内存副本：读到一次就不再读盘（详见 bigMemo 的说明）
    const memo: string | undefined = DataStore.bigMemo.get(key);
    if (memo !== undefined) {
      return memo;
    }
    const big: string = DataStore.readBig(key);
    if (big.length > 0) {
      DataStore.memoPut(key, big);
    }
    return big;
  }

  /**
   * 大值读取缓存。
   *
   * 超过 7KB 的键存在 `kv_big/*.json`，而课表 / 成绩 / 通知都是几十~几百 KB ——
   * `get()` 又被页面在 `build()` 里直接调用，于是**每一次重建都是一次同步读盘**。
   * 这里留一份内存副本，读路径退化成 Map 查找。
   *
   * 一致性由写路径 trio 保证：`put` / `remove` / `clearAll` 一律先失效再动盘。
   * 总量按字符封顶（不是条数）：几条大 JSON 就能吃掉几十 MB，条数限制拦不住。
   */
  private static bigMemo: Map<string, string> = new Map<string, string>();
  private static bigMemoChars: number = 0;
  private static readonly BIG_MEMO_MAX_CHARS: number = 6 * 1024 * 1024;

  private static memoPut(key: string, value: string): void {
    const old: string | undefined = DataStore.bigMemo.get(key);
    if (old !== undefined) {
      DataStore.bigMemoChars -= old.length;
    }
    if (DataStore.bigMemoChars + value.length > DataStore.BIG_MEMO_MAX_CHARS) {
      // 超预算就整表清空（简单且不会留下"永远命中不了"的碎片）
      DataStore.bigMemo.clear();
      DataStore.bigMemoChars = 0;
    }
    DataStore.bigMemo.set(key, value);
    DataStore.bigMemoChars += value.length;
  }

  private static memoDrop(key: string): void {
    const old: string | undefined = DataStore.bigMemo.get(key);
    if (old !== undefined) {
      DataStore.bigMemoChars -= old.length;
      DataStore.bigMemo.delete(key);
    }
  }

  private static memoClear(): void {
    DataStore.bigMemo.clear();
    DataStore.bigMemoChars = 0;
  }

  /** 删除单个缓存键并落盘（防抖）；同时清理大值文件 */
  static remove(key: string): void {
    DataStore.memoDrop(key);
    try {
      DataStore.store().deleteSync(key);
      DataStore.scheduleFlush();
    } catch (e) {
      // ignore
    }
    DataStore.removeBig(key);
  }

  /**
   * 按前缀批量删除（用于 cache_courses_<termId> 这类按学期动态生成的键）。
   * 清缓存时必须调用，否则历史学期的课表会一直躺在 Preferences 里。
   */
  static removeByPrefix(prefix: string): void {
    if (prefix.length === 0) {
      return;
    }
    let keys: string[] = [];
    try {
      const all: Object = DataStore.store().getAllSync();
      keys = Object.keys(all);
    } catch (e) {
      keys = [];
    }
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].indexOf(prefix) === 0) {
        DataStore.remove(keys[i]);
      }
    }
    // 大值缓存（课表 / 成绩这类上百 KB 的）只存在于 kv_big 目录，Preferences 里的同名键
    // 在写入时就被删掉了 ⇒ 只扫 Preferences 会漏掉它们，表现就是「清了缓存、换了账号，
    // 课表还是上一个人的」。
    const d: string = DataStore.bigDir();
    if (d.length === 0) {
      return;
    }
    let files: string[] = [];
    try {
      files = fileIo.listFileSync(d);
    } catch (e) {
      files = [];
    }
    for (let i = 0; i < files.length; i++) {
      const f: string = files[i];
      let k: string = f;
      if (k.endsWith('.tmp')) {
        k = k.substring(0, k.length - 4);
      }
      if (k.endsWith('.bak')) {
        k = k.substring(0, k.length - 4);
      }
      if (k.endsWith('.json')) {
        k = k.substring(0, k.length - 5);
      }
      if (k.indexOf(prefix) === 0) {
        try {
          fileIo.unlinkSync(`${d}/${f}`);
        } catch (e) {
          // ignore
        }
      }
    }
  }

  /** 清空所有本地数据（含历史账号、缓存、个人信息等） */
  // ── 备份 / 恢复（全部应用信息，排除账号、密码与登录 Cookie）──
  /** 不参与备份的敏感键（账号、密码、会话凭据） */
  static readonly BACKUP_EXCLUDE: string[] = [
    'login_accounts', 'last_account', 'auto_relogin_account', 'auto_relogin_pwd',
    'session_cookie', 'cas_tgc', 'sso_cookies', 'cas_auth_cookies',
    // CASTGC 记账（时刻/TTL/续期时间戳）跟凭据同生共死：换机恢复一个陈旧的时间戳，
    // 会让新设备误判「快过期了」而立刻跑一次密码登录，纯属给风控送分
    'cas_tgc_at', 'cas_tgc_ttl', 'cas_fp_seen', 'cas_renew_at',
    // 子系统会话凭据（图书馆 / 云课堂 / 一卡通）：属于登录态，不该跟着备份跑到别的设备上
    'lib_session_cookie', 'lib_native_sso_dead', 'cc_session', 'cc_cookie',
    // 一卡通：Cookie 罐 + 6 位查询密码，都是凭据
    'ecard_session_cookie', 'ecard_pwd'
  ];

  /** 参与备份的键（设置项 + 数据缓存 + 个人化内容） */
  static readonly BACKUP_KEYS: string[] = [
    'show_avatar', 'current_term_id', 'custom_term_start', 'custom_term_end', 'semester_label',
    'term_baseline_table', 'term_total_weeks_default',
    'privacy_agreed', 'privacy_agreed_at', 'risk_tip_shown', 'declaration_shown',
    // 隐私开关：换机恢复后应保持一致（属于用户偏好，不是凭据）
    'privacy_shield', 'privacy_numbers',
    'login_method', 'login_system', 'login_mode', 'picked_exam_id',
    'schedule_bg', 'schedule_dashed', 'schedule_cfg', 'course_color_map', 'course_custom_color',
    'wallpaper_id', 'wallpaper_mask', 'wallpaper_url', 'wallpaper_url_date',
    'dark_mode', 'bar_style', 'immersive_effect', 'subtitle_color', 'theme_combos',
    'card_tint', 'immersive_press_glow', 'card_glow_touch', 'custom_accent_full',
    // 外观设置：此前漏登记，导出/导入备份会丢这些设置（2.10.12 补齐）
    'material_style', 'material_shadow', 'material_interactive',
    'material_preset', 'material_style_card', 'material_style_bar', 'material_style_sheet',
    'material_tint',
    'nav_auto_hide', 'page_bg_tint', 'card_fallback', 'glass_strength', 'smooth_page_switch',
    'font_size_mode', 'font_size_value', 'font_scale',
    'font_mode', 'font_family_zh', 'font_family_en', 'font_weight_mode', 'font_weight_value',
    'custom_fonts',
    // ── 2.10.43 补齐：外观里剩下的开关 ──
    // 这些是"看起来生效了、换机就没了"的典型：灰字模式/文字描边/顶栏滚动隐藏，
    // 用户在新设备上会以为设置被重置，于是再调一遍。
    'top_bar_hide', 'gray_text_mode', 'gray_text_custom', 'gray_text_page_map',
    'text_style_mode', 'text_glow_color',
    'press_level', 'news_bg_card', 'appearance_fold',
    // ── 学业 / 课表的显示口径 ──
    // term_start_mode 必须带：它决定"第几周"的算法是跟随教务、跟随校历还是用户自定义，
    // 丢了会让整张课表按错误开学日推算周次。
    'term_start_mode', 'show_overall_score', 'gpa_card_mode', 'trend_metric', 'trend_style',
    'course_merge_same',
    // ── 用户手写的个人数据（教务补不回来，丢了就是真丢）──
    'plan_pass_whitelist', 'college_subs', 'grab_queue', 'grab_policy', 'notice_jw_read_set',
    'course_overrides', 'course_share_import', 'course_share_on', 'course_local',
    'cache_profile', 'cache_courses', 'cache_term_scores', 'cache_exams', 'cache_academic',
    'cache_notices', 'cache_notices_jwc', 'cache_teaching_cal',
    // ⚠ 校历键带版本号：v1 的内置开学日有误已换键，写成 'cache_jwc_cal' 会永远读不到（实测踩过）
    'cache_jwc_cal_v2',
    'cache_photo', 'cache_time', 'news_favs', 'web_history',
    // ── 离线优先：换机后即使一直没网，这些页也该有内容 ──
    'cache_overall_grades', 'cache_level_exams', 'cache_plan_progress', 'cache_notice_center_v1',
    'cache_empty_room_cond', 'cache_news_first_v1',
    // 子系统数据缓存（不是凭据，见 BACKUP_EXCLUDE）：图书馆借阅、一卡通余额与流水
    'lib_cache_v2', 'ecard_cache_v1', 'lib_open_hours',
    'notify_master', 'notify_class_remind', 'notify_live_view', 'notify_liveview_grace',
    'notify_score', 'notify_notice', 'notify_exam', 'notify_bg_refresh',
    'notify_bg_session',
    // notify_detail 此前漏登记：换机恢复后「通知显示明细」会悄悄回到默认（脱敏），
    // 用户以为自己设置过，实际每台新设备都要再关一次。
    'notify_detail',
    'notify_lead_min', 'notify_horizon_days', 'notify_exam_lead_min',
    // 提醒通道属于用户偏好（愿意走日历 / 愿意等代理提醒权益），换机应保持一致。
    // notify_channel_fixed 是设备探测结果，跨设备没有意义，故不参与备份。
    'notify_channel',
  ];

  /**
   * 前缀参与备份的键。
   * 键名里带 termId 的用户数据（考试增删改、历史学期课表/成绩、通知详情）
   * 没法在 BACKUP_KEYS 里逐条枚举，换设备 / 重装后这些内容必须跟着走。
   */
  static readonly BACKUP_PREFIXES: string[] = [
    'exam_custom_v1_', 'exam_patch_v1_',
    // 历史学期：没有它们，换机后「学期档案 / 绩点走势」只剩当前学期一个点
    'cache_courses_', 'cache_term_scores_', 'cache_exams_v2_',
    // 教务通知列表与详情（含已读状态）
    'notice_jw_'
  ];

  /** 导出全部可备份数据（不含账号、密码、Cookie） */
  static exportAll(): Record<string, string> {
    const out: Record<string, string> = {};
    for (let i = 0; i < DataStore.BACKUP_KEYS.length; i++) {
      const k: string = DataStore.BACKUP_KEYS[i];
      const v: string = DataStore.get(k);
      if (v.length > 0) {
        out[k] = v;
      }
    }
    // 前缀键：从 Preferences 全量键名里筛
    if (DataStore.BACKUP_PREFIXES.length > 0) {
      let all: string[] = [];
      try {
        all = Object.keys(DataStore.store().getAllSync());
      } catch (e) {
        all = [];
      }
      for (let i = 0; i < all.length; i++) {
        const k: string = all[i];
        let hit: boolean = false;
        for (let j = 0; j < DataStore.BACKUP_PREFIXES.length; j++) {
          if (k.indexOf(DataStore.BACKUP_PREFIXES[j]) === 0) {
            hit = true;
            break;
          }
        }
        if (!hit || out[k] !== undefined) {
          continue;
        }
        const v: string = DataStore.get(k);
        if (v.length > 0) {
          out[k] = v;
        }
      }
    }
    return out;
  }

  /**
   * 是否为合法备份键。
   *
   * ⚠ 导入侧必须是**白名单**。老实现只挡 `BACKUP_EXCLUDE`（黑名单），其余键照单全收 ——
   * 一份被改过的 .xnd 能往 Preferences 里写任意键：伪造 `privacy_agreed` 跳过隐私页、
   * 塞一个几 MB 的垃圾大值把 `kv_big` 撑爆。键集合本身就定义了应用的全部本地状态，
   * 只接受「导出时真会写出去的那批键」才有可能无害。
   */
  static isBackupKey(k: string): boolean {
    if (k.length === 0 || DataStore.BACKUP_EXCLUDE.indexOf(k) >= 0) {
      return false;
    }
    if (DataStore.BACKUP_KEYS.indexOf(k) >= 0) {
      return true;
    }
    for (let i = 0; i < DataStore.BACKUP_PREFIXES.length; i++) {
      if (k.indexOf(DataStore.BACKUP_PREFIXES[i]) === 0) {
        return true;
      }
    }
    return false;
  }

  /** 导入可备份数据（只接受导出白名单里的键），返回统计 */
  static importAll(data: Record<string, string>): ImportResult {
    let applied: number = 0;
    let skipped: number = 0;
    let bytes: number = 0;
    const keys: string[] = Object.keys(data);
    for (let i = 0; i < keys.length; i++) {
      const k: string = keys[i];
      const v: string = data[k];
      if (!DataStore.isBackupKey(k) || typeof v !== 'string' || v.length > DataStore.IMPORT_VALUE_MAX) {
        skipped++;
        continue;
      }
      DataStore.put(k, v);
      applied++;
      bytes += v.length;
    }
    return { applied: applied, skipped: skipped, bytes: bytes };
  }

  static clearAll(): void {
    // 内存副本一并清掉：否则"清空数据"之后页面仍能从内存里读到旧课表/旧成绩
    DataStore.memoClear();
    // 先取消防抖队列（避免 clear 后又触发一次无意义 flush），再清空并立即落盘
    if (DataStore.flushTimer >= 0) {
      clearTimeout(DataStore.flushTimer);
      DataStore.flushTimer = -1;
    }
    try {
      DataStore.store().clearSync();
      DataStore.store().flush();
    } catch (e) {
      // ignore
    }
    // 同时清掉大值文件目录（课表/成绩等大 JSON 现存放于此）
    try {
      const d: string = DataStore.bigDir();
      if (d.length > 0 && fileIo.accessSync(d)) {
        fileIo.rmdirSync(d);
      }
    } catch (e) {
      // ignore
    }
  }

  // ── 历史账号（密码加密后保存，本地基础防护，敏感数据仍请慎用）──
  static readonly KEY_ACCOUNTS: string = 'login_accounts';
  static readonly KEY_LAST_ACCOUNT: string = 'last_account';
  static readonly KEY_SHOW_AVATAR: string = 'show_avatar';
  /** 「记住密码」勾选状态（持久化：退出登录/重启后仍记住，自动填充已保存密码） */
  static readonly KEY_REMEMBER: string = 'remember_pwd';
  /** 滚动时自动隐藏悬浮底栏（缺省 = 开；'0' = 用户关掉了） */
  static readonly KEY_NAV_AUTO_HIDE: string = 'nav_auto_hide';
  /** 顶栏是否跟随滚动隐藏（**缺省 = 关**：只躲底栏，标题栏常显；'1' = 用户主动打开） */
  static readonly KEY_TOP_BAR_HIDE: string = 'top_bar_hide';

  // ── 沉浸材质细节（外观设置）：档位 / 投影 / 按压形变 ──
  static readonly KEY_MAT_STYLE: string = 'material_style';
  static readonly KEY_MAT_SHADOW: string = 'material_shadow';
  static readonly KEY_MAT_INTERACTIVE: string = 'material_interactive';

  // ── 沉浸材质预设（2.10.12）：一键预设 + 按区域自定义 ──
  /** 预设档：0 通透 / 1 均衡（缺省）/ 2 厚重 / 3 省电；-1 = 用户已自定义 */
  static readonly KEY_MAT_PRESET: string = 'material_preset';
  /** 卡片区档位 0~4（-1 = 跟随预设，内部不用此值持久化，仅 UI 展示自定义态） */
  static readonly KEY_MAT_CARD: string = 'material_style_card';
  /** 底栏档位 0~4 */
  static readonly KEY_MAT_BAR: string = 'material_style_bar';
  /** 弹层/半模态档位 0~4 */
  static readonly KEY_MAT_SHEET: string = 'material_style_sheet';
  /** 材质赋色强度：0 关 / 1 淡（0.08）/ 2 中（0.14） */
  static readonly KEY_MAT_TINT: string = 'material_tint';

  /** 材质档位 0~4（缺省 1 = 轻薄）；越界或解析失败一律回落到 1 */
  static materialStyle(): number {
    const n: number = Number.parseInt(DataStore.get(DataStore.KEY_MAT_STYLE), 10);
    if (Number.isNaN(n) || n < 0 || n > 4) {
      return 1;
    }
    return n;
  }

  static setMaterialStyle(v: number): void {
    DataStore.put(DataStore.KEY_MAT_STYLE, `${v}`);
  }

  /** 材质自带投影（缺省开） */
  static materialShadowOn(): boolean {
    return DataStore.get(DataStore.KEY_MAT_SHADOW) !== '0';
  }

  static setMaterialShadow(on: boolean): void {
    DataStore.put(DataStore.KEY_MAT_SHADOW, on ? '1' : '0');
  }

  /** 按压形变 + 触点光晕（缺省开，与改动前 MaterialButton 的 btnInteractive 默认一致） */
  static materialInteractiveOn(): boolean {
    return DataStore.get(DataStore.KEY_MAT_INTERACTIVE) !== '0';
  }

  static setMaterialInteractive(on: boolean): void {
    DataStore.put(DataStore.KEY_MAT_INTERACTIVE, on ? '1' : '0');
  }

  // ── 材质预设与按区域档位（2.10.12）──

  /** 材质预设档（缺省 1 = 均衡；-1 = 自定义） */
  static materialPreset(): number {
    const n: number = Number.parseInt(DataStore.get(DataStore.KEY_MAT_PRESET), 10);
    if (Number.isNaN(n) || n < -1 || n > 3) {
      return 1;
    }
    return n;
  }

  static setMaterialPreset(v: number): void {
    DataStore.put(DataStore.KEY_MAT_PRESET, `${v}`);
  }

  /** 按区域读档位：区域键缺失时回落到老的全局档位（material_style），保证升级用户设置不丢 */
  private static matStyleOf(key: string): number {
    const raw: string = DataStore.get(key);
    if (raw.length === 0) {
      return DataStore.materialStyle();
    }
    const n: number = Number.parseInt(raw, 10);
    if (Number.isNaN(n) || n < 0 || n > 4) {
      return DataStore.materialStyle();
    }
    return n;
  }

  static materialStyleCard(): number {
    return DataStore.matStyleOf(DataStore.KEY_MAT_CARD);
  }

  static materialStyleBar(): number {
    return DataStore.matStyleOf(DataStore.KEY_MAT_BAR);
  }

  static materialStyleSheet(): number {
    return DataStore.matStyleOf(DataStore.KEY_MAT_SHEET);
  }

  static setMaterialStyleCard(v: number): void {
    DataStore.put(DataStore.KEY_MAT_CARD, `${v}`);
  }

  static setMaterialStyleBar(v: number): void {
    DataStore.put(DataStore.KEY_MAT_BAR, `${v}`);
  }

  static setMaterialStyleSheet(v: number): void {
    DataStore.put(DataStore.KEY_MAT_SHEET, `${v}`);
  }

  /** 材质赋色强度 0 / 1 / 2（**缺省 0 = 不赋色**，保证升级用户观感与改动前一致） */
  static materialTint(): number {
    const n: number = Number.parseInt(DataStore.get(DataStore.KEY_MAT_TINT), 10);
    if (Number.isNaN(n) || n < 0 || n > 2) {
      return 0;
    }
    return n;
  }

  static setMaterialTint(v: number): void {
    DataStore.put(DataStore.KEY_MAT_TINT, `${v}`);
  }

  /** 是否允许滚动时自动隐藏悬浮底栏（默认允许） */
  static navAutoHide(): boolean {
    return DataStore.get(DataStore.KEY_NAV_AUTO_HIDE) !== '0';
  }

  static saveNavAutoHide(on: boolean): void {
    DataStore.put(DataStore.KEY_NAV_AUTO_HIDE, on ? '1' : '0');
  }

  /**
   * 顶栏是否跟随滚动隐藏（**默认 false**）。
   *
   * 2.10.14 起默认关：用户报障「课程表/新闻页标题栏滑得发飘、还卡」，实测根因是
   * 顶栏（渐变 + 背景模糊）每帧平移要让模糊层重新采样冻结的背景。现在只让底栏躲，
   * 想恢复旧行为可在「外观设置 → 交互」里打开。
   */
  static topBarHide(): boolean {
    // 默认**开启**（2.10.15）：「标题栏跟随滚动隐藏」，与底栏同进同出。
    //
    // 2.10.14 曾把它定成默认关闭（"只收底栏、标题栏常显"），理由是顶栏的渐变+模糊层
    // 每帧平移会让模糊层对冻结背景重新采样。但那条理由在非 legacy 档根本不成立 ——
    // `Immersive.blur` 只对 legacy 返回 BlurStyle.Thin，其余档是 BlurStyle.NONE，
    // 没有模糊层要重采样，每帧只是把一个节点的位移改掉。
    // 代价却是所有人默认进新闻页都"滑了不藏"，只能去外观设置里翻三层菜单才能打开。
    // 现在默认跟随，想固定顶栏的人自己去关 —— 这个方向与"悬浮栏"的直觉一致。
    return DataStore.get(DataStore.KEY_TOP_BAR_HIDE) !== '0';
  }

  static saveTopBarHide(on: boolean): void {
    DataStore.put(DataStore.KEY_TOP_BAR_HIDE, on ? '1' : '0');
  }

  /** 保存「记住密码」勾选状态 */
  static saveRemember(on: boolean): void {
    DataStore.put(DataStore.KEY_REMEMBER, on ? '1' : '0');
  }

  /** 读取「记住密码」勾选状态（默认关闭，隐私优先） */
  static loadRemember(): boolean {
    return DataStore.get(DataStore.KEY_REMEMBER) === '1';
  }

  // ── 应用内字体大小（字体管理页调节，全局生效；启动时由 EntryAbility 恢复）──
  static readonly KEY_FONT_SCALE: string = 'font_scale';

  /** 保存字体缩放倍数（1.0 = 标准） */
  static saveFontScale(v: number): void {
    DataStore.put(DataStore.KEY_FONT_SCALE, `${v}`);
  }

  /** 读取字体缩放倍数（默认 1.0，范围 0.8~1.6 兜底） */
  static loadFontScale(): number {
    const raw: string = DataStore.get(DataStore.KEY_FONT_SCALE);
    if (raw.length === 0) {
      return 1.0;
    }
    const v: number = Number(raw);
    return isNaN(v) ? 1.0 : Math.max(0.8, Math.min(1.6, v));
  }

  // ── 通透程度滑条（外观设置页可调：0~100，控制毛玻璃模糊强度与透明度）──
  static readonly KEY_GLASS_STRENGTH: string = 'glass_strength';

  /** 保存玻璃强度 */
  static saveGlassStrength(v: number): void {
    DataStore.put(DataStore.KEY_GLASS_STRENGTH, `${Math.max(0, Math.min(100, Math.round(v)))}`);
  }

  /** 读取玻璃强度（默认 70） */
  static loadGlassStrength(): number {
    const v: number = Number(DataStore.get(DataStore.KEY_GLASS_STRENGTH));
    return isNaN(v) ? 70 : Math.max(0, Math.min(100, v));
  }

  // ── 灰色字体颜色覆盖（default=自动跟随深浅 / gray=固定灰 / white / black / custom）──
  static readonly KEY_GRAY_MODE: string = 'gray_text_mode';
  static readonly KEY_GRAY_CUSTOM: string = 'gray_text_custom';
  /** 文字样式增强（''=默认 | 'italic' 斜体 | 'bold' 加粗 | 'thin' 减细 | 'glow' 荧光底） */
  static readonly KEY_TEXT_STYLE: string = 'text_style_mode';
  /** 荧光底颜色（#rrggbb） */
  static readonly KEY_TEXT_GLOW: string = 'text_glow_color';
  /** 页面背景是否混入主题色（背景跟随主题色开关） */
  static readonly KEY_PAGE_BG_TINT: string = 'page_bg_tint';
  /** 上次弹过更新提示的应用版本号（每版本只弹一次更新内容） */
  static readonly KEY_LAST_SEEN_VERSION: string = 'last_seen_version';
  /**
   * 上次离开应用的时间戳（ms，字符串存储）。
   *
   * 只服务一件事：启动页据此判断"是不是刚用过"，决定播完整书写动效还是 0.45 倍速览。
   * ⚠ 不要拿它做业务判断（比如"多久没登录就强制重登"）—— 它只在 onBackground 写入，
   *   进程被后台直接回收时不会更新，天生是有损的。
   */
  static readonly KEY_LAST_ACTIVE: string = 'last_active_at';
  /** 卡片降级样式（mica=云母磨砂 / solid=实色纯底） */
  static readonly KEY_CARD_FALLBACK: string = 'card_fallback';

  /** 保存灰字模式 */
  static saveGrayMode(mode: string): void {
    DataStore.put(DataStore.KEY_GRAY_MODE, mode);
  }

  /** 读取灰字模式（默认 default） */
  static loadGrayMode(): string {
    const v: string = DataStore.get(DataStore.KEY_GRAY_MODE);
    return (v === 'gray' || v === 'white' || v === 'black' || v === 'custom') ? v : 'default';
  }

  /** 保存自定义灰字颜色（rrggbb） */
  static saveGrayCustom(color: string): void {
    DataStore.put(DataStore.KEY_GRAY_CUSTOM, color);
  }

  /** 保存文字样式增强模式 */
  static saveTextStyle(mode: string): void {
    DataStore.put(DataStore.KEY_TEXT_STYLE, mode);
  }

  /** 读取文字样式增强模式（默认 ''＝默认样式） */
  static loadTextStyle(): string {
    const v: string = DataStore.get(DataStore.KEY_TEXT_STYLE);
    return (v === 'italic' || v === 'bold' || v === 'thin' || v === 'glow') ? v : '';
  }

  /** 保存荧光底颜色 */
  static saveTextGlowColor(color: string): void {
    DataStore.put(DataStore.KEY_TEXT_GLOW, color);
  }

  /** 读取荧光底颜色（默认 ''＝用内置荧光黄） */
  static loadTextGlowColor(): string {
    return DataStore.get(DataStore.KEY_TEXT_GLOW);
  }

  /** 保存「背景跟随主题色」开关 */
  static savePageBgTint(on: boolean): void {
    DataStore.put(DataStore.KEY_PAGE_BG_TINT, on ? '1' : '0');
  }

  /** 读取「背景跟随主题色」开关（缺省 true＝默认取色） */
  static loadPageBgTint(): boolean {
    return DataStore.get(DataStore.KEY_PAGE_BG_TINT) !== '0';
  }

  /** 读取上次弹过更新提示的版本号（''＝从未弹过） */
  static getLastSeenVersion(): string {
    return DataStore.get(DataStore.KEY_LAST_SEEN_VERSION);
  }

  /** 记录已弹过更新提示的版本号 */
  static setLastSeenVersion(v: string): void {
    DataStore.put(DataStore.KEY_LAST_SEEN_VERSION, v);
  }

  /** 保存卡片降级样式 */
  static saveCardFallback(mode: string): void {
    DataStore.put(DataStore.KEY_CARD_FALLBACK, mode);
  }

  /** 读取卡片降级样式（''＝默认云母） */
  static loadCardFallback(): string {
    return DataStore.get(DataStore.KEY_CARD_FALLBACK);
  }

  /** 读取自定义灰字颜色（未设置返回空串） */
  static loadGrayCustom(): string {
    return DataStore.get(DataStore.KEY_GRAY_CUSTOM);
  }

  /** 每页单独灰字色 JSON（pageKey -> rrggbb） */
  static readonly KEY_GRAY_PAGE_MAP: string = 'gray_text_page_map';

  /** 读取每页单独灰字色 map（JSON 反序列化；为空/损坏返回空 Map） */
  static loadGrayPageMap(): Map<string, string> {
    const raw: string = DataStore.get(DataStore.KEY_GRAY_PAGE_MAP);
    const m: Map<string, string> = new Map();
    if (raw.length < 2 || !raw.startsWith('{')) {
      return m;
    }
    try {
      const obj: Record<string, string> = JSON.parse(raw) as Record<string, string>;
      const keys: string[] = Object.keys(obj);
      for (let i: number = 0; i < keys.length; i++) {
        const v: string = obj[keys[i]];
        if (typeof v === 'string' && v.length >= 6) {
          m.set(keys[i], v);
        }
      }
    } catch (e) {
      // JSON 损坏时返回空 map（覆盖失效但不崩溃）
    }
    return m;
  }

  /** 保存每页单独灰字色 map（JSON 序列化） */
  static saveGrayPageMap(m: Map<string, string>): void {
    const obj: Record<string, string> = {};
    m.forEach((v: string, k: string) => {
      obj[k] = v;
    });
    DataStore.put(DataStore.KEY_GRAY_PAGE_MAP, JSON.stringify(obj));
  }

  // 当前学期 ID（全局设置，启动时优先恢复）
  static readonly KEY_DS_TERM: string = 'current_term_id';
  // 自定义开学时间：各学期 termId -> 自定义开学日(yyyy-MM-dd)，覆盖默认 9-01/3-01 推算；空串=未自定义
  static readonly KEY_CUSTOM_TERM_START: string = 'custom_term_start';
  /**
   * 开学时间来源模式：'auto' = 跟随教务系统（默认推算）/ 'custom' = 使用自定义时间。
   * 选 custom 并设好自定义日后，后续每次同步课程表都沿用自定义日（不被教务值覆盖）。
   */
  static readonly KEY_TERM_START_MODE: string = 'term_start_mode';

  /** 学期基线覆盖层（{termId: {startDate,endDate,totalWeeks}}）：校历学习结果与手动补录，新学年免发版 */
  static readonly KEY_TERM_TABLE_JSON: string = 'term_baseline_table';
  /** 规则兜底周数（无校历、无映射表时使用；默认 19） */
  static readonly KEY_TERM_TOTAL_WEEKS: string = 'term_total_weeks_default';

  /** 规则兜底周数（15~30 之外视为脏数据，回落 19） */
  static termTotalWeeks(): number {
    const raw: string = DataStore.get(DataStore.KEY_TERM_TOTAL_WEEKS);
    const n: number = Number.parseInt(raw, 10);
    return n >= 15 && n <= 30 ? n : 19;
  }

  /**
   * 开学时间来源（未显式设置时按老数据推断：已有自定义日 → custom，否则 auto，
   * 保证升级用户原有的自定义开学时间仍生效）
   */
  static termStartMode(): string {
    const v: string = DataStore.get(DataStore.KEY_TERM_START_MODE);
    if (v === 'auto' || v === 'custom') {
      return v;
    }
    const raw: string = DataStore.get(DataStore.KEY_CUSTOM_TERM_START);
    return raw.length > 0 && raw !== '{}' ? 'custom' : 'auto';
  }

  /** 设置开学时间来源（'auto' 跟随教务系统 / 'custom' 使用自定义时间） */
  static setTermStartMode(mode: string): void {
    DataStore.put(DataStore.KEY_TERM_START_MODE, mode === 'custom' ? 'custom' : 'auto');
  }

  /** 自定义学期结束日（yyyy-MM-dd，空 = 使用校历解析值） */
  static readonly KEY_CUSTOM_TERM_END: string = 'custom_term_end';
  /** 自定义学年学期标题（空 = 使用校历解析值） */
  static readonly KEY_SEMESTER_LABEL: string = 'semester_label';

  /** 读取某学期的自定义开学日（空串=未自定义，用默认推算） */
  static getCustomTermStart(termId: string): string {
    const raw: string = DataStore.get(DataStore.KEY_CUSTOM_TERM_START);
    if (raw.length === 0) {
      return '';
    }
    try {
      const map: Record<string, string> = JSON.parse(raw) as Record<string, string>;
      return map[termId] ?? '';
    } catch (e) {
      return '';
    }
  }

  /** 设置某学期的自定义开学日（date 为空串则清除该学期的自定义） */
  static setCustomTermStart(termId: string, date: string): void {
    const raw: string = DataStore.get(DataStore.KEY_CUSTOM_TERM_START);
    let map: Record<string, string> = {};
    if (raw.length > 0) {
      try {
        map = JSON.parse(raw) as Record<string, string>;
      } catch (e) {
        map = {};
      }
    }
    if (date.length === 0) {
      const rebuilt: Record<string, string> = {};
      for (const k of Object.keys(map)) {
        if (k !== termId) {
          rebuilt[k] = map[k];
        }
      }
      map = rebuilt;
    } else {
      map[termId] = date;
    }
    DataStore.put(DataStore.KEY_CUSTOM_TERM_START, JSON.stringify(map));
  }
  // 隐私协议：是否已同意 + 同意时间
  static readonly KEY_PRIVACY_AGREED: string = 'privacy_agreed';
  static readonly KEY_PRIVACY_AGREED_AT: string = 'privacy_agreed_at';
  // 账号风控提醒是否已展示（首次启动，开发者声明之后）
  static readonly KEY_RISK_TIP_SHOWN: string = 'risk_tip_shown';
  // 开发者声明是否已展示（同意隐私后改为"用户首次任意点击"时弹出，仅一次）
  static readonly KEY_DECLARATION_SHOWN: string = 'declaration_shown';
  // 网页登录会话 Cookie（持久化，下次启动恢复）
  static readonly KEY_SESSION_COOKIE: string = 'session_cookie';
  // 自动重新登录凭据（账号+加密密码，冷启动时静默重登刷新会话）
  static readonly KEY_AUTO_ACCOUNT: string = 'auto_relogin_account';
  static readonly KEY_AUTO_PWD: string = 'auto_relogin_pwd';
  // 当前登录方式：'pwd'=账号密码登录，'web'=网页登录（我的页退出按钮长按提示用）
  static readonly KEY_LOGIN_METHOD: string = 'login_method';
  // 当前登录系统：'original'=教务登录（教务系统 RSA 直登）/ 'service'=服务大厅登录（统一身份认证 CAS）
  // 冷启动按此决定刷新方式（服务大厅登录：教务会话不可持久化，须用 CASTGC 重新桥接；教务登录：按重登方式）
  static readonly KEY_LOGIN_SYSTEM: string = 'login_system';
  // 统一身份认证 TGC（CASTGC）：开启"7天免登录"时持久化，冷启动静默重登教务系统会话用
  static readonly KEY_CAS_TGC: string = 'cas_tgc';
  /** authserver 域全部 Cookie（含 MULTIFACTOR_BROWSER_FINGERPRINT 可信设备指纹）：
   *  换 ST 时必须回放，否则服务端判定不可信设备 → 触发 MFA → 不返回 ticket */
  static readonly KEY_CAS_AUTH_COOKIES: string = 'cas_auth_cookies';
  // SSO 会话 Cookie（网页版"服务大厅"登录后捕获，host\ncookie 成对存储）：
  // 我的页「服务大厅/第二课堂」等 SSO 页面打开时按域名注入，保持登录态
  static readonly KEY_SSO_COOKIES: string = 'sso_cookies';
  /**
   * CASTGC 的本地记账（决定「什么时候该续期」）。
   *
   * 为什么必须记账：实测（2026-11-25 真网络）证明**换票不顺延 CASTGC** ——
   * 拿 TGT 去 `login?service=` 换 ST，响应 `Set-Cookie` 里只有 `happyVoyage`，
   * CASTGC 的 Expires 一动不动。所以它的 14 天是硬窗口，不能靠保活延长，
   * 只能在剩余不足 3 天时**重新登录一次**把窗口滚动起来。
   * 而「剩余多少」必须有起点：写入时刻 + 服务端下发的真实 TTL。
   */
  static readonly KEY_CAS_TGC_AT: string = 'cas_tgc_at';
  /** CASTGC 有效天数（按 Set-Cookie 的 Expires/Max-Age 实测值，默认 14；学校改配置会自动跟随） */
  static readonly KEY_CAS_TGC_TTL: string = 'cas_tgc_ttl';
  /** 是否确认拿到过设备受信指纹（'1'/'0'，仅诊断用；不存指纹值本身） */
  static readonly KEY_CAS_FP_SEEN: string = 'cas_fp_seen';
  /** 上次续期尝试时刻（节流：24h 内最多一次，避免把密码登录做成刷接口） */
  static readonly KEY_CAS_RENEW_AT: string = 'cas_renew_at';

  // 用户在桌面卡片主动选择的"要倒计时的考试"id（持久化，供 EntryFormAbility 读取）
  static readonly KEY_PICKED_EXAM: string = 'picked_exam_id';

  // 学业总评成绩展示开关（南医大 2023 级起重要指标，用户可自定义是否显示）
  static readonly KEY_SHOW_OVERALL_SCORE: string = 'show_overall_score';
  /** 课表节数默认值迁移标记（旧默认 10 → 15 一次性迁移） */
  static readonly KEY_SECTION_COUNT_MIGRATED: string = 'section_count_migrated';
  /** 学业页顶部 GPA 卡片显示内容：'gpa'=平均绩点（默认） / 'overall'=学业总评成绩 */
  static readonly KEY_GPA_CARD_MODE: string = 'gpa_card_mode';
  /** 学业页走势图指标：'gpa'=学期均绩点（默认） / 'score'=学期加权均分（学业总评口径） */
  static readonly KEY_TREND_METRIC: string = 'trend_metric';
  /** 学业页走势图形态：'bar'=柱状（默认） / 'line'=折线 */
  static readonly KEY_TREND_STYLE: string = 'trend_style';

  /** 用户主动选定的考试 id（空串表示用最近一场未开始的考试） */
  static setPickedExamId(id: string): void {
    DataStore.put(DataStore.KEY_PICKED_EXAM, id);
  }

  /** 读取用户主动选定的考试 id */
  static getPickedExamId(): string {
    return DataStore.get(DataStore.KEY_PICKED_EXAM);
  }

  // 课程表设置（背景图、网格虚线、课程名→颜色索引）
  static readonly KEY_SCHEDULE_BG: string = 'schedule_bg';
  static readonly KEY_SCHEDULE_DASHED: string = 'schedule_dashed';
  static readonly KEY_SCHEDULE_CFG: string = 'schedule_cfg';
  static readonly KEY_COURSE_COLOR_MAP: string = 'course_color_map';
  /** 课程独立颜色：课程名 → 自定义 hex（3 套 × 20 色选择器，空=按课程名 hash 默认） */
  static readonly KEY_COURSE_CUSTOM_COLOR: string = 'course_custom_color';
  /**
   * 同时段同名课程是否合并为一条（2.10.43 新增，**默认开启**）。
   *
   * 场景：教务把一门课按「教学班」拆成多条返回（同一天同一节、课名相同，
   * 但教师 / 教室不同，例如分批次实验）。不合并时课表格子会叠出两张卡，
   * 用户以为课表出错了；合并后显示为「张三 / 李四」「A101 / B203」。
   */
  static readonly KEY_COURSE_MERGE_SAME: string = 'course_merge_same';

  /**
   * 读取「同时段同名课程合并」开关。
   *
   * ⚠ 用 `!== '0'` 而不是 `=== '1'`：键从没写过时必须返回 true（默认开启），
   * 只有用户**显式关过**（写了 '0'）才是关。
   */
  static courseMergeSame(): boolean {
    return DataStore.get(DataStore.KEY_COURSE_MERGE_SAME) !== '0';
  }

  static setCourseMergeSame(on: boolean): void {
    DataStore.put(DataStore.KEY_COURSE_MERGE_SAME, on ? '1' : '0');
  }

  /** 设置课程表背景图（base64 编码的 JPEG/PNG），空串表示恢复默认 */
  static setScheduleBg(b64: string): void {
    DataStore.put(DataStore.KEY_SCHEDULE_BG, b64);
  }

  /** 读取课程表背景图（空串=无背景） */
  static getScheduleBg(): string {
    return DataStore.get(DataStore.KEY_SCHEDULE_BG);
  }



  /** 保存课程表完整自定义配置（JSON，见 ScheduleConfig） */
  static setScheduleCfg(json: string): void {
    DataStore.put(DataStore.KEY_SCHEDULE_CFG, json);
  }


  /** 读取课程独立颜色 JSON（课程名 → hex 的 Record 序列化，空串=无自定义） */
  static getCourseCustomColors(): string {
    return DataStore.get(DataStore.KEY_COURSE_CUSTOM_COLOR);
  }

  /** 保存课程独立颜色 JSON */
  static setCourseCustomColors(json: string): void {
    DataStore.put(DataStore.KEY_COURSE_CUSTOM_COLOR, json);
  }

  /**
   * 登录方式：
   *  - 'auto'   = 新版：冷启动自动用保存的账号密码重新登录（推荐，默认）
   *  - 'legacy' = 旧版：冷启动不重新登录（保留会话过期可能导致功能不可用）
   *  - ''       = 用户尚未选择（首次启用时由 LoginView 询问）
   */
  static readonly KEY_LOGIN_MODE: string = 'login_mode';

  /** 设置登录方式（auto/legacy） */
  static setLoginMode(mode: string): void {
    DataStore.put(DataStore.KEY_LOGIN_MODE, mode);
  }

  /** 读取登录方式，未选择时返回空串 */
  static getLoginMode(): string {
    return DataStore.get(DataStore.KEY_LOGIN_MODE);
  }

  /**
   * 「重登方式」是否由用户**显式**选过（只在登录页的「更改重登方式」里写）。
   *
   * 存在的唯一理由：2.10.41 之前，选「统一身份认证」会把重登方式自动改成 legacy，
   * 而 legacy 会让 SessionWarmup / autoRecover 全部跳过 —— 相当于把手动重登设成了
   * 默认。迁移时必须只改"系统替用户设的"，不能把用户自己选的也翻掉。
   */
  static readonly KEY_LOGIN_MODE_EXPLICIT: string = 'login_mode_explicit';

  static setLoginModeExplicit(): void {
    DataStore.put(DataStore.KEY_LOGIN_MODE_EXPLICIT, '1');
  }

  static loginModeExplicit(): boolean {
    return DataStore.get(DataStore.KEY_LOGIN_MODE_EXPLICIT) === '1';
  }

  /** 迁移标记（每个装机只跑一次） */
  private static readonly KEY_LOGIN_MODE_21041: string = 'login_mode_fix_21041';

  /**
   * 2.10.41 一次性迁移：把"被登录系统顺手改成手动重登"的账号改回自动重登。
   *
   * 背景：旧 `setLoginSystem('service')` 会强制 `loginMode = 'legacy'`。南医大主路径
   * 正是统一身份认证，于是绝大多数用户的重登方式是 legacy ⇒
   *   · 冷启动 `SessionWarmup.shouldPrewarm()` 直接 false，CASTGC 免密桥接从不执行；
   *   · 掉线后 `autoRecoverIfNeeded()` 也不跑。
   * 用户看到的就是"关掉再开、或者断网恢复之后，必须手动点一次重新登录"。
   *
   * 只迁移 `legacy 且未显式选择过` 的账号；显式选过手动重登的保持不变。
   */
  static migrateLoginModeOnce(): void {
    if (DataStore.get(DataStore.KEY_LOGIN_MODE_21041) === '1') {
      return;
    }
    DataStore.put(DataStore.KEY_LOGIN_MODE_21041, '1');
    if (DataStore.getLoginMode() === 'legacy' && !DataStore.loginModeExplicit()) {
      DataStore.setLoginMode('auto');
    }
  }

  /** 记录当前登录方式（pwd/web） */
  static setLoginMethod(method: string): void {
    DataStore.put(DataStore.KEY_LOGIN_METHOD, method);
  }

  /** 读取当前登录方式，未知返回空串 */
  static getLoginMethod(): string {
    return DataStore.get(DataStore.KEY_LOGIN_METHOD);
  }

  /** 是否已同意隐私协议 */
  static isPrivacyAgreed(): boolean {
    return DataStore.get(DataStore.KEY_PRIVACY_AGREED) === '1';
  }

  /** 设置隐私协议已同意（写入同意时间，供协议页右下角展示） */
  static setPrivacyAgreed(): void {
    const ts: string = DateUtil.formatCn(new Date());
    DataStore.put(DataStore.KEY_PRIVACY_AGREED, '1');
    DataStore.put(DataStore.KEY_PRIVACY_AGREED_AT, ts);
  }

  /** 取消隐私同意（清空同意标记与时间；下次启动重新弹出引导） */
  static clearPrivacyAgreed(): void {
    DataStore.put(DataStore.KEY_PRIVACY_AGREED, '');
    DataStore.put(DataStore.KEY_PRIVACY_AGREED_AT, '');
  }

  /** 读取同意时间（未同意返回空串） */
  static getPrivacyAgreedAt(): string {
    return DataStore.get(DataStore.KEY_PRIVACY_AGREED_AT);
  }

  /** 账号风控提醒是否已展示过（首次启动，开发者声明之后） */
  static isRiskTipShown(): boolean {
    return DataStore.get(DataStore.KEY_RISK_TIP_SHOWN) === '1';
  }

  /** 标记风控提醒已展示 */
  static setRiskTipShown(): void {
    DataStore.put(DataStore.KEY_RISK_TIP_SHOWN, '1');
  }

  /** 开发者声明是否已展示过（同意隐私后首次点击弹出，仅一次） */
  static isDeclarationShown(): boolean {
    return DataStore.get(DataStore.KEY_DECLARATION_SHOWN) === '1';
  }

  /** 标记开发者声明已展示 */
  static setDeclarationShown(): void {
    DataStore.put(DataStore.KEY_DECLARATION_SHOWN, '1');
  }

  // ── 全局壁纸（我的页选择，主界面背景；b1~b6 预置，c:<path> 相册导入，'none'=未启用）──
  static readonly KEY_WALLPAPER: string = 'wallpaper_id';

  /** 保存当前壁纸 id（空串/'none'=未启用） */
  static saveWallpaper(id: string): void {
    DataStore.put(DataStore.KEY_WALLPAPER, id);
  }

  /** 读取当前壁纸 id（空串=未设置，默认 'none' 由调用方兜底） */
  static loadWallpaper(): string {
    return DataStore.get(DataStore.KEY_WALLPAPER);
  }

  // ── 壁纸蒙版（可读性遮罩）开关：'1'=开（默认） / '0'=关 ──
  static readonly KEY_WALLPAPER_MASK: string = 'wallpaper_mask';

  static wallpaperMaskOn(): boolean {
    return DataStore.get(DataStore.KEY_WALLPAPER_MASK) !== '0';
  }

  static setWallpaperMask(on: boolean): void {
    DataStore.put(DataStore.KEY_WALLPAPER_MASK, on ? '1' : '0');
  }

  // ── 壁纸图像地址（用户填写的 URL；保存后每天自动下载新壁纸）──
  static readonly KEY_WALLPAPER_URL: string = 'wallpaper_url';
  static readonly KEY_WALLPAPER_URL_DATE: string = 'wallpaper_url_date';

  static saveWallpaperUrl(url: string): void {
    DataStore.put(DataStore.KEY_WALLPAPER_URL, url);
  }

  static loadWallpaperUrl(): string {
    return DataStore.get(DataStore.KEY_WALLPAPER_URL);
  }

  /** 记录最近一次自动/手动按 URL 更新壁纸的日期（YYYY-MM-DD） */
  static setWallpaperUrlDate(date: string): void {
    DataStore.put(DataStore.KEY_WALLPAPER_URL_DATE, date);
  }

  static loadWallpaperUrlDate(): string {
    return DataStore.get(DataStore.KEY_WALLPAPER_URL_DATE);
  }

  // ── 深色模式（开关，默认浅色）──
  static readonly KEY_DARK: string = 'dark_mode';

  /** 是否深色模式（未设置时默认为浅色） */
  /** 是否已手动设置过深色模式（'1'/'0'；空 = 未设置，跟随系统） */
  static hasDarkSetting(): boolean {
    const v: string = DataStore.get(DataStore.KEY_DARK);
    return v === '1' || v === '0';
  }

  static isDarkOn(): boolean {
    return DataStore.get(DataStore.KEY_DARK) === '1';
  }

  /** 设置深色模式 */
  static setDark(on: boolean): void {
    DataStore.put(DataStore.KEY_DARK, on ? '1' : '0');
  }

  // ── 顶栏样式：'new' 渐变(默认) / 'legacy' 旧版 1.3.1 实色 / 'clear' 透明无色 ──
  static readonly KEY_BAR_STYLE: string = 'bar_style';

  /**
   * 白名单化读写。
   *
   * 这两个方法以前是「不是 legacy 就当 new」的二值三元——加第三档 'clear' 时如果只改
   * UI 不改这里，点了「透明无色」会被存成 'new'，读回来也是 'new'，表现就是
   * **胶囊高亮闪一下又跳回渐变**。所以读写两侧都必须走同一张白名单。
   */
  static barStyle(): string {
    const raw: string = DataStore.get(DataStore.KEY_BAR_STYLE);
    return DataStore.normBarStyle(raw);
  }

  static setBarStyle(style: string): void {
    DataStore.put(DataStore.KEY_BAR_STYLE, DataStore.normBarStyle(style));
  }

  /** 非法/历史脏值一律回落 'new'（默认渐变） */
  private static normBarStyle(v: string): string {
    return (v === 'legacy' || v === 'clear') ? v : 'new';
  }

  // ── 沉浸光感（系统材质）开关：'1'=开 / '0'=关（**默认开**）──
  static readonly KEY_IMMERSIVE: string = 'immersive_effect';

  /**
   * 沉浸光感开关（外观设置主开关，**默认开启**）。
   *
   * 2.10.19 起默认开：本工程已全面按材质三区域重做卡片（见 GlassMaterial），
   * 关掉之后整套视觉会退化成纯色块，新用户第一眼看到的是「没做完的界面」。
   * 与 `SystemMaterial.immersiveOn()`（AppStorage 缺失按开）对齐，避免两处默认值打架。
   *
   * ⚠ 与其它布尔设置一样用 `!== '0'` 而不是 `=== '1'`：只有显式关过的人才该是关，
   *   缺失 / 脏数据一律按开处理。
   */
  static immersiveOn(): boolean {
    return DataStore.get(DataStore.KEY_IMMERSIVE) !== '0';
  }

  /** 沉浸光感风险提示已确认（首次开启弹窗确认过一次后不再提示） */
  static readonly KEY_IMMERSIVE_HINT: string = 'immersive_hint_shown';

  /**
   * 风险提示是否已确认（**默认已确认**）。
   *
   * 默认开启后，用户并没有主动打开过任何东西，不该在首次进入外观页时被一个
   * 「开启后可能发热」的确认弹窗拦住 —— 那个弹窗只在**用户手动打开**开关时才需要。
   * 因此未写入时按「已确认」处理，不再弹窗。
   */
  static immersiveHintShown(): boolean {
    return DataStore.get(DataStore.KEY_IMMERSIVE_HINT) !== '0';
  }

  static markImmersiveHintShown(): void {
    DataStore.put(DataStore.KEY_IMMERSIVE_HINT, '1');
  }

  /** 一次性默认值迁移标记（2.10.19：沉浸光感 / 底栏自动隐藏 改为默认开） */
  static readonly KEY_UI_DEFAULTS_219: string = 'ui_defaults_219';

  /**
   * 把两项「新默认值」在本机落地一次。
   *
   * 只改 getter 的默认分支（`!== '0'`）对**存量用户无效**：这两个键在旧版本里
   * 只要被写过一次（用户关过就是 '0'，开过就是 '1'），默认分支就永远走不到，
   * 升级后设置页里还是关的，看起来像没改。
   *
   * 所以这里做一次性迁移，写完标记后永不再碰 —— 用户之后怎么调都尊重。
   * ⚠ 不要把这个方法挪到别处重复调用；它靠标记自身保证幂等。
   */
  static applyUiDefaultsOnce(): void {
    if (DataStore.get(DataStore.KEY_UI_DEFAULTS_219) === '1') {
      return;
    }
    DataStore.put(DataStore.KEY_IMMERSIVE, '1');
    DataStore.put(DataStore.KEY_NAV_AUTO_HIDE, '1');
    DataStore.put(DataStore.KEY_UI_DEFAULTS_219, '1');
  }

  static setImmersive(on: boolean): void {
    DataStore.put(DataStore.KEY_IMMERSIVE, on ? '1' : '0');
  }

  // ── 顶栏副标题颜色（空 = 自动，按顶栏样式/深浅决定）──
  static readonly KEY_SUBTITLE_COLOR: string = 'subtitle_color';

  static subtitleColor(): string {
    return DataStore.get(DataStore.KEY_SUBTITLE_COLOR);
  }

  static setSubtitleColor(color: string): void {
    DataStore.put(DataStore.KEY_SUBTITLE_COLOR, color);
  }

  // ── 外观设置组合（背景 + 顶栏颜色 + 副标题颜色）──
  static readonly KEY_THEME_COMBOS: string = 'theme_combos';

  /** 已保存的组合列表 */
  static combos(): ThemeCombo[] {
    const raw: string = DataStore.get(DataStore.KEY_THEME_COMBOS);
    if (raw.length === 0) {
      return [];
    }
    try {
      return JSON.parse(raw) as ThemeCombo[];
    } catch (e) {
      return [];
    }
  }

  /** 保存组合（同名覆盖；新组合插到最前，保存后立即可见、不用翻到列表底部） */
  static saveCombo(c: ThemeCombo): void {
    const list: ThemeCombo[] = DataStore.combos();
    const out: ThemeCombo[] = [c];
    for (let i = 0; i < list.length; i++) {
      if (list[i].name !== c.name) {
        out.push(list[i]);
      }
    }
    DataStore.put(DataStore.KEY_THEME_COMBOS, JSON.stringify(out));
  }

  /** 删除组合（按名称） */
  static removeCombo(name: string): void {
    const list: ThemeCombo[] = DataStore.combos();
    const out: ThemeCombo[] = [];
    for (let i = 0; i < list.length; i++) {
      if (list[i].name !== name) {
        out.push(list[i]);
      }
    }
    DataStore.put(DataStore.KEY_THEME_COMBOS, JSON.stringify(out));
  }

  /** 记录一次成功登录的账号（去重、置顶、最多保留 8 个，密码 base64+XOR 编码存储） */
  static addAccount(account: string, password: string): void {
    if (account.length === 0) {
      return;
    }
    const list: Record<string, string>[] = DataStore.getAccountList();
    const filtered: Record<string, string>[] = [];
    for (const a of list) {
      if (a['account'] !== account) {
        filtered.push(a);
      }
    }
    filtered.unshift({ 'account': account, 'password': DataStore.encodePwd(password) });
    while (filtered.length > 8) {
      filtered.pop();
    }
    DataStore.put(DataStore.KEY_ACCOUNTS, JSON.stringify(filtered));
    DataStore.put(DataStore.KEY_LAST_ACCOUNT, account);
  }

  /** 读取历史账号列表（每项包含 account + 加密后的 password） */
  static getAccountList(): Record<string, string>[] {
    const raw: string = DataStore.get(DataStore.KEY_ACCOUNTS);
    if (raw.length === 0) {
      return [];
    }
    interface AccountEntry {
      account: string;
      password: string;
    }
    try {
      const parsed: AccountEntry[] = JSON.parse(raw) as AccountEntry[];
      if (Array.isArray(parsed)) {
        const out: Record<string, string>[] = [];
        for (let i = 0; i < parsed.length; i++) {
          const e: AccountEntry = parsed[i];
          out.push({ 'account': e.account, 'password': e.password });
        }
        return out;
      }
      return [];
    } catch (e) {
      return [];
    }
  }


  /** 解密历史账号的密码 */
  static decodePwd(encoded: string): string {
    if (encoded.length === 0) {
      return '';
    }
    try {
      const buf: Uint8Array = DataStore.b64decode(encoded);
      let out: string = '';
      for (let i = 0; i < buf.length; i++) {
        out += String.fromCharCode(buf[i] ^ 0x5A);
      }
      return out;
    } catch (e) {
      return '';
    }
  }

  /** 加密密码（XOR 0x5A + base64，仅本地基础防护） */
  static encodePwd(pwd: string): string {
    if (pwd.length === 0) {
      return '';
    }
    const bytes: Uint8Array = new Uint8Array(pwd.length);
    for (let i = 0; i < pwd.length; i++) {
      bytes[i] = pwd.charCodeAt(i) ^ 0x5A;
    }
    return DataStore.b64encode(bytes);
  }

  private static b64encode(bytes: Uint8Array): string {
    const chars: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    let result: string = '';
    let i: number = 0;
    for (; i + 2 < bytes.length; i += 3) {
      const triplet: number = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
      result += chars.charAt((triplet >> 18) & 0x3F) + chars.charAt((triplet >> 12) & 0x3F) +
        chars.charAt((triplet >> 6) & 0x3F) + chars.charAt(triplet & 0x3F);
    }
    if (i < bytes.length) {
      const rem: number = bytes.length - i;
      if (rem === 1) {
        const b1: number = bytes[i];
        result += chars.charAt((b1 >> 2) & 0x3F) + chars.charAt((b1 << 4) & 0x3F) + '==';
      } else {
        const b1: number = bytes[i];
        const b2: number = bytes[i + 1];
        result += chars.charAt((b1 >> 2) & 0x3F) + chars.charAt(((b1 << 4) | (b2 >> 4)) & 0x3F) +
          chars.charAt((b2 << 2) & 0x3F) + '=';
      }
    }
    return result;
  }

  private static b64decode(text: string): Uint8Array {
    const chars: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    const lookup: Record<string, number> = {};
    for (let i = 0; i < chars.length; i++) {
      lookup[chars.charAt(i)] = i;
    }
    const cleaned: string = text.replace(/[^A-Za-z0-9+/=]/g, '');
    const len: number = cleaned.length;
    let outLen: number = Math.floor((len * 3) / 4);
    if (cleaned.charAt(len - 1) === '=') {
      outLen -= 1;
    }
    if (cleaned.charAt(len - 2) === '=') {
      outLen -= 1;
    }
    const out: Uint8Array = new Uint8Array(outLen);
    let p: number = 0;
    for (let i: number = 0; i < len; i += 4) {
      const c0: number = lookup[cleaned.charAt(i)] ?? 0;
      const c1: number = lookup[cleaned.charAt(i + 1)] ?? 0;
      const c2: number = lookup[cleaned.charAt(i + 2)] ?? 0;
      const c3: number = lookup[cleaned.charAt(i + 3)] ?? 0;
      const triple: number = (c0 << 18) | (c1 << 12) | ((c2 & 0x3F) << 6) | (c3 & 0x3F);
      if (p < outLen) {
        out[p++] = (triple >> 16) & 0xFF;
      }
      if (p < outLen) {
        out[p++] = (triple >> 8) & 0xFF;
      }
      if (p < outLen) {
        out[p++] = triple & 0xFF;
      }
    }
    return out;
  }


  // ── 数据缓存（登录成功后 refreshAll 写入，各页启动读）──
  static readonly KEY_PROFILE: string = 'cache_profile';
  static readonly KEY_COURSES: string = 'cache_courses';
  static readonly KEY_TERM_SCORES: string = 'cache_term_scores';
  static readonly KEY_EXAMS: string = 'cache_exams';
  static readonly KEY_ACADEMIC: string = 'cache_academic';
  /** 总体成绩（累计统计 + 课程明细）缓存，移植自参考项目的成绩「总体」 */
  static readonly KEY_OVERALL_GRADES: string = 'cache_overall_grades';
  /** 等级考试成绩缓存（LevelExamSummary JSON：CET4/CET6/计算机等级最优成绩与通过判定） */
  static readonly KEY_LEVEL_EXAMS: string = 'cache_level_exams';
  /** 通知中心首屏（四源归并结果，NoticeFeed 本身全内存态，见 NoticeCenterPage） */
  static readonly KEY_NOTICE_CENTER: string = 'cache_notice_center_v1';
  /** 培养方案完成情况缓存（PlanProgress JSON：在读/未修/应修学分，教学执行计划 N153540 计算） */
  static readonly KEY_PLAN_PROGRESS: string = 'cache_plan_progress';
  /** 培养方案课程「手动已修」白名单（课程名数组 JSON，用户自定义，持久化） */
  static readonly KEY_PLAN_PASS_WHITELIST: string = 'plan_pass_whitelist';
  /** 抢课目标队列（GrabTarget[] JSON），对应参考项目 AcademicGrabQueueStore */
  static readonly KEY_GRAB_QUEUE: string = 'grab_queue';
  /** 抢课定时策略（GrabPolicy JSON）：间隔/最大轮次/成功后是否继续 */
  static readonly KEY_GRAB_POLICY: string = 'grab_policy';
  static readonly KEY_NOTICES: string = 'cache_notices';
  static readonly KEY_NOTICES_JWC: string = 'cache_notices_jwc'; // 教务处官网通知（最新两条）
  static readonly KEY_TEACHING_CAL: string = 'cache_teaching_cal'; // 校历缓存 key（清理缓存时一并清除）
  static readonly KEY_JWC_CAL: string = 'cache_jwc_cal_v2'; // 校历转换结果 v2（v1 内置数据开学日期有误，换键强制刷新）
  /**
   * 空闲教室：查询条件树（校区/楼号/场地类别）缓存。
   * 这些 <select> 选项一学期都不会变，离线时用静态表或这份缓存都能正常选条件。
   */
  static readonly KEY_EMPTY_COND: string = 'cache_empty_room_cond';
  /**
   * 空闲教室：最近一次**成功**查询结果（`{ sig, at, rooms }` JSON）。
   *
   * 这是全应用唯一「一次请求就是全部数据、且无法用本地推算」的功能：
   * 课表/成绩/考试离线时还能靠旧缓存，空教室离线时如果不存，
   * 页面只剩一句"查询异常"，等于功能不可用。存一份最近结果至少能回看。
   */
  static readonly KEY_EMPTY_ROOMS: string = 'cache_empty_rooms';
  // ── 课表本地改动（2026-10-29 / 2.4.0）──
  /** 单周调课覆盖层：Record<termId, CourseOverride[]> JSON（只存 diff，不存整份课表） */
  static readonly KEY_COURSE_OVERRIDES: string = 'course_overrides';
  /** 本机新建的课程（不来自教务）：Record<termId, CourseItem[]> JSON */
  static readonly KEY_LOCAL_COURSES: string = 'course_local';
  /** 导入的他人课表（ShareScheduleStore JSON） */
  static readonly KEY_SHARED_SCHEDULE: string = 'course_share_import';
  /** 是否正在显示导入的课表（'1' / '0'，关闭时不删数据，便于再切回） */
  static readonly KEY_SHARED_SCHEDULE_ON: string = 'course_share_on';
  static readonly KEY_PHOTO: string = 'cache_photo';
  static readonly KEY_CACHE_TIME: string = 'cache_time';

  // ── 通知与提醒（2026-10 新增）──
  static readonly KEY_NOTIFY_MASTER: string = 'notify_master';
  static readonly KEY_NOTIFY_CLASS: string = 'notify_class_remind';
  static readonly KEY_NOTIFY_LIVE: string = 'notify_live_view';
  static readonly KEY_NOTIFY_GRACE: string = 'notify_liveview_grace';
  static readonly KEY_NOTIFY_SCORE: string = 'notify_score';
  static readonly KEY_NOTIFY_NOTICE: string = 'notify_notice';
  static readonly KEY_NOTIFY_EXAM: string = 'notify_exam';
  static readonly KEY_NOTIFY_BG: string = 'notify_bg_refresh';
  /**
   * 后台「保持登录态」开关（默认开）。
   *
   * 必须与 `notify_bg_refresh` 分开：后者的语义是「后台拉数据并发通知」，
   * 属于会被用户主动关掉的打扰；而登录态维护不发通知、只做静默重建，
   * 关掉它用户唯一能感知到的是「下次打开又要登录」。混在同一个开关里，
   * 等价于「关掉推送 ⇒ 永远掉线」。
   */
  static readonly KEY_NOTIFY_BG_SESSION: string = 'notify_bg_session';
  /**
   * 通知**内容**是否显示明细（'1' 显示 / '0' 脱敏，默认 '0' 脱敏）。
   *
   * 成绩/公告/考试这三类通知的正文原本会写出课程名、通知标题、考场地点，
   * 这些内容会原样落在**锁屏**上 —— 手机放在桌上、旁边有人，等于把成绩单推送给他看。
   * 默认改为泛化文案（「有 3 门成绩公布」），需要明细的用户可在通知设置里打开。
   */
  static readonly KEY_NOTIFY_DETAIL: string = 'notify_detail';
  static readonly KEY_NOTIFY_LEAD: string = 'notify_lead_min';
  /** 考试实况窗提前量（分钟，默认 120）：与「考试提醒写系统日历」的 7/3/1 天互不相干 */
  static readonly KEY_NOTIFY_EXAM_LEAD: string = 'notify_exam_lead_min';
  static readonly KEY_NOTIFY_HORIZON: string = 'notify_horizon_days';
  static readonly KEY_NOTIFY_LAST_ERROR: string = 'notify_last_error';
  static readonly KEY_NOTIFY_SESSION_DATE: string = 'notify_session_alert_date';
  static readonly KEY_NOTIFY_PENDING_STOP: string = 'notify_pending_stop';
  static readonly KEY_NOTIFY_LV_UNSUPPORTED: string = 'notify_lv_unsupported_at';
  static readonly KEY_NOTIFY_SNAPSHOT: string = 'notify_snapshot';
  /**
   * 课前提醒走哪条通道：'auto'（默认）/ 'calendar' / 'proxy'。
   *
   * 为什么需要用户可选：手机 / 平板上的代理提醒受"管控"，没在 AGC 开通权益时
   * 发布第一条就抛 1700002（= 上限被当成 0）。日历通道不需要任何审核，
   * 但会把课程写进系统日历 —— 有人愿意等权益，有人只想马上能收到，得让他们选。
   */
  static readonly KEY_NOTIFY_CHANNEL: string = 'notify_channel';
  /**
   * auto 模式下**探测出来的**实际通道：'calendar' / 'proxy' / ''（还没探测）。
   *
   * 一旦探测到代理提醒被管控就记下来，后续直接走日历，
   * 不再每次都先提交一次注定失败的发布。
   */
  static readonly KEY_NOTIFY_CHANNEL_FIXED: string = 'notify_channel_fixed';
  /** 当前展示中的实况窗：'id|key'（进程重启后接管/停止用；不参与备份） */
  static readonly KEY_NOTIFY_LV_ACTIVE: string = 'notify_lv_active';
  /**
   * 课表最近一次成功拉取的标记：'<termId>|<yyyy-MM-dd>'。
   * 用途：课表**每天只自动查询识别一次**（同一天内直接读缓存），
   * 需要立即更新时由课表的刷新按钮强制重取。
   */
  static readonly KEY_COURSES_FETCH: string = 'cache_courses_fetch';

  /** 缓存学生信息到本地 */
  static cacheProfile(profile: UserProfile | null): void {
    if (profile === null) {
      DataStore.remove(DataStore.KEY_PROFILE);
      return;
    }
    DataStore.put(DataStore.KEY_PROFILE, JSON.stringify(profile));
  }

  /** 读取缓存的学生信息，无则返回 null */
  static loadCachedProfile(): UserProfile | null {
    const raw: string = DataStore.get(DataStore.KEY_PROFILE);
    if (raw.length === 0) {
      return null;
    }
    try {
      return JSON.parse(raw) as UserProfile;
    } catch (e) {
      return null;
    }
  }

  // 南医新闻收藏（title/url/date/thumb 的 JSON 数组，按收藏时间倒序）
  static readonly KEY_NEWS_FAVS: string = 'news_favs';
  /** 收藏变化信号（AppStorage）：收藏/取消收藏后写入时间戳，新闻页「收藏」板块据此即时刷新 */
  static readonly KEY_NEWS_FAV_VERSION: string = 'newsFavVersion';

  /** 读取收藏的新闻列表（NewsItem 序列化数组，按收藏时间倒序） */
  static loadNewsFavs(): string[] {
    const raw: string = DataStore.get(DataStore.KEY_NEWS_FAVS);
    if (raw.length === 0) {
      return [];
    }
    try {
      const parsed: string[] = JSON.parse(raw) as string[];
      return Array.isArray(parsed) ? parsed : [];
    } catch (e) {
      return [];
    }
  }

  /** 保存收藏列表（内部：整表覆盖） */
  private static saveNewsFavs(list: string[]): void {
    DataStore.put(DataStore.KEY_NEWS_FAVS, JSON.stringify(list));
  }

  /** 是否已收藏（按 url 判断） */
  static isNewsFav(url: string): boolean {
    if (url.length === 0) {
      return false;
    }
    const list: string[] = DataStore.loadNewsFavs();
    for (const raw of list) {
      try {
        const it: Record<string, string> = JSON.parse(raw) as Record<string, string>;
        if (it['url'] === url) {
          return true;
        }
      } catch (e) {
        // ignore
      }
    }
    return false;
  }

  /** 收藏一篇新闻（传 NewsItem 关键字段 JSON；已收藏则忽略，返回是否新增） */
  static addNewsFav(itemJson: string): boolean {
    if (itemJson.length === 0) {
      return false;
    }
    let url: string = '';
    try {
      const it: Record<string, string> = JSON.parse(itemJson) as Record<string, string>;
      url = it['url'] ?? '';
    } catch (e) {
      return false;
    }
    if (url.length === 0) {
      return false;
    }
    if (DataStore.isNewsFav(url)) {
      return false;
    }
    const list: string[] = DataStore.loadNewsFavs();
    list.unshift(itemJson); // 新收藏置顶
    DataStore.saveNewsFavs(list);
    // 收藏变化信号：通知新闻页「收藏」板块即时刷新（TabContent.onAppear 仅首次触发）
    AppStorage.setOrCreate(DataStore.KEY_NEWS_FAV_VERSION, Date.now());
    return true;
  }

  /** 取消收藏（按 url 移除） */
  static removeNewsFav(url: string): void {
    if (url.length === 0) {
      return;
    }
    const list: string[] = DataStore.loadNewsFavs();
    const filtered: string[] = [];
    for (const raw of list) {
      try {
        const it: Record<string, string> = JSON.parse(raw) as Record<string, string>;
        if (it['url'] !== url) {
          filtered.push(raw);
        }
      } catch (e) {
        filtered.push(raw);
      }
    }
    DataStore.saveNewsFavs(filtered);
    // 收藏变化信号（同上）
    AppStorage.setOrCreate(DataStore.KEY_NEWS_FAV_VERSION, Date.now());
  }

  /** 以 JSON 字符串形式缓存数据 */
  static cacheJSON(key: string, value: string): void {
    DataStore.put(key, value);
    const stamp: string = `${Date.now()}`;
    // 分键时间戳：JwApi 的各个内存层只认自己那个键的戳，
    // 否则「写课表」会让成绩/考试/通知的内存层一起失效（下次读取全部重新 parse 上百 KB）。
    DataStore.put(`${DataStore.KEY_CACHE_TIME}:${key}`, stamp);
    // 全局戳保留：仍用于「本地是否存在任何缓存」这类粗粒度判断
    DataStore.put(DataStore.KEY_CACHE_TIME, stamp);
  }

  /** 某缓存键的写入时间戳（无则返回空串）；供内存层判断是否需要重新解析 */
  static cacheStamp(key: string): string {
    return DataStore.get(`${DataStore.KEY_CACHE_TIME}:${key}`);
  }

  /** 清掉全部分键时间戳（清空缓存时调用，避免内存层拿着旧戳继续用已删数据） */
  static clearCacheStamps(): void {
    DataStore.removeByPrefix(`${DataStore.KEY_CACHE_TIME}:`);
  }

  /**
   * 读取 JSON 字符串缓存，无则返回空串。
   *
   * 大值（走 kv_big 文件的那些）会额外做一次完整性校验：写文件是原子的（tmp → rename），
   * 但**旧版本留下的半截文件**、以及外部存储异常仍可能让主文件不可解析。
   * 此时回退 `.bak`（上一次写入前的完整副本）。刻意**不写回**：写回会先备份当前
   * （已损坏的）主文件、把好的 .bak 冲掉，反而丢掉唯一的可用数据。
   */
  static loadJSON(key: string): string {
    const v: string = DataStore.get(key);
    if (v.length <= DataStore.PREF_VALUE_MAX || DataStore.isJson(v)) {
      return v;
    }
    const bak: string = DataStore.readBigBackup(key);
    if (bak.length > 0 && DataStore.isJson(bak)) {
      return bak;
    }
    return v;
  }

  /** 字符串是否是可解析的 JSON（大值完整性校验用） */
  private static isJson(s: string): boolean {
    if (s.length === 0) {
      return false;
    }
    try {
      JSON.parse(s);
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 读大值文件的上一版备份（不存在返回空串） */
  private static readBigBackup(key: string): string {
    const p: string = DataStore.bigPath(key);
    if (p.length === 0) {
      return '';
    }
    try {
      const bak: string = `${p}.bak`;
      if (fileIo.accessSync(bak)) {
        return fileIo.readTextSync(bak);
      }
    } catch (e) {
      // ignore
    }
    return '';
  }

  /** 读取培养方案「手动已修」白名单（课程名数组），无则空数组 */
  static planPassWhitelist(): string[] {
    const raw: string = DataStore.get(DataStore.KEY_PLAN_PASS_WHITELIST);
    if (raw.length === 0) {
      return [];
    }
    try {
      const arr: string[] = JSON.parse(raw) as string[];
      return Array.isArray(arr) ? arr : [];
    } catch (e) {
      return [];
    }
  }

  /** 添加课程到「手动已修」白名单（去重），返回最新白名单 */
  static addPlanPassCourse(name: string): string[] {
    const list: string[] = DataStore.planPassWhitelist();
    if (name.length === 0 || list.indexOf(name) >= 0) {
      return list;
    }
    list.push(name);
    DataStore.put(DataStore.KEY_PLAN_PASS_WHITELIST, JSON.stringify(list));
    return list;
  }

  /** 从「手动已修」白名单移除课程，返回最新白名单 */
  static removePlanPassCourse(name: string): string[] {
    const list: string[] = DataStore.planPassWhitelist();
    const next: string[] = [];
    for (const n of list) {
      if (n !== name) {
        next.push(n);
      }
    }
    DataStore.put(DataStore.KEY_PLAN_PASS_WHITELIST, JSON.stringify(next));
    return next;
  }

  // 应用级共享网页浏览历史（持久化：重启后保留）
  static readonly KEY_WEB_HISTORY: string = 'web_history';
  /** 新闻页：是否获取封面缩略图（'1'=开（默认） / '0'=关） */
  static readonly KEY_NEWS_THUMB: string = 'news_thumb';

  /** 是否获取新闻封面缩略图（默认开启；'0' 时关闭，节省流量） */
  static newsThumbOn(): boolean {
    return DataStore.get(DataStore.KEY_NEWS_THUMB) !== '0';
  }

  static setNewsThumb(on: boolean): void {
    DataStore.put(DataStore.KEY_NEWS_THUMB, on ? '1' : '0');
  }

  // 学院公告订阅：订阅的学院域名列表（如 ["jcyxy.njmu.edu.cn","gwxy.njmu.edu.cn"]）
  static readonly KEY_COLLEGE_SUBS: string = 'college_subs';

  /** 读取已订阅的学院域名列表 */
  static loadCollegeSubs(): string[] {
    const raw: string = DataStore.get(DataStore.KEY_COLLEGE_SUBS);
    if (raw.length === 0) {
      return [];
    }
    try {
      const parsed: string[] = JSON.parse(raw) as string[];
      return Array.isArray(parsed) ? parsed : [];
    } catch (e) {
      return [];
    }
  }

  /** 订阅/取消订阅学院（返回是否新增） */
  static toggleCollegeSub(domain: string): boolean {
    if (domain.length === 0) {
      return false;
    }
    const list: string[] = DataStore.loadCollegeSubs();
    const idx: number = list.indexOf(domain);
    if (idx >= 0) {
      list.splice(idx, 1);
      DataStore.put(DataStore.KEY_COLLEGE_SUBS, JSON.stringify(list));
      return false;
    }
    list.push(domain);
    DataStore.put(DataStore.KEY_COLLEGE_SUBS, JSON.stringify(list));
    return true;
  }

  /** 新闻页：内容背景大卡片（'1'=开（默认） / '0'=关） */
  static readonly KEY_NEWS_BG_CARD: string = 'news_bg_card';

  /** 新闻内容背景大卡片是否显示（默认开启） */
  static newsBgCardOn(): boolean {
    return DataStore.get(DataStore.KEY_NEWS_BG_CARD) !== '0';
  }

  static setNewsBgCard(on: boolean): void {
    DataStore.put(DataStore.KEY_NEWS_BG_CARD, on ? '1' : '0');
  }

  /** 读取共享网页历史 JSON 数组（未记录返回空串） */
  static loadWebHistoryJson(): string {
    return DataStore.get(DataStore.KEY_WEB_HISTORY);
  }

  /** 保存共享网页历史 JSON 数组（空串=清空） */
  static saveWebHistoryJson(json: string): void {
    DataStore.put(DataStore.KEY_WEB_HISTORY, json);
  }

  // ══════════════════════════════════════════════════════════════
  // 外观设置（移植自参考项目 miha_hm：卡片沾色 / 主题色流光 /
  // 卡片流光触感 / 高权限自定义主题色 / 字体管理）
  // 对应参考文件：miha_hm `utils/DesignTokens.ets`（键名与默认值）+ `pages/AppearanceSettingsPage.ets`
  // 全部为「开关型」或「字符串型」持久化，配合 AppStorage 实时联动。
  // ══════════════════════════════════════════════════════════════

  // ── 卡片沾色：开启后所有卡片底色混入 10% 主题色 ──
  static readonly KEY_CARD_TINT: string = 'card_tint';

  /** 卡片沾色是否开启（默认关闭） */
  static cardTintOn(): boolean {
    return DataStore.get(DataStore.KEY_CARD_TINT) === '1';
  }

  static setCardTint(on: boolean): void {
    DataStore.put(DataStore.KEY_CARD_TINT, on ? '1' : '0');
  }

  // ── 主题色流光：开启后按压沉浸光感卡片的流光/光晕改用主题色 ──
  static readonly KEY_PRESS_GLOW: string = 'immersive_press_glow';

  /** 主题色流光是否开启（默认开启，与参考项目一致） */
  static pressGlowOn(): boolean {
    return DataStore.get(DataStore.KEY_PRESS_GLOW) !== '0';
  }

  static setPressGlow(on: boolean): void {
    DataStore.put(DataStore.KEY_PRESS_GLOW, on ? '1' : '0');
  }

  // ── 按压缩放强度：0 关 / 1 轻 / 2 中 / 3 重（缺省 1 = 与历史行为一致）──
  static readonly KEY_PRESS_LEVEL: string = 'press_level';

  static pressLevel(): number {
    const raw: string = DataStore.get(DataStore.KEY_PRESS_LEVEL);
    if (raw === undefined || raw === null || raw.length === 0) {
      return 1;
    }
    const n: number = parseInt(raw, 10);
    if (isNaN(n) || n < 0) {
      return 1;
    }
    return n > 3 ? 3 : n;
  }

  static setPressLevel(v: number): void {
    const n: number = v < 0 ? 0 : (v > 3 ? 3 : v);
    DataStore.put(DataStore.KEY_PRESS_LEVEL, `${n}`);
  }

  // ── 外观设置各分区的折叠状态（位掩码，一位一节）──
  //
  // 为什么要持久化：外观设置现在有 9 个分区，默认全展开要滚四屏。
  // 用户把不关心的几节收起来之后，退出再进来又全展开，等于每次都要重新收一遍 ——
  // 「设置要方便快捷直观」的直接反面。位掩码只存一个整数，读写都是一次 put/get。
  static readonly KEY_APPEARANCE_FOLD: string = 'appearance_fold';

  /**
   * 折叠位掩码（0 = 全部展开；异常值一律回落 0，宁可变回全展开也不要丢分区）。
   *
   * bit0 沉浸光感 / bit1 光感增强 / bit2 材质细节 / bit3 灰体文字 / bit4 交互与动画 /
   * bit5 主题色 / bit6 全局壁纸 / bit7 字体 / bit8 主题组合 —— 共 9 位 = 0x1FF。
   * ⚠ 掩码必须与 `WallpaperPage.foldMask()` 同步：少一位就是「收起状态存不下去」，
   *    真机表现是「收起来退出再进来又全展开」，而 UI 上看不出任何异常。
   */
  static appearanceFold(): number {
    const raw: string = DataStore.get(DataStore.KEY_APPEARANCE_FOLD);
    if (raw === undefined || raw === null || raw.length === 0) {
      return 0;
    }
    const n: number = parseInt(raw, 10);
    if (isNaN(n) || n < 0) {
      return 0;
    }
    // 只有 9 个分区（bit0~bit8），超出的位一律清掉，避免历史脏数据把新分区默认收起来
    return n & 0x1FF;
  }

  static setAppearanceFold(bits: number): void {
    DataStore.put(DataStore.KEY_APPEARANCE_FOLD, `${bits < 0 ? 0 : (bits & 0x1FF)}`);
  }

  // ── 卡片流光触感：关闭后按压卡片不再出现流光 ──
  static readonly KEY_CARD_GLOW_TOUCH: string = 'card_glow_touch';

  /** 卡片流光触感是否开启（默认开启） */
  static cardGlowTouchOn(): boolean {
    return DataStore.get(DataStore.KEY_CARD_GLOW_TOUCH) !== '0';
  }

  static setCardGlowTouch(on: boolean): void {
    DataStore.put(DataStore.KEY_CARD_GLOW_TOUCH, on ? '1' : '0');
  }

  // ── 高权限自定义主题色：开启后自定义 hex 也参与页面背景染色 ──
  static readonly KEY_CUSTOM_ACCENT_FULL: string = 'custom_accent_full';

  /** 高权限自定义主题色是否开启（默认关闭：仅内置主题色染背景） */
  static customAccentFullOn(): boolean {
    return DataStore.get(DataStore.KEY_CUSTOM_ACCENT_FULL) === '1';
  }

  static setCustomAccentFull(on: boolean): void {
    DataStore.put(DataStore.KEY_CUSTOM_ACCENT_FULL, on ? '1' : '0');
  }

  // ── 字体管理：字号 / 字重 / 中文族 / 英数族 / 已上传字体列表 ──
  static readonly KEY_FONT_MODE: string = 'font_mode';
  static readonly KEY_FONT_FAMILY_ZH: string = 'font_family_zh';
  static readonly KEY_FONT_FAMILY_EN: string = 'font_family_en';
  static readonly KEY_FONT_WEIGHT_MODE: string = 'font_weight_mode';
  static readonly KEY_FONT_WEIGHT_VALUE: string = 'font_weight_value';
  static readonly KEY_CUSTOM_FONTS: string = 'custom_fonts';
  /** 字号方案（follow=跟随系统 / custom=自定义）—— 移植自参考项目外观设置 */
  static readonly KEY_FONT_SIZE_MODE: string = 'font_size_mode';
  /** 自定义字号值（12~28，基准 16） */
  static readonly KEY_FONT_SIZE_VALUE: string = 'font_size_value';

  /** 保存字号方案（follow / custom） */
  static saveFontSizeMode(mode: string): void {
    DataStore.put(DataStore.KEY_FONT_SIZE_MODE, mode.length > 0 ? mode : 'follow');
  }

  /** 读取字号方案（默认 follow） */
  static fontSizeMode(): string {
    const v: string = DataStore.get(DataStore.KEY_FONT_SIZE_MODE);
    return v.length > 0 ? v : 'follow';
  }

  /** 保存自定义字号值（12~28 取整） */
  static saveFontSizeValue(v: number): void {
    DataStore.put(DataStore.KEY_FONT_SIZE_VALUE, `${Math.round(v)}`);
  }

  /** 读取自定义字号值（默认 16） */
  static fontSizeValue(): number {
    const v: number = Number.parseInt(DataStore.get(DataStore.KEY_FONT_SIZE_VALUE));
    if (isNaN(v) || v <= 0) {
      return 16;
    }
    return Math.max(12, Math.min(28, v));
  }

  /** 保存字体方案（preset=跟随系统 / zh-en=中英分设 / custom=自定义） */
  static saveFontMode(mode: string): void {
    DataStore.put(DataStore.KEY_FONT_MODE, mode.length > 0 ? mode : 'preset');
  }

  /** 读取字体方案（默认 preset） */
  static fontMode(): string {
    const v: string = DataStore.get(DataStore.KEY_FONT_MODE);
    return v.length > 0 ? v : 'preset';
  }

  /** 保存中文字体族（空串=跟随系统） */
  static saveFontFamilyZh(name: string): void {
    DataStore.put(DataStore.KEY_FONT_FAMILY_ZH, name);
  }

  /** 读取中文字体族（默认空串=跟随系统） */
  static fontFamilyZh(): string {
    return DataStore.get(DataStore.KEY_FONT_FAMILY_ZH);
  }

  /** 保存英数字体族（空串=跟随系统） */
  static saveFontFamilyEn(name: string): void {
    DataStore.put(DataStore.KEY_FONT_FAMILY_EN, name);
  }

  /** 读取英数字体族（默认空串=跟随系统） */
  static fontFamilyEn(): string {
    return DataStore.get(DataStore.KEY_FONT_FAMILY_EN);
  }

  /** 保存字重方案（follow/thin/light/regular/medium/bold） */
  static saveFontWeightMode(mode: string): void {
    DataStore.put(DataStore.KEY_FONT_WEIGHT_MODE, mode.length > 0 ? mode : 'follow');
  }

  /** 读取字重方案（默认 follow=跟随原本样式） */
  static fontWeightMode(): string {
    const v: string = DataStore.get(DataStore.KEY_FONT_WEIGHT_MODE);
    return v.length > 0 ? v : 'follow';
  }

  /** 保存自定义字重数值（100~900，非法值回落 400） */
  static saveFontWeightValue(v: number): void {
    const n: number = isNaN(v) ? 400 : Math.max(100, Math.min(900, Math.round(v)));
    DataStore.put(DataStore.KEY_FONT_WEIGHT_VALUE, `${n}`);
  }

  /** 读取自定义字重数值（默认 400） */
  static fontWeightValue(): number {
    const v: number = Number(DataStore.get(DataStore.KEY_FONT_WEIGHT_VALUE));
    return isNaN(v) || v <= 0 ? 400 : Math.max(100, Math.min(900, v));
  }

  /** 保存已上传字体列表（JSON 数组） */
  static saveCustomFonts(list: CustomFontItem[]): void {
    DataStore.put(DataStore.KEY_CUSTOM_FONTS, JSON.stringify(list));
  }

  /** 读取已上传字体列表（解析失败返回空数组） */
  static loadCustomFonts(): CustomFontItem[] {
    const out: CustomFontItem[] = [];
    const raw: string = DataStore.get(DataStore.KEY_CUSTOM_FONTS);
    if (raw.length === 0) {
      return out;
    }
    try {
      const arr: CustomFontItem[] = JSON.parse(raw) as CustomFontItem[];
      for (let i = 0; i < arr.length; i++) {
        const it: CustomFontItem = arr[i];
        if (it === null || it === undefined) {
          continue;
        }
        const fileName: string = it.fileName === undefined ? '' : it.fileName;
        if (fileName.length === 0) {
          continue;
        }
        const alias: string = it.alias === undefined ? '' : it.alias;
        const item: CustomFontItem = { alias: alias, fileName: fileName };
        out.push(item);
      }
    } catch (e) {
      return out;
    }
    return out;
  }
}
