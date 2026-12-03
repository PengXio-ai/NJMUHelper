/**
 * 教务数据接口层（唯一的数据出口）
 *
 * ── 后续接入真实教务系统时，只需要改这个文件 ──
 * 1. 把 USE_MOCK 置为 false；
 * 2. 把 HttpClient.baseUrl 改成学校教务系统地址；
 * 3. 在每个方法的"真实分支"里已是"请求 + JSON 解析 -> 模型"逻辑（基于已探测的正方字段映射）。
 * UI 层完全不感知数据来自 mock 还是真实网络。
 *
 * 已验证的正方字段映射（zftal-ui v5 / 南医大 jwpt.njmu.edu.cn）：
 *  - 课表  POST /jwglxt/kbcx/xskbcx_cxXsgrkb.html {xnm,xqm} -> { xsxx, kbList[] }
 *           kbList: kcmc=课程, xm=教师, cdmc=教室, xqj=星期(1-7), jcs="1-2"节次, zcd="1-5周,8-14周"周次
 *  - 成绩  POST /jwglxt/cjcx/cjcx_cxDgXscj.html {doType:query,xnm,xqm,queryModel.showCount:100} -> { items[] }
 *           items: kcmc, cj=分数, jd=绩点, xf=学分, kcxzmc=属性, ksxz=考试性质(重修/正常)
 *  - 考试  POST /jwglxt/kwgl/kscx_cxXsksxxIndex.html {doType:query,xnm,xqm} -> { items[] }
 *           items: ksmc=考试名, kssj=时间, cdbh=考场, zwh=座位, ksfs=方式
 *  - 学生信息含在课表 xsxx 中（XM/BJMC/ZYMC/NJDM_ID...），正方不返回辅导员字段
 *  - 消息  POST /jwglxt/xtgl/index_cxDbsy.html?doType=query {sfyy=0全部/1已阅/2待阅, sortName=cjsj+}
 *           items: xxbt=标题, xxnr=正文, cjsj=创建时间, clzt=0已读/2未读
 *  - 证件照 GET /jwglxt/xtgl/photo_cxXszp4.html?xh_id=学号&zplx=rxhzp -> image/jpeg（330×480）
 *  - 学业总评 GET /jwglxt/cjpmtj/cjpmtj_cxXsxytjdIndex.html -> HTML 直出（学业总评成绩/核心GPA/必修GPA/CET4）
 */
import { AcademicReport, CourseItem, CreditCategory, OfficialScoreParts, OverallGradeStats, OverallGrades, OfficialOverall, EmptyRoomCacheBox, EmptyRoomCondition, EmptyRoomConditions, EmptyRoomItem, EmptyRoomQueryParams, EmptyRoomResult, ExamItem, LevelExamItem, LevelExamSummary, LoginResult, NoticeItem, PlanProgress, ScoreItem, SectionInfo, TermInfo, TermScore,
  UserProfile, WeekInfo, TermGpa } from '../model/Models';
import { TeachingCalendar } from '../model/TeachingCalendar';
import { MockData } from '../mock/MockData';
import { AppState } from '../common/AppState';
import { AuthLock } from '../common/AuthLock';
import { CacheTtl } from '../common/CacheTtl';
import { DataStore } from '../common/DataStore';
import { SecureCred } from '../common/SecureCred';
import { ExamOverlay } from '../common/ExamOverlay';
import { DateUtil } from '../common/DateUtil';
import { gpaOfScore } from '../common/GpaTable';
import { GpaStat, TermStat } from '../common/GpaStat';
import { CourseOverlay } from '../common/CourseOverlay';
import { TermBase } from '../common/TermBase';
import { FormRefresh } from '../form/FormRefresh';
import { EMPTY_REPORT } from '../model/Empty';
import { Const } from '../common/Constants';
import { HttpClient, HttpResult, BinaryResult, SessionExpiredError } from './HttpClient';
import { CasApi, CasCaptchaRequiredError, CasLoginResult } from './CasApi';
import { LibApi } from './LibApi';
import { RsaUtil } from '../common/RsaUtil';
import { LogStore } from '../common/LogStore';
import zlib from '@ohos.zlib';
import { fileIo } from '@kit.CoreFileKit';
import { CourseRawStore } from '../common/CourseRawStore';
import { T } from '../common/I18n';

/** 正方下发的 RSA 公钥 */
interface RsaPublicKey {
  modulus: string;
  exponent: string;
}

/** 数据刷新状态（供页面层展示「获取状态提示」：全部成功 / 部分用缓存 / 全部失败） */
interface RefreshStatus {
  /** 是否全部接口都拿到了最新数据（无一项回退缓存） */
  allFresh: boolean;
  /** 回退到上次成功缓存的接口数量 */
  fromCacheCount: number;
  /** 参与统计的接口总数 */
  totalCount: number;
  /** 刷新完成时间戳 */
  time: number;
}

/** 容错拉取结果：data=数据（最新或缓存回退），fromCache=是否来自缓存回退 */
export interface FetchResult<T> {
  data: T;
  fromCache: boolean;
  /**
   * 本次是否真的拿到了新数据（网络成功）。
   *
   * 与 `fromCache` 的区别：`fromCache` 是给 UI 看的「这轮有 N 项来自缓存」，
   * `ok` 是给落盘决策看的 —— **只有 ok 为 true 才允许写缓存**。
   * 改前没有这个字段，失败回退的旧值/空数组会被当成新数据 `cacheJSON` 写盘并
   * 刷新时间戳，于是 30 分钟内 TTL 判定"还新鲜"、不再重试，空缓存被永久化。
   */
  ok: boolean;
}

/** 校历缓存结构：来源（最新校历文章/PDF URL）+ 转换结果数据 */
interface JwcCalCacheStore {
  sourceArticleUrl: string;
  sourcePdfUrl: string;
  data: string;
}

/** 培养方案课程池单门课程（教学执行计划 N153540 接口 C） */
interface PlanCourse {
  kch: string;      // 课程号（去重主键）
  name: string;     // 课程名（已 trim）
  credit: number;   // 学分
  category: string; // 修读要求节点名（xfyqjdmc：核心课程/非核心课程/毕业考试）
  courseType: string; // 课程性质（kcxzmc：核心/非核心/任选）
}

export class JwApi {
  /** 演示数据开关：true = 使用本地模拟数据（MockData）。
   *  ⚠ **默认 false**：正式包绝不能默认走 mock —— 上架审核《审核指南》3.4
   *     「应用显示含有测试数据」会直接驳回（课表/成绩/通知全是演示学生）。
   *     仅在「演示包」或本地开发时手动置 true；登录流程里真实登录也会复位为 false。 */
  static USE_MOCK: boolean = false;
  /** 总体成绩接口单飞缓存（并发去重） */
  private static overallInflight: Promise<OverallGrades> | null = null;

  /** 数据刷新状态广播键（AppStorage）：refreshAll 完成后写入 RefreshStatus，页面层据此展示获取状态提示 */
  static readonly KEY_REFRESH_STATUS: string = 'dataRefreshStatus';

  private static term: TermInfo = TermBase.currentTerm();

  private static delay<T>(data: T, ms: number): Promise<T> {
    return new Promise<T>((resolve: (value: T) => void) => {
      setTimeout(() => {
        resolve(data);
      }, ms);
    });
  }

  /** 学期 id（如 2025-2026-1）-> 正方 xqm：第一学期=3，第二学期=12，第三/短学期=16 */
  private static xqmOf(termId: string): string {
    const parts: string[] = termId.split('-');
    const idx: string = parts[parts.length - 1];
    if (idx === '1') {
      return '3';
    }
    if (idx === '2') {
      return '12';
    }
    return '16';
  }


  /**
   * 本地生成学年学期列表（不依赖网络，与正方 select 结构一致）。
   * 学年 xnm = 起始年（如 "2026" -> "2026-2027"），范围：入学年 .. 当前学年+1。
   * 每学期含第一/第二学期；当前学年额外含短学期。
   *
   * startDate 取合理开学日（第一学期 9-01、第二学期次年 3-01），
   * 保证 DateUtil.weekOfTerm 能正确算周次（否则空串解析为 NaN，课表空白）。
   */
  /** 生成本地学期列表（mock 模式使用） */
  static buildLocalTerms(): TermInfo[] {
    const now: Date = new Date();
    const curYear: number = now.getFullYear();
    const month: number = now.getMonth() + 1;
    // 当前学年起始年：9月及以后算当年，否则上一年
    const curStartYear: number = month >= 9 ? curYear : curYear - 1;
    // 入学年：从 AppState.profile.grade（"2023级"）解析，失败回退 curStartYear-3
    let startYear: number = curStartYear - 3;
    if (AppState.profile !== null && AppState.profile.grade.length > 0) {
      const m: RegExpExecArray | null = /(\d{4})/.exec(AppState.profile.grade);
      if (m !== null) {
        const y: number = Number(m[1]);
        if (!isNaN(y) && y >= 2000) {
          startYear = y;
        }
      }
    }
    const list: TermInfo[] = [];
    // 从当前学年起始年（如 2026 年 10 月 → 2026-2027 学年）往下生成；
    // 之前误写 curStartYear + 1，导致列表顶部是"下一学年"（未开学），
    // 启动兜底取列表第一个后默认学期变成 2027-2028，所有接口用错误 xnm 查询返回空数据。
    for (let y: number = curStartYear; y >= startYear; y--) {
      for (let s: number = 1; s <= 2; s++) {
        const id: string = `${y}-${y + 1}-${s}`;
        list.push({
          id: id,
          label: `${y}-${y + 1}学年 ${s === 1 ? '第一' : '第二'}学期`,
          // 统一走 TermBase（自定义 > 校历 > 多学年映射表 > 规则），
          // 与启动默认学期、卡片、提醒排程保持同一基线
          startDate: TermBase.resolve(id).startDate,
          totalWeeks: TermBase.resolve(id).totalWeeks
        });
      }
    }
    return list;
  }

  /**
   * 把"1-5周,8-14周(双)"解析成周次数组与原文。
   * 同时兼容**单周写法**（"7周"、"9"）与混合列表（"3,5,7周"）——
   * 旧实现只识别 "a-b" 区间，遇到单周写法会整条丢弃，
   * 导致该类课程（含周末课程）在任何周都不显示。
   */
  private static parseWeeks(zcd: string): WeekInfo {
    const text: string = zcd ?? '';
    const weeks: number[] = [];
    if (text.length === 0) {
      return { weeks: weeks, text: '' };
    }
    const segs: string[] = text.split(',');
    const rangeReg: RegExp = /(\d+)\s*-\s*(\d+)/;
    const singleReg: RegExp = /(\d+)/;
    for (const seg of segs) {
      const odd: boolean = seg.indexOf('单') >= 0;
      const even: boolean = seg.indexOf('双') >= 0;
      const m: ESObject | null = seg.match(rangeReg);
      if (m !== null) {
        const from: number = Number(m[1]);
        const to: number = Number(m[2]);
        for (let w = from; w <= to; w++) {
          if (odd && w % 2 === 0) {
            continue;
          }
          if (even && w % 2 === 1) {
            continue;
          }
          if (weeks.indexOf(w) < 0) {
            weeks.push(w);
          }
        }
      } else {
        const s: ESObject | null = seg.match(singleReg);
        if (s !== null) {
          const w: number = Number(s[1]);
          if (w > 0 && weeks.indexOf(w) < 0) {
            weeks.push(w);
          }
        }
      }
    }
    weeks.sort((a: number, b: number) => a - b);
    return { weeks: weeks, text: text };
  }

  /** 把"1-2"解析成起始/结束节次 */
  private static parseSections(jcs: string): SectionInfo {
    const reg: RegExp = /(\d+)\s*-\s*(\d+)/;
    const m: ESObject | null = (jcs ?? '').match(reg);
    if (m !== null) {
      return { start: Number(m[1]), end: Number(m[2]) };
    }
    const single: number = Number(jcs);
    if (!isNaN(single)) {
      return { start: single, end: single };
    }
    return { start: 1, end: 1 };
  }

  /**
   * 解析星期（1=周一 … 7=周日）：优先取数字字段 xqj；
   * 若接口未返回或值非法，则按中文星期字段（xqjmc，如"星期日""星期天"）兜底，
   * 避免周末课程因字段缺失被当成周一。
   */
  private static parseWeekday(raw: ESObject): number {
    const n: number = Number(raw['xqj'] ?? 0);
    if (n >= 1 && n <= 7) {
      return n;
    }
    const mc: string = (raw['xqjmc'] as string) ?? '';
    if (mc.indexOf('日') >= 0 || mc.indexOf('天') >= 0) {
      return 7;
    }
    if (mc.indexOf('六') >= 0) {
      return 6;
    }
    if (mc.indexOf('五') >= 0) {
      return 5;
    }
    if (mc.indexOf('四') >= 0) {
      return 4;
    }
    if (mc.indexOf('三') >= 0) {
      return 3;
    }
    if (mc.indexOf('二') >= 0) {
      return 2;
    }
    if (mc.indexOf('一') >= 0) {
      return 1;
    }
    return 1;
  }

  private static mapCourse(raw: ESObject): CourseItem {
    const zcd: string = (raw['zcd'] as string) ?? '';
    const jcs: string = (raw['jcs'] as string) ?? '1';
    const xqj: number = JwApi.parseWeekday(raw);
    const weeksInfo = JwApi.parseWeeks(zcd);
    const name: string = (raw['kcmc'] as string) ?? '未知课程';
    const teacher: string = (raw['xm'] as string) ?? '';
    const location: string = (raw['cdmc'] as string) ?? '';
    // 无时间课程判定：节次字段 jcs 为空 / "0" / 纯空白，表示该课未安排具体节次（如线上课/待排课），
    // 应归入「无时间课程」在课表下方单独展示，而不是被默认塞进周一第 1 节。
    const noSchedule: boolean = JwApi.isEmptySection(jcs);
    const secInfo: SectionInfo = noSchedule
      ? { start: 0, end: 0 }
      : JwApi.parseSections(jcs);
    return {
      id: `${name}_${teacher}_${xqj}_${jcs}`,
      name: name,
      teacher: teacher,
      location: location,
      weekday: noSchedule ? 0 : xqj,
      startSection: secInfo.start,
      endSection: secInfo.end,
      weeks: weeksInfo.weeks,
      weeksText: weeksInfo.text,
      courseType: (raw['kcxzmc'] as string) ?? (raw['kcxz'] as string) ?? T('必修'),
      credit: Number(raw['xf'] ?? 0),
      colorIndex: (xqj + name.length) % 8,
      noSchedule: noSchedule
    };
  }

  /** 判断节次字段是否为空（未安排具体时间）：空串 / "0" / 纯空白 均视为无时间 */
  private static isEmptySection(jcs: string): boolean {
    const t: string = (jcs ?? '').trim();
    if (t.length === 0) {
      return true;
    }
    if (t === '0') {
      return true;
    }
    return false;
  }

  /** 映射 sjkList（线上选修课/实践课，无固定时间地点）为 CourseItem（noSchedule=true，不画到周课表格子） */
  private static mapSjkCourse(raw: ESObject): CourseItem {
    const name: string = (raw['kcmc'] as string) ?? '未知课程';
    const teacher: string = (raw['jsxm'] as string) ?? (raw['xm'] as string) ?? '';
    const kclb: string = (raw['kclb'] as string) ?? '';
    const qsjsz: string = (raw['qsjsz'] as string) ?? (raw['sjkcgs'] as string) ?? '';
    // 周次文本：qsjsz（如"1-7周"）或 sjkcgs（"大国兵器▲待定(共7周)/1-7周"）里提取周次段
    const weeksInfo = JwApi.parseWeeks(qsjsz);
    return {
      id: `sjk_${name}_${teacher}`,
      name: name,
      teacher: teacher.length > 0 && teacher !== '待定' ? teacher : '',
      location: '',
      weekday: 0,
      startSection: 0,
      endSection: 0,
      weeks: weeksInfo.weeks,
      weeksText: weeksInfo.weeks.length > 0 ? weeksInfo.text : qsjsz,
      courseType: kclb.length > 0 ? kclb : '线上选修',
      credit: Number(raw['xf'] ?? 0),
      colorIndex: JwApi.colorIndexOf(name),
      noSchedule: true
    };
  }

  private static mapExam(raw: ESObject): ExamItem {
    const kssj: string = (raw['kssj'] as string) ?? '';
    const parsed: string[] = JwApi.parseExamTime(kssj);
    // 考场优先 cdmc（"博学楼A207"），cdbh 只是场地编号（如 "001"），直接用会显示成一串数字
    const cdmc: string = ((raw['cdmc'] as string) ?? '').trim();
    const cdbh: string = ((raw['cdbh'] as string) ?? '').trim();
    // 类型优先 ksxz（考试性质：期末/期中/补考），ksfs 是考试方式（闭卷/开卷）
    const ksxz: string = ((raw['ksxz'] as string) ?? '').trim();
    const ksfs: string = ((raw['ksfs'] as string) ?? '').trim();
    // 课程名优先 kcmc（如「人体结构与功能01」）；ksmc 是考试批次名
    // （如「2026-2027学年第一学期期末考试」），直接用会让所有考试同名
    const kcmc: string = ((raw['kcmc'] as string) ?? '').trim();
    const ksmc: string = ((raw['ksmc'] as string) ?? '').trim();
    const courseName: string = kcmc.length > 0 ? kcmc : (ksmc.length > 0 ? ksmc : '未知考试');
    return {
      id: `${courseName}_${kssj}`,
      courseName: courseName,
      date: parsed[0],
      timeRange: parsed[1],
      location: cdmc.length > 0 ? cdmc : (cdbh.length > 0 ? cdbh : '待定'),
      seat: (raw['zwh'] as string) ?? '待定',
      examType: ksxz.length > 0 ? ksxz : (ksfs.length > 0 ? ksfs : T('考试')),
      teacher: (raw['jsxm'] as string) ?? ''
    };
  }

  /**
   * 解析教务返回的考试时间字符串，兼容三种常见形态：
   *   "2026-01-05 09:00-11:00" / "2026-01-05(09:00-11:00)" / "2026/1/5 9:00~11:00"
   * 返回 [日期(yyyy-MM-dd), 时间段(HH:mm-HH:mm)]，缺项为空串。
   */
  private static parseExamTime(kssj: string): string[] {
    const out: string[] = ['', ''];
    if (kssj.length === 0) {
      return out;
    }
    const dm: RegExpMatchArray | null = kssj.match(/(\d{4})[-/](\d{1,2})[-/](\d{1,2})/);
    if (dm !== null) {
      const mm: string = dm[2].length === 1 ? `0${dm[2]}` : dm[2];
      const dd: string = dm[3].length === 1 ? `0${dm[3]}` : dm[3];
      out[0] = `${dm[1]}-${mm}-${dd}`;
    }
    const tm: RegExpMatchArray | null = kssj.match(/(\d{1,2}:\d{2})\s*[-~至—–]\s*(\d{1,2}:\d{2})/);
    if (tm !== null) {
      out[1] = `${tm[1]}-${tm[2]}`;
    } else {
      const single: RegExpMatchArray | null = kssj.match(/(\d{1,2}:\d{2})/);
      if (single !== null) {
        out[1] = single[1];
      }
    }
    return out;
  }

  /** 判断是否核心课程（CC）：课程类别/性质名称含「核心」字样。
   *  南医大培养方案中核心课程在 kclbmc / kcxzmc 字段标记，用于学业总评成绩计算。 */
  private static isCoreCourse(kclbmc: string, kcxzmc: string): boolean {
    const combined: string = `${kclbmc ?? ''}${kcxzmc ?? ''}`;
    return combined.indexOf('核心') >= 0;
  }

  private static mapScore(raw: ESObject, termId: string): ScoreItem {
    const cj: number = Number(raw['cj']);
    const valid: boolean = !isNaN(cj);
    const kclbmc: string = (raw['kclbmc'] as string) ?? '';
    // 缺失时留空，**不要默认成「必修」**：学业总评按「非任选」加权，
    // 空值会被当成必修计入（宁可多算不少算），而默认成"必修"会让
    // `isFreeElective()` 的"字段缺失时看类别名兜底"永远走不到。
    const kcxzmc: string = (raw['kcxzmc'] as string) ?? '';
    return {
      id: `${raw['kcmc']}_${raw['xnmmc']}_${raw['xqmmc']}`,
      courseName: (raw['kcmc'] as string) ?? '未知课程',
      credit: Number(raw['xf'] ?? 0),
      score: valid ? cj : -1,
      // ★ 缺字段时不能写 undefined：`as string` 只是编译期断言，运行期仍是 undefined，
      //   下游 scoreDigits() 的 `.length`、scoreValueOf() 的 `.replace` 会直接抛
      //   TypeError；而 JSON.stringify 会丢掉该字段 ⇒ 缓存一次后重启仍崩。
      scoreText: valid ? `${cj}` : (typeof raw['cj'] === 'string' ? (raw['cj'] as string) : ''),
      gradePoint: Number(raw['jd'] ?? 0),
      courseType: kcxzmc,
      examType: (raw['ksxz'] as string) ?? T('正常考试'),
      // 任课教师名：教务返回的字段是 jsxm，xm 是学生本人名字（不能错位）
      teacher: (raw['jsxm'] as string) ?? '',
      termId: termId,
      kclbmc: kclbmc,
      isCore: JwApi.isCoreCourse(kclbmc, kcxzmc)
    };
  }

  /**
   * 按课程名生成稳定的颜色索引（0-7），同名课程始终返回同一颜色。
   * 使用 djb2 hash 算法 → 模 8 取索引，颜色板与 Const.COURSE_BG / COURSE_FG 对齐。
   * 课程名做 trim 处理避免空格差异；空名回退到 0。
   */
  static colorIndexOf(name: string): number {
    const key: string = (name ?? '').trim();
    if (key.length === 0) {
      return 0;
    }
    let hash: number = 5381;
    for (let i = 0; i < key.length; i++) {
      hash = ((hash << 5) + hash + key.charCodeAt(i)) & 0x7FFFFFFF;
    }
    return hash % 8;
  }

  /**
   * 课程颜色索引缓存：保证用户首次打开应用时同名课程使用一致颜色，
   * 同时减少 hash 计算（虽然 djb2 极快，但缓存是 O(1) 直查）。
   * 格式：{ "课程名": "颜色索引(0-7)", ... }
   */
  /** 颜色索引表的内存副本：绘制课表时每格都会查一次，不能每次都读盘 + JSON.parse */
  private static colorMapCache: Record<string, number> | null = null;

  static loadColorMap(): Record<string, number> {
    if (JwApi.colorMapCache !== null) {
      return JwApi.colorMapCache;
    }
    const raw: string = DataStore.loadJSON(DataStore.KEY_COURSE_COLOR_MAP);
    if (raw.length === 0) {
      JwApi.colorMapCache = {};
      return JwApi.colorMapCache;
    }
    try {
      JwApi.colorMapCache = JSON.parse(raw) as Record<string, number>;
    } catch (e) {
      JwApi.colorMapCache = {};
    }
    return JwApi.colorMapCache;
  }

  /** 丢弃内存副本（清缓存 / 恢复备份后调用，否则会继续用旧表） */
  static invalidateColorMap(): void {
    JwApi.colorMapCache = null;
  }

  static saveColorMap(map: Record<string, number>): void {
    // 用 put 而不是 cacheJSON：后者会刷新全局 KEY_CACHE_TIME，
    // 让「出现新课程名」这种小事把课表缓存判成过期，进而触发一次多余的网络拉取
    JwApi.colorMapCache = map;
    DataStore.put(DataStore.KEY_COURSE_COLOR_MAP, JSON.stringify(map));
  }

  /**
   * ArrayBuffer → base64 字符串（用于图片转 DataStore 持久化）。
   * 逐字节读 Uint8Array，拼接标准 base64 字符表。
   */
  static arrayBufferToBase64(buf: ArrayBuffer): string {
    const u8: Uint8Array = new Uint8Array(buf);
    const chars: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    let out: string = '';
    let i: number = 0;
    for (; i + 2 < u8.length; i += 3) {
      const b0: number = u8[i];
      const b1: number = u8[i + 1];
      const b2: number = u8[i + 2];
      out += chars.charAt(b0 >> 2);
      out += chars.charAt(((b0 & 0x03) << 4) | (b1 >> 4));
      out += chars.charAt(((b1 & 0x0F) << 2) | (b2 >> 6));
      out += chars.charAt(b2 & 0x3F);
    }
    if (i < u8.length) {
      const b0: number = u8[i];
      const b1: number = i + 1 < u8.length ? u8[i + 1] : 0;
      out += chars.charAt(b0 >> 2);
      out += chars.charAt(((b0 & 0x03) << 4) | (b1 >> 4));
      out += i + 1 < u8.length ? chars.charAt(((b1 & 0x0F) << 2)) : '=';
      out += '=';
    }
    return out;
  }

  /**
   * 确保课程名有颜色索引：先读缓存，命中直接返回；未命中按 name hash 计算并写入缓存。
   * 用于 ScheduleView 渲染时按 course.name 取颜色。
   */
  static ensureColorIndex(name: string): number {
    const trimmed: string = (name ?? '').trim();
    if (trimmed.length === 0) {
      return 0;
    }
    const map: Record<string, number> = JwApi.loadColorMap();
    const cached: number | undefined = map[trimmed];
    if (cached !== undefined) {
      return cached;
    }
    const idx: number = JwApi.colorIndexOf(trimmed);
    map[trimmed] = idx;
    JwApi.saveColorMap(map);
    return idx;
  }

  /** 登录教务系统 */
  /**
   * 登录入口（2026-08 学校改版：统一身份认证 CAS 单点登录）。
   * @param mode 登录系统：
   *   'original'=原版（教务系统 RSA 直登，与原版 App 行为一致）；
   *   'service'=新版（服务大厅/CAS 登录，登录后后台自动打开教务系统；7天免登录仅在此时生效）；
   *   'auto'=自动（CAS 优先→RSA 兜底，冷启动自动重登用）。
   */
  static async login(account: string, password: string, captcha: string = '', mode: string = 'original'): Promise<LoginResult> {
    if (JwApi.USE_MOCK) {
      const ok: boolean = account.length >= 6 && password.length >= 6;
      const result: LoginResult = {
        success: ok,
        message: ok ? T('登录成功') : '学号或密码格式不正确（demo：学号 6 位以上、密码 6 位以上即可）',
        profile: ok ? MockData.PROFILE : null,
        needCaptcha: false
      };
      // 功能浏览模式同样记录登录日志（日志调试开启后收集，便于排查登录问题）
      LogStore.log('登录', '登录', ok ? '成功' : '失败',
        ok ? '功能浏览模式登录成功' : '功能浏览模式登录失败（学号/密码长度不足）');
      return JwApi.delay(result, 900);
    }
    // 原版登录：教务系统 RSA 直登（与原版一致，不经过 CAS）
    if (mode === 'original') {
      AppState.account = account;
      try {
        const result: LoginResult = await JwApi.loginReal(account, password, captcha);
        if (result.success) {
          DataStore.put(DataStore.KEY_LOGIN_SYSTEM, 'original'); // 教务登录
          DataStore.put(DataStore.KEY_LOGIN_METHOD, 'pwd'); // 实际登录方式：教务系统密码直登
        }
        return result;
      } catch (e) {
        // 登录链路任一步异常（网络失败/解析失败/RSA 异常）：记录完整诊断，便于定位登录失败根因
        const errText: string = LogStore.errorOf(e as Object);
        LogStore.logNet(T('登录'), '原版', T('异常'),
          {
            method: 'POST',
            url: '/jwglxt/xtgl/login_slogin.html',
            status: '',
            error: errText,
            detail: `原版登录链路异常（${JwApi.loginStage}），请检查网络与教务系统可用性`
          });
        throw e as Error;
      }
    }
    // 新版登录：服务大厅（CAS）登录，失败不自动回退 RSA，交由 UI 提示（验证码异常直接抛给 UI）
    if (mode === 'service') {
      AppState.account = account;
      const casResult: LoginResult | null = await JwApi.loginViaCas(account, password, captcha);
      if (casResult !== null) {
        DataStore.put(DataStore.KEY_LOGIN_SYSTEM, 'service'); // 服务大厅登录
        return casResult;
      }
      const detail: string = JwApi.lastCasError;
      return {
        success: false,
        message: detail.length > 0 ? `服务大厅登录失败：${detail}` : '服务大厅登录失败，请检查账号密码或稍后重试',
        profile: null,
        needCaptcha: false
      };
    }
    // 自动（默认）：CAS 优先 → 教务系统 RSA 直登兜底
    AppState.account = account;
    const casResult: LoginResult | null = await JwApi.loginViaCas(account, password, captcha);
    if (casResult !== null) {
      DataStore.put(DataStore.KEY_LOGIN_SYSTEM, 'service'); // 服务大厅登录
      return casResult;
    }
    try {
      const result: LoginResult = await JwApi.loginReal(account, password, captcha);
      if (result.success) {
        DataStore.put(DataStore.KEY_LOGIN_SYSTEM, 'original'); // 教务登录
        DataStore.put(DataStore.KEY_LOGIN_METHOD, 'pwd'); // 实际登录方式：教务系统密码直登
      }
      return result;
    } catch (e) {
      // 登录链路任一步异常（网络失败/解析失败/RSA 异常）：记录完整诊断，便于定位登录失败根因
      const errText: string = LogStore.errorOf(e as Object);
      LogStore.logNet(T('登录'), T('登录'), T('异常'),
        {
          method: 'POST',
          url: '/jwglxt/xtgl/login_slogin.html',
          status: '',
          error: errText,
          detail: `登录链路异常（${JwApi.loginStage}），请检查网络与教务系统可用性`
        });
      throw e as Error;
    }
  }

  /** 当前登录阶段（日志诊断用）：getPage=取登录页 / getKey=取公钥 / encrypt=RSA加密 / submit=提交表单 / profile=验证资料 */
  private static loginStage: string = 'init';

  /** 最近一次 CAS 登录失败原因（供 UI 明确提示，不再笼统报"服务大厅登录失败"） */
  private static lastCasError: string = '';

  /** 当前登录阶段（供 UI 判断登录是否已进入收尾：'profile' 表示会话已建立、正在校验资料） */
  static stage(): string {
    return JwApi.loginStage;
  }

  /**
   * 统一身份认证（CAS）原生登录主链路。
   * - 成功：建立 jwglxt 会话、缓存资料、按需持久化 CASTGC（7天免登录），返回 LoginResult。
   * - 需要验证码：抛出 CasCaptchaRequiredError（由 UI 转"网页版登录"兜底）。
   * - 其它网络/解析失败：返回 null，交由下方旧的 RSA 直登兜底。
   */
  private static async loginViaCas(account: string, password: string, captcha: string = ''): Promise<LoginResult | null> {
    const remember7d: boolean = AppState.remember7d;
    JwApi.loginStage = 'cas';
    JwApi.lastCasError = '';
    try {
      const res: CasLoginResult = await CasApi.nativeCasLogin(account, password, remember7d, captcha);
      if (res.cookie.length === 0) {
        JwApi.lastCasError = '未获取到教务会话';
        return null; // 无会话 Cookie，回退 RSA
      }
      // 注入教务系统会话给全站接口
      HttpClient.setCookie(res.cookie);
      DataStore.put(DataStore.KEY_SESSION_COOKIE, res.cookie);
      // 会话已建立 → 进入收尾阶段（后续仅为资料校验）；UI 超时保护据此判定"登录实际已成功"
      JwApi.loginStage = 'profile';
      // 服务大厅登录：始终持久化 CASTGC（冷启动从服务大厅重新桥接"新教务系统"刷新用）。
      // rememberMe（7天免登录）只影响服务端 TGT 有效期；本地持久化不依赖勾选。
      if (res.castgc.length > 0) {
        DataStore.put(DataStore.KEY_CAS_TGC, res.castgc);
      }
      DataStore.put(DataStore.KEY_LOGIN_METHOD, 'cas');
      // 验证会话是否真正建立（避免被登录页 HTML 误导）
      const profile: UserProfile = await JwApi.getProfile();
      if (profile.name.length > 0) {
        DataStore.cacheProfile(profile);
        LogStore.logNet(T('登录'), 'CAS', T('成功'),
          { method: 'POST', url: '/authserver/login', status: '200', detail: '已建立教务系统会话' });
        return { success: true, message: T('登录成功'), profile: profile, needCaptcha: false };
      }
      // 会话 Cookie 有但资料取不到：视为失败，回退
      JwApi.lastCasError = '会话已建立但资料校验失败';
      return null;
    } catch (e) {
      if (e instanceof CasCaptchaRequiredError) {
        throw e; // 直接抛出，UI 展示验证码图片让用户输入后重试
      }
      // 网络/解析等其它异常：CAS 不可用，回退 RSA（记录原因供 UI 明确提示）
      JwApi.lastCasError = LogStore.errorOf(e as Object);
      LogStore.logNet(T('登录'), 'CAS', T('异常'),
        { method: 'POST', url: '/authserver/login', status: '', error: LogStore.errorOf(e as Object),
          detail: 'CAS 登录失败，将回退旧版 RSA 直登' });
      return null;
    }
  }

  /**
   * 探活：当前 HttpClient 里装的会话 Cookie 还能不能用。
   *
   * ⚠⚠⚠ 必须打**需要鉴权的查询接口**，不能打门户首页。
   *   历史上这里请求的是 `Const.WEB_PORTAL_URL`（`https://jwpt.njmu.edu.cn`）—— 那是**公开页**，
   *   未登录也返回 200，探活恒为 true ⇒ `SessionWarmup` 第 1 档"通过"⇒
   *   CASTGC / 账号密码两档**永不执行**。
   *   2026-11-28 真机实证（2.10.56 导出日志）：探活"通过"的同一秒，课表/考试/成绩/等级考/通知
   *   5 个 POST 全部返回 200 + 空 body，前台一路"回退缓存"，界面上连"登录已过期"都不弹。
   *
   * 现在改用「个人成绩」查询（`cjcx_cxXsgrcj.html`，一次返回全部记录、不需要 xnm/xqm）：
   * 它本身就要求登录，返回空即代表子系统会话已失效。
   *
   * ⚠ 探活本身会触发 `HttpClient.markSessionExpired()`（响应是登录页或空 body 时），
   *   这是**期望行为**：上层随后重建成功会 `clearSessionExpired()` 撤掉横幅。
   *
   * @returns true = 会话可用
   */
  static async probeSessionAlive(): Promise<boolean> {
    if (JwApi.USE_MOCK) {
      return false;
    }
    try {
      const res: HttpResult = await HttpClient.postForm(
        '/jwglxt/cjcx/cjcx_cxXsgrcj.html?doType=query&gnmkdm=N305005',
        {
          '_search': 'false',
          'queryModel.showCount': '100',
          'queryModel.currentPage': '1',
          'time': '0'
        });
      // 空响应：HttpClient 已判失效并抛 SessionExpiredError（走 catch），到不了这里；
      // 但万一将来判定口径变了，这里再兜一次，绝不能让"空"被当成"活"。
      return res.body.trim().length > 0;
    } catch (e) {
      // SessionExpiredError：确认已过期 → false，让上层走重建
      if (e instanceof SessionExpiredError) {
        return false;
      }
      // 网络错误不等于会话失效（弱网/断网），但也不能当成「可用」去骗上层，
      // 否则会把一次本来能靠账号密码救回来的恢复机会让给"假成功"。
      LogStore.log('登录', '会话探活', '异常', LogStore.errorOf(e as Object));
      return false;
    }
  }

  /** 冷启动静默重登：用持久化 CASTGC 重新桥接 jwxt 会话（无需重新输入密码）。成功返回 true。 */
  static async silentCasRelogin(): Promise<boolean> {
    const tgc: string = DataStore.get(DataStore.KEY_CAS_TGC);
    if (tgc.length === 0) {
      return false;
    }
    try {
      const cookie: string = await CasApi.silentRelogin(tgc);
      if (cookie.length === 0) {
        return false;
      }
      HttpClient.setCookie(cookie);
      DataStore.put(DataStore.KEY_SESSION_COOKIE, cookie);
      LogStore.log('登录', 'CAS', '自动重登', '使用 CASTGC 静默恢复教务系统会话');
      return true;
    } catch (e) {
      LogStore.log('登录', 'CAS', '自动重登', '失败：' + LogStore.errorOf(e as Object));
      return false;
    }
  }

  /** 会话过期自动恢复：优先 CASTGC 静默桥接，其次用保存的账号密码直登。成功返回 true。 */
  static async tryAutoRecoverSession(): Promise<boolean> {
    if (JwApi.USE_MOCK) {
      return false;
    }
    // 1) CASTGC 静默桥接（无需密码，最快）
    if (await JwApi.silentCasRelogin()) {
      LogStore.log('登录', '自动恢复', '成功', 'CASTGC 静默桥接恢复会话');
      return true;
    }
    // 2) 保存的账号密码 RSA 直登
    // 密码在系统密钥库（只有 Promise API）：后台任务里可能 prime 还没跑完，先汇合
    await SecureCred.ready();
    const acct: string = SecureCred.accountSync();
    const pwd: string = SecureCred.pwdSync();
    if (acct.length === 0 || pwd.length === 0) {
      LogStore.log('登录', '自动恢复', '跳过', '无可用凭据（CASTGC/账号密码均缺失）');
      return false;
    }
    try {
      const r: LoginResult = await JwApi.login(acct, pwd, '', 'original');
      if (r.success) {
        LogStore.log('登录', '自动恢复', '成功', '账号密码直登恢复会话');
        return true;
      }
      LogStore.log('登录', '自动恢复', '失败', r.message);
      return false;
    } catch (e) {
      LogStore.log('登录', '自动恢复', '异常', LogStore.errorOf(e as Object));
      return false;
    }
  }

  /**
   * 会话过期后按需自动恢复（fire-and-forget，不阻塞调用方）。
   *
   * 连续失败上限 2 次（避免密码错误 / 账号被锁时反复登录），但**必须会自愈**：
   * 改前 `recoverCount` 只增不减、且没有冷却，两次失败后本进程内永久放弃，
   * 症状是「用了一整天，中间被踢下线两次，之后再也不自动登录了，只能手动点」。
   */
  static autoRecoverIfNeeded(): void {
    if (!AppState.sessionExpired || JwApi.recovering) {
      return;
    }
    if (JwApi.recoverCount >= JwApi.RECOVER_MAX) {
      // 冷却期内继续重试会把账号推向风控；冷却结束重新给满额机会。
      // ⚠ 但冷却期**不等于停摆**：到点必须补一次，否则用户只要不手动下拉，
      //    界面就永远停在"登录已过期"，也就是用户说的"必须自己点一下重登"。
      const wait: number = JwApi.RECOVER_COOLDOWN_MS - (Date.now() - JwApi.recoverAt);
      if (wait > 0) {
        JwApi.scheduleRecoverRetry(wait);
        return;
      }
      JwApi.recoverCount = 0;
    }
    // 与「会话预热」「其它恢复入口」共用一把租约锁：并发敲统一认证会被判异常登录
    if (!AuthLock.begin('recover')) {
      // 冷启动时 `SessionWarmup` 常常正持着锁（1~3s）。这里直接 return 等于
      // 「这一次掉线永远不会自愈」—— 首页只显示"登录已过期"，用户得自己点重登。
      // 隔几秒再来一次，锁一释放就能自动补上。
      JwApi.scheduleRecoverRetry(JwApi.RECOVER_RETRY_MS);
      return;
    }
    JwApi.recovering = true;
    JwApi.recoverCount += 1;
    JwApi.recoverAt = Date.now();
    // 整体超时：`tryAutoRecoverSession` 内部每跳都有 5s/7s 上限，但跳数不固定
    // （follow 最多 12~20 跳），链路一旦在某跳挂住，`recovering` 会永远为 true，
    // 于是 autoRecoverIfNeeded 之后的每次调用都在第一行 return —— 表现为
    // 「掉线后再也不会自动恢复，只能手动点」。超时到点按失败处理并归还锁。
    const guard: Promise<boolean> = new Promise<boolean>((resolve: (v: boolean) => void) => {
      setTimeout(() => {
        resolve(false);
      }, JwApi.RECOVER_TIMEOUT_MS);
    });
    // 恢复任务本身（只结算一次）
    const task: Promise<boolean> = JwApi.tryAutoRecoverSession();
    // ⚠ 租约只在**真实登录动作**结束时归还，不在超时那一刻归还。
    //    超时只表示"上层不再等它"，底层可能还在跳转 / 提交表单；此时若把锁放掉，
    //    用户点「重新登录」就能拿到锁并与它并发敲统一认证 —— 正是要避免的风控场景。
    //    `AuthLock.end()` 对非持锁方调用无效，这里与 race 各挂一次不会重复释放。
    task.then((): void => {
      AuthLock.end('recover');
    }).catch((): void => {
      AuthLock.end('recover');
    });
    Promise.race([task, guard]).then((ok: boolean) => {
      JwApi.recovering = false;
      if (ok) {
        // 成功即清零：下一次掉线必须能再次自动恢复
        JwApi.resetRecoverBudget();
        HttpClient.clearSessionExpired();
        LogStore.log('首页', '会话', '恢复成功', '重新拉取数据');
        // 重置节流并重拉（延迟 300ms 让会话 Cookie 生效）
        JwApi.lastRefreshAt = 0;
        setTimeout(() => {
          JwApi.refreshAll().catch(() => {
            // ignore
          });
        }, 300);
      } else {
        LogStore.log('首页', '会话', '恢复失败',
          `第${JwApi.recoverCount}/${JwApi.RECOVER_MAX}次，${JwApi.RECOVER_COOLDOWN_MS / 60000}分钟后重试`);
      }
    }).catch((_e: Object) => {
      JwApi.recovering = false;
    });
  }

  /** 真实登录主流程（被 login 包装，带阶段跟踪与异常日志） */
  private static async loginReal(account: string, password: string, captcha: string): Promise<LoginResult> {
    JwApi.loginStage = 'getPage';
    const pageRes: HttpResult = await HttpClient.get('/jwglxt/xtgl/login_slogin.html');
    // 提取登录页【全部】隐藏域（csrftoken、xxdm、yzcskz、mmsfjm 等约 18 个）。
    // 只提交部分字段会导致服务端退回登录页 / 误判"验证码错误"，必须整表单提交。
    const hidden: Record<string, string> = JwApi.extractAllHidden(pageRes.body);
    const csrf: string = hidden['csrftoken'] ?? '';
    JwApi.loginStage = 'getKey';
    const pub: RsaPublicKey = await JwApi.fetchPublicKey();
    JwApi.loginStage = 'encrypt';
    const encPwd: string = await RsaUtil.encryptPassword(password, pub.modulus, pub.exponent);

    const form: Record<string, string> = hidden; // 已包含全部隐藏域
    form['csrftoken'] = csrf;
    form['yhm'] = account;
    form['mm'] = encPwd;   // 密码经 RSA 加密；mmsfjm=1 表示密码已加密
    form['mmsfjm'] = '1';
    if (captcha.length > 0) {
      form['yzm'] = captcha; // 服务端要求验证码时携带
    }

    JwApi.loginStage = 'submit';
    const res: HttpResult = await HttpClient.postForm('/jwglxt/xtgl/login_slogin.html', form);
    const body: string = res.body;
    // ── 模仿 HiXD CasLoginService：先按 HTML 具体关键词提取错误 ──
    const hasJsession: boolean = res.cookie.indexOf('JSESSIONID') >= 0;
    const enteredHome: boolean = body.indexOf('index_initMenu') >= 0 || body.indexOf('教学管理信息服务平台') >= 0 ||
      body.indexOf('学生个人信息') >= 0 || body.indexOf('当前角色消息') >= 0;
    // 失败关键词（登录页会回显这些提示）
    const failByPwd: boolean = body.indexOf('用户名或密码') >= 0 || body.indexOf('密码错误') >= 0 ||
      body.indexOf('账号错误') >= 0 || body.indexOf('账号被锁定') >= 0 || body.indexOf('账号被冻结') >= 0;
    const needCaptcha: boolean = body.indexOf('验证码') >= 0 || body.indexOf('校验码') >= 0;

    if (body.indexOf('账号被锁定') >= 0 || body.indexOf('账号被冻结') >= 0) {
      LogStore.logNet(T('登录'), T('登录'), T('失败'),
        {
          method: 'POST',
          url: '/jwglxt/xtgl/login_slogin.html',
          status: `${res.code}`,
          body: body,
          detail: `账号被锁定/冻结；hasJsession=${hasJsession} enteredHome=${enteredHome}；错误提示：${JwApi.extractLoginError(body)}`
        });
      return { success: false, message: '账号已被锁定/冻结，请稍后再试', profile: null, needCaptcha: false };
    }

    // 明确的密码错误且未要求验证码：直接返回失败，避免多余请求
    if (failByPwd && !needCaptcha) {
      LogStore.logNet(T('登录'), T('登录'), T('失败'),
        {
          method: 'POST',
          url: '/jwglxt/xtgl/login_slogin.html',
          status: `${res.code}`,
          body: body,
          detail: `服务端返回密码错误；hasJsession=${hasJsession} enteredHome=${enteredHome}；错误提示：${JwApi.extractLoginError(body)}`
        });
      return { success: false, message: '学号或密码错误', profile: null, needCaptcha: false };
    }

    // ── 成功判定：进入主页 或 携带 JSESSIONID 且资料可获取（双保险，模仿 HiXD）──
    if (enteredHome || hasJsession) {
      // 会话已建立 → 进入收尾阶段（后续仅为资料校验）；UI 超时保护据此判定"登录实际已成功"
      JwApi.loginStage = 'profile';
      try {
        const profile: UserProfile = await JwApi.getProfile();
        if (profile.name.length > 0) {
          // 登录成功：记录账号 + 缓存资料
          DataStore.cacheProfile(profile);
          LogStore.logNet(T('登录'), T('登录'), T('成功'),
            { method: 'POST', url: '/jwglxt/xtgl/login_slogin.html', status: `${res.code}`, detail: `enteredHome=${enteredHome} hasJsession=${hasJsession}` });
          return { success: true, message: T('登录成功'), profile: profile, needCaptcha: false };
        }
      } catch (e) {
        LogStore.log('登录', '登录', '资料获取异常', LogStore.errorOf(e as Object));
        // 忽略，走下面的失败分支
      }
    }
    LogStore.logNet(T('登录'), T('登录'), T('失败'),
      {
        method: 'POST',
        url: '/jwglxt/xtgl/login_slogin.html',
        status: `${res.code}`,
        body: body,
        detail: `needCaptcha=${needCaptcha} enteredHome=${enteredHome} hasJsession=${hasJsession} failByPwd=${failByPwd}`
      });
    return {
      success: false,
      message: needCaptcha ? '请输入验证码后重试' : '登录失败，请检查学号密码',
      profile: null,
      needCaptcha: needCaptcha
    };
  }

  /** 验证码图片地址（与服务端会话绑定）。正方 zftal-ui v5 实际端点为 /kaptcha（带 time 防缓存）。 */
  static CAPTCHA_URL: string = '/jwglxt/kaptcha';

  /** 从登录失败响应 HTML 中提取具体错误提示（用于日志诊断）：
   *  依次匹配常见提示关键词，命中即返回；无命中则截取响应体中可读文本片段。 */
  private static extractLoginError(body: string): string {
    const hints: string[] = [
      '账号被锁定', '账号被冻结', '用户名或密码错误', T('密码错误'), '账号错误',
      '验证码错误', '验证码不正确', '校验码', '请输入验证码', '该账号已过期',
      T('登录已过期'), '系统繁忙', T('网络异常'), '服务器错误'
    ];
    for (let i = 0; i < hints.length; i++) {
      const idx: number = body.indexOf(hints[i]);
      if (idx >= 0) {
        // 取关键词前后各 40 字符作为上下文
        const start: number = Math.max(0, idx - 40);
        const end: number = Math.min(body.length, idx + hints[i].length + 40);
        return body.substring(start, end).replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').trim();
      }
    }
    // 无关键词命中：尝试取提示 div（正方登录页常见 .tip / .alert）
    const tipIdx: number = body.indexOf('提示');
    if (tipIdx >= 0) {
      return body.substring(Math.max(0, tipIdx - 30), tipIdx + 60).replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').trim();
    }
    return '未提取到具体提示（响应体已记录，可在日志详情查看完整内容）';
  }

  /** 拉取验证码图片，返回 base64（无 data: 前缀）；mock 模式或无图时返回空串。 */
  static async getCaptcha(): Promise<string> {
    if (JwApi.USE_MOCK) {
      return '';
    }
    const ts: number = new Date().getTime();
    return HttpClient.getImageBase64(`${JwApi.CAPTCHA_URL}?time=${ts}`);
  }

  /** 提取登录页【全部】隐藏域（name -> value），覆盖 csrftoken、xxdm、yzcskz、mmsfjm 等约 18 个字段。
   *  该站点 input 写法不统一（value= 1 或 value="..."），这里做容错解析，确保整表单提交。 */
  private static extractAllHidden(html: string): Record<string, string> {
    const map: Record<string, string> = {};
    const tagRe: RegExp = /<input[^>]*type\s*=\s*["']?hidden["']?[^>]*>/gi;
    const tags: ESObject | null = html.match(tagRe);
    if (tags === null) {
      return map;
    }
    for (let i = 0; i < tags.length; i++) {
      const tag: string = tags[i];
      const nameM: ESObject | null = tag.match(/name\s*=\s*["']?([^"'>\s]+)/i);
      const valM: ESObject | null = tag.match(/value\s*=\s*["']?([^"'>\s]*)/i);
      if (nameM !== null) {
        map[nameM[1]] = valM !== null ? valM[1] : '';
      }
    }
    return map;
  }

  /** 从登录页 HTML 取 RSA 公钥 {modulus, exponent}，均为 base64。 */
  private static async fetchPublicKey(): Promise<RsaPublicKey> {
    const res: HttpResult = await HttpClient.get('/jwglxt/xtgl/login_getPublicKey.html');
    try {
      const obj: ESObject = JSON.parse(res.body);
      return {
        modulus: (obj['modulus'] as string) ?? '',
        exponent: (obj['exponent'] as string) ?? ''
      };
    } catch (e) {
      return { modulus: '', exponent: '' };
    }
  }


  /** 退出登录：清空会话、本地 Cookie 持久化、自动重登凭据、缓存资料、离线模式 */
  static logout(): void {
    HttpClient.clearCookie();
    DataStore.put(DataStore.KEY_SESSION_COOKIE, '');
    DataStore.put(DataStore.KEY_AUTO_ACCOUNT, '');
    DataStore.put(DataStore.KEY_AUTO_PWD, '');
    // 密码本体在系统密钥库：只清 DataStore 会留下"账号空了、密钥库里还留着密码"的脏状态
    SecureCred.clear();
    DataStore.put(DataStore.KEY_CAS_TGC, ''); // 清除统一认证票根（CASTGC）
    DataStore.put(DataStore.KEY_CAS_TGC_AT, ''); // 连同续期记账一起清，否则下次登录会被判"快过期"
    DataStore.put(DataStore.KEY_CAS_TGC_TTL, '');
    DataStore.put(DataStore.KEY_CAS_RENEW_AT, '');
    DataStore.put(DataStore.KEY_SSO_COOKIES, ''); // 清除统一认证/服务大厅 SSO 会话
    // 统一认证 Cookie 罐（CasApi 持久化的 authserver 全量 Cookie）：不清的话，
    // 换账号后云课堂等子系统会带着上一个账号的认证态去请求，表现为"看到了别人的数据"
    DataStore.put(DataStore.KEY_CAS_AUTH_COOKIES, '');
    DataStore.put(DataStore.KEY_CAS_FP_SEEN, '0');
    // 子系统会话必须一起清：否则同一台设备换账号后，图书馆会直接显示上一个账号的在借图书
    LibApi.resetAll();
    // 一卡通同理（会话 + 余额/流水缓存 + 查询密码）。EcardApi 反向依赖 JwApi，
    // 这里不能 import（会成环），所以持久层用前缀清、内存层由调用方调 EcardApi.clearOnLogout()。
    DataStore.removeByPrefix('ecard_');
    // ★ 服务器数据缓存必须清：改前只清 Cookie 不碰缓存，换账号登录后
    //   首页/课表/成绩会先显示上一个账号的数据（真实串号），要等下一轮刷新才盖掉。
    JwApi.clearServerCache();
    // 云课堂原先是原生接口层（CloudClassApi）持有一份 session/cookie；该模块未接入界面
    // 已移出编译范围（publishing/experimental/cloud-class/），这里保留同样两条清理，
    // 避免历史版本残留的键继续留在设备上。
    DataStore.remove('cc_session');
    DataStore.remove('cc_cookie');
    // 清除缓存的登录资料，确保下次打开回到登录页而不是直接进主页
    DataStore.cacheProfile(null);
    AppState.clear();
    HttpClient.setOfflineMode(true);
  }

  /**
   * 清空「从服务器拉下来的」全部数据缓存（退出登录 / 换账号时调用）。
   *
   * 只清服务器数据，**不动**用户自己创作的内容（自建课程、调课覆盖、成绩白名单、
   * 新闻收藏、课程配色）：那些是设备上的用户资产，退出再登回来不该消失。
   * `clearMockPollutedCache()` 的取子集与之相反 —— 那个只关心演示数据污染。
   */
  static clearServerCache(): void {
    const keys: string[] = [
      DataStore.KEY_PROFILE, DataStore.KEY_PHOTO,
      DataStore.KEY_COURSES, DataStore.KEY_COURSES_FETCH,
      DataStore.KEY_TERM_SCORES, DataStore.KEY_EXAMS,
      DataStore.KEY_ACADEMIC, DataStore.KEY_LEVEL_EXAMS,
      DataStore.KEY_PLAN_PROGRESS,
      DataStore.KEY_NOTICES, DataStore.KEY_NOTICES_JWC, DataStore.KEY_JWC_CAL,
      DataStore.KEY_TEACHING_CAL,
      DataStore.KEY_OVERALL_GRADES,
      // 空闲教室结果里含"使用班级"，属于教务侧数据；条件树也该跟着会话一起清
      DataStore.KEY_EMPTY_ROOMS, DataStore.KEY_EMPTY_COND,
      // 通知中心首屏里含教务通知（个人数据），登出必须一起清
      DataStore.KEY_NOTICE_CENTER
    ];
    for (let i: number = 0; i < keys.length; i++) {
      DataStore.remove(keys[i]);
    }
    // 按学期动态生成的键（历史学期课表 / 考试）：小值在 Preferences、
    // 上百 KB 的课表在 kv_big 目录，removeByPrefix 两者都扫。
    DataStore.removeByPrefix('cache_courses_');
    DataStore.removeByPrefix('cache_exams_v2_');
    DataStore.removeByPrefix('cache_term_scores_');
    DataStore.removeByPrefix('notice_jw_');
    // 内存层：不清的话 loadCachedCourses 会继续从 coursesMem 返回上一账号的课表
    JwApi.clearMemCaches();
    DataStore.remove(DataStore.KEY_CACHE_TIME);
    DataStore.clearCacheStamps();
  }



  /**
   * 切换学期（全局设置）。同步更新 JwApi.term 与 AppState.term，
   * 持久化到 DataStore.KEY_DS_TERM 供启动恢复。各页（首页/课表/成绩/考试）依赖 term 重新计算周次/拉数据。
   */
  /**
   * 应用「自定义开学时间」覆盖：仅当开学时间来源为「使用自定义时间」（DataStore.termStartMode()==='custom'）
   * 且该学期存在自定义开学日时，返回覆盖后的副本；「跟随教务系统」或未自定义时原样返回。
   * 集中在此处理，保证首页/课程表/桌面卡片等所有周次推算一致，且同步课表不会被教务值改回。
   */
  static applyCustomStart(term: TermInfo): TermInfo {
    // 逻辑已收敛到 TermBase（跟随自定义/校历/映射表），这里只做委托，避免两处口径分叉
    const b = TermBase.resolve(term.id);
    const merged: TermInfo = {
      id: term.id,
      label: term.label,
      startDate: b.startDate,
      totalWeeks: b.totalWeeks
    };
    return TermBase.applyCustom(merged);
  }

  static setTerm(term: TermInfo): void {
    const t: TermInfo = JwApi.applyCustomStart(term);
    JwApi.term = t;
    AppState.term = t;
    AppState.termExplicit = true; // 标记"学期已就绪"，提醒排程不再回退到默认值
    DataStore.put(DataStore.KEY_DS_TERM, term.id);
    // 广播学期变化，供各页（课程表等）@StorageProp @Watch 监听同步切换
    AppStorage.setOrCreate('currentTermId', term.id);
  }

  /** 学生基本信息（真实数据取自课表接口返回的 xsxx） */
  static async getProfile(): Promise<UserProfile> {
    if (JwApi.USE_MOCK) {
      return JwApi.delay(MockData.PROFILE, 200);
    }
    // 优先读缓存
    const cached: UserProfile | null = DataStore.loadCachedProfile();
    if (cached !== null && cached.name.length > 0) {
      return cached;
    }
    const parts: string[] = JwApi.term.id.split('-');
    const xnm: string = parts[0];
    const xqm: string = JwApi.xqmOf(JwApi.term.id);
    const res: HttpResult = await HttpClient.postForm('/jwglxt/kbcx/xskbcx_cxXsgrkb.html', { 'xnm': xnm, 'xqm': xqm });
    try {
      const root: ESObject = JSON.parse(res.body);
      const xs: ESObject = (root['xsxx'] as ESObject) ?? {};
      if (xs === null || xs === undefined) {
        throw new Error('no xsxx');
      }
      const nj: string = (xs['NJDM_ID'] as string) ?? '';
      const profile: UserProfile = {
        studentId: (xs['XH'] as string) ?? AppState.account,
        name: (xs['XM'] as string) ?? '',
        college: (xs['JGMC'] as string) ?? '',
        major: (xs['ZYMC'] as string) ?? '',
        className: (xs['BJMC'] as string) ?? '',
        grade: nj.length > 0 ? `${nj}级` : '',
        counselor: '', // 教务系统不提供辅导员字段
        eduSystem: (xs['XZ'] as string) ?? '',
        status: (xs['XJZT'] as string) ?? T('在读')
      };
      // 学院字段：课表 xsxx 无 JGMC，尝试从"查询个人信息"页面补全
      if (profile.name.length > 0 && profile.college.length === 0) {
        const enriched: UserProfile | null = await JwApi.fetchFullProfile();
        if (enriched !== null) {
          if (enriched.college.length > 0) {
            profile.college = enriched.college;
          }
          if (enriched.major.length > 0) {
            profile.major = enriched.major;
          }
          if (enriched.className.length > 0) {
            profile.className = enriched.className;
          }
          if (enriched.grade.length > 0) {
            profile.grade = enriched.grade;
          }
          if (enriched.eduSystem.length > 0) {
            profile.eduSystem = enriched.eduSystem;
          }
        }
      }
      if (profile.name.length > 0) {
        DataStore.cacheProfile(profile);
      }
      return profile;
    } catch (e) {
      // 未登录或返回非 JSON（如登录页 HTML）时，返回空资料，交由上层判断登录态
      return {
        studentId: AppState.account,
        name: '',
        college: '',
        major: '',
        className: '',
        grade: '',
        counselor: '',
        eduSystem: '',
        status: '未登录'
      };
    }
  }

  /**
   * 拉取"查询个人信息"页面，补充学生资料的学院、年级等字段（课表 xsxx 不含 JGMC）。
   * 从 /jwglxt/xsxxxggl/xsgrxxwh_cxXsgrxx.html?gnmkdm=N100801 解析纯文本。
   */
  static async fetchFullProfile(): Promise<UserProfile | null> {
    if (JwApi.USE_MOCK) {
      return null;
    }
    try {
      const res: HttpResult = await HttpClient.get(
        '/jwglxt/xsxxxggl/xsgrxxwh_cxXsgrxx.html?gnmkdm=N100801&layout=default');
      const html: string = res.body;
      // 提取字段：学号/姓名/性别/出生/民族/政治面貌/年级/学院/专业/班级/学制/学籍状态
      const grab: (re: RegExp) => string = (re: RegExp): string => {
        const m: RegExpExecArray | null = re.exec(html);
        return m !== null ? m[1].trim() : '';
      };
      const name: string = grab(/姓名[：:]\s*<[^>]*>([^<]+)/);
      const xh: string = grab(/学号[：:]\s*<[^>]*>([^<]+)/);
      const xb: string = grab(/性别[：:]\s*<[^>]*>([^<]+)/);
      const mz: string = grab(/民族[：:]\s*<[^>]*>([^<]+)/);
      const zzmm: string = grab(/政治面貌[：:]\s*<[^>]*>([^<]+)/);
      const nj: string = grab(/年级[：:]\s*<[^>]*>([^<]+)/);
      const xy: string = grab(/学院[：:]\s*<[^>]*>([^<]+)/) || grab(/学院名称[：:]\s*<[^>]*>([^<]+)/);
      const zy: string = grab(/专业[：:]\s*<[^>]*>([^<]+)/) || grab(/专业名称[：:]\s*<[^>]*>([^<]+)/);
      const bj: string = grab(/班级[：:]\s*<[^>]*>([^<]+)/) || grab(/班级名称[：:]\s*<[^>]*>([^<]+)/);
      const xz: string = grab(/学制[：:]\s*<[^>]*>([^<]+)/);
      const xjzt: string = grab(/学籍状态[：:]\s*<[^>]*>([^<]+)/);
      if (name.length === 0 && xh.length === 0) {
        return null;
      }
      // 合并到现有 profile（保留课表已有字段，未取到的置空）
      const merged: UserProfile = {
        studentId: xh.length > 0 ? xh : AppState.account,
        name: name,
        college: xy,
        major: zy,
        className: bj,
        grade: nj,
        counselor: '',
        eduSystem: xz,
        status: xjzt.length > 0 ? xjzt : (AppState.profile !== null ? AppState.profile.status : '在读')
      };
      DataStore.cacheProfile(merged);
      return merged;
    } catch (e) {
      return null;
    }
  }

  /** 某学期的课表缓存键（当前学期走全局 KEY_COURSES，历史学期走本键） */
  static termCoursesKey(termId: string): string {
    return `cache_courses_${termId}`;
  }

  /**
   * 某学期的成绩缓存键（当前学期走全局 KEY_TERM_SCORES，历史学期走 `cache_term_scores_<termId>`）。
   *
   * 历史学期也必须落盘：学期档案 / 绩点走势需要逐学期明细，而这两处恰恰常在
   * 没网的时候被翻。键分开还顺手避免了"切学期把别的学期成绩覆盖掉"的老坑。
   */
  static termScoresKey(termId: string): string {
    return termId === JwApi.term.id ? DataStore.KEY_TERM_SCORES : `cache_term_scores_${termId}`;
  }

  /** 课程表 */
  static async getCourses(termId: string): Promise<CourseItem[]> {
    if (JwApi.USE_MOCK) {
      const list: CourseItem[] = MockData.courses();
      // ⚠ 演示数据不写真实缓存：否则切回真实登录后首页会读到 mock 课表（个人数据显示成演示学生）
      JwApi.markCoursesFetched(termId);
      return JwApi.delay(list, 500);
    }
    const parts: string[] = termId.split('-');
    const xnm: string = parts[0];
    const xqm: string = JwApi.xqmOf(termId);
    const res: HttpResult = await HttpClient.postForm(JwApi.COURSE_URL, { 'xnm': xnm, 'xqm': xqm });
    let root: ESObject;
    try {
      root = JSON.parse(res.body);
    } catch (e) {
      LogStore.logNet(T('课表'), '解析', T('异常'),
        { url: JwApi.COURSE_URL, status: `${res.code}`, error: LogStore.errorOf(e as Object), body: res.body, detail: `xnm=${xnm} xqm=${xqm}` });
      throw e as Error;
    }
    const kbList: ESObject[] = (root['kbList'] as ESObject[]) ?? [];
    let list: CourseItem[] = [];
    for (let i = 0; i < kbList.length; i++) {
      list.push(JwApi.mapCourse(kbList[i]));
    }
    // 合并 sjkList（线上选修课/实践课，无固定时间地点，如"大国兵器""脑洞大开"）。
    // 2026-10 抓包实测：这些课只有周次（qsjsz="1-7周"）、无星期节次，只出现在 sjkList，
    // 不画到周课表格子，但属于本学期的选课清单，必须一并纳入，否则"课缺失"。
    const sjkList: ESObject[] = (root['sjkList'] as ESObject[]) ?? [];
    for (let i = 0; i < sjkList.length; i++) {
      const sc: CourseItem = JwApi.mapSjkCourse(sjkList[i]);
      // 与 kbList 去重（同名课程不重复加）
      if (!JwApi.hasCourseName(list, sc.name)) {
        list.push(sc);
      }
    }
    // 合并 kbList 里被周次段拆开的同一门课（否则课表格子叠出两张一样的卡，见 dedupeCourses 注释）
    list = JwApi.dedupeCourses(list);
    // 只有当前学期的课表才写全局键；其他学期写专属键。
    // 否则在课表页切到历史学期后，全局键会被历史学期课表覆盖，
    // 首页/今日课表/桌面卡片/课前提醒会集体读成上学期（真机复现过）。
    const cacheKey: string = termId === JwApi.term.id ? DataStore.KEY_COURSES : JwApi.termCoursesKey(termId);
    // 空列表不落盘。教务偶发返回 HTTP 200 + 空 items（会话半失效、服务重启、学期没排课），
    // 一次空响应就会把整学期课表清空并刷新时间戳，之后 30 分钟不再重试 ——
    // 用户看到的是"课表突然全空且怎么下拉都不回来"。
    if (list.length > 0) {
      DataStore.cacheJSON(cacheKey, JSON.stringify(list));
    }
    // 保存"原始导入识别文件"：教务系统课表接口的原始响应体全文（课表页底部可查看）
    // 条数记的是**去重后**的条数：原文件页要跟课表页显示的条数对得上，
    // 记原始条数会出现「文件里写 118 节、课表只有 116 节」的困惑。
    CourseRawStore.save(termId, res.body, JwApi.COURSE_URL, list.length);
    // 记录"今天已查询识别"，同一天内不再自动重复请求
    JwApi.markCoursesFetched(termId);
    LogStore.logNet(T('课表'), '获取', T('成功'),
      { url: JwApi.COURSE_URL, status: `${res.code}`, detail: `${list.length}节 xnm=${xnm} xqm=${xqm}` });
    // 对外返回应用了本地调课 / 节假日停课 / 导入课表的版本；
    // 上面写进缓存的是 raw（否则二次 apply 会叠加派生条目，且「恢复原样」会失效）
    return CourseOverlay.apply(list, termId);
  }

  /** 正方课表查询接口（同时作为"课表原文件"的来源标识） */
  private static readonly COURSE_URL: string = '/jwglxt/kbcx/xskbcx_cxXsgrkb.html';

  /** 标记"今天已成功查询识别课表"（学期 + 日期） */
  private static markCoursesFetched(termId: string): void {
    DataStore.put(DataStore.KEY_COURSES_FETCH, `${termId}|${DateUtil.format(new Date())}`);
  }

  /** 今天是否已成功查询识别过该学期课表（同一天内直接读缓存，每天只自动查询一次） */
  static coursesFetchedToday(termId: string): boolean {
    const raw: string = DataStore.get(DataStore.KEY_COURSES_FETCH);
    if (raw.length === 0) {
      return false;
    }
    const idx: number = raw.lastIndexOf('|');
    if (idx < 0) {
      return false;
    }
    const storedTerm: string = raw.substring(0, idx);
    const storedDate: string = raw.substring(idx + 1);
    return storedTerm === termId && storedDate === DateUtil.format(new Date());
  }

  /**
   * 课表智能获取：默认**每天只查询识别一次**（当天已有成功记录 → 直接返回缓存，不再请求教务系统）；
   * force=true 时强制重新查询识别（课表页刷新按钮、原文件缺失需要重取时）。
   * 获取失败时回退上次成功缓存（有缓存返回缓存，无缓存才抛出）。
   */
  static async getCoursesSmart(termId: string, force: boolean): Promise<CourseItem[]> {
    const key: string = `${termId}|${force}`;
    const running: Promise<CourseItem[]> | undefined = JwApi.coursesInflight.get(key);
    if (running !== undefined) {
      return running;
    }
    const task: Promise<CourseItem[]> = JwApi.getCoursesSmartInner(termId, force).then((v: CourseItem[]) => {
      JwApi.coursesInflight.delete(key);
      return v;
    }).catch((e: Object) => {
      JwApi.coursesInflight.delete(key);
      throw e as Error;
    });
    JwApi.coursesInflight.set(key, task);
    return task;
  }

  /** getCoursesSmart 实际执行体（单飞内层） */
  private static async getCoursesSmartInner(termId: string, force: boolean): Promise<CourseItem[]> {
    if (!force && JwApi.coursesFetchedToday(termId)) {
      const cached: CourseItem[] = JwApi.loadCachedCourses(termId);
      if (cached.length > 0) {
        return cached;
      }
    }
    try {
      return await JwApi.getCourses(termId);
    } catch (e) {
      const cached: CourseItem[] = JwApi.loadCachedCourses(termId);
      if (cached.length > 0) {
        LogStore.log('课表', '获取', '失败回退缓存', LogStore.errorOf(e as Object));
        // 标记：这份是旧数据，refreshAll 不许拿它当"新数据"重写缓存并刷新时间戳
        JwApi.noteCacheFallback('courses');
        return cached;
      }
      throw e as Error;
    }
  }

  /** 考试安排 */
  static async getExams(termId: string): Promise<ExamItem[]> {
    if (JwApi.USE_MOCK) {
      const list: ExamItem[] = MockData.exams();
      // 演示数据不写真实缓存（避免污染真实登录后的考试安排）
      return JwApi.delay(list, 500);
    }
    // 单飞：日志里出现过同一参数并行请求两次（refreshAll + 页面），直接复用进行中的 Promise
    const running: Promise<ExamItem[]> | undefined = JwApi.examsInflight.get(termId);
    if (running !== undefined) {
      return running;
    }
    const task: Promise<ExamItem[]> = JwApi.getExamsInner(termId).then((list: ExamItem[]) => {
      JwApi.examsInflight.delete(termId);
      return list;
    }).catch((err: Object) => {
      JwApi.examsInflight.delete(termId);
      throw err as Error;
    });
    JwApi.examsInflight.set(termId, task);
    try {
      // 叠加用户覆盖层（自建 / 改过 / 隐藏过的场次）：教务缓存本身保持原样，
      // 否则用户删掉的自建考试会被下一次教务刷新重新写回缓存
      return ExamOverlay.apply(termId, await task);
    } catch (e) {
      const cached: ExamItem[] = JwApi.loadCachedExams(termId);
      if (cached.length > 0) {
        LogStore.log('考试', '获取', '失败回退缓存', LogStore.errorOf(e as Object));
        JwApi.noteCacheFallback('exams');
        return cached;
      }
      throw e as Error;
    }
  }

  /** 考试安排真实拉取（内部，失败由 getExams 统一回退缓存） */
  private static async getExamsInner(termId: string): Promise<ExamItem[]> {
    const parts: string[] = termId.split('-');
    const xnm: string = parts[0];
    const xqm: string = JwApi.xqmOf(termId);
    // 补全分页/排序参数：缺 showCount 时教务默认每页 10 条，考试多于一页会被截断（表现为"考试不全"）
    const res: HttpResult = await HttpClient.postForm('/jwglxt/kwgl/kscx_cxXsksxxIndex.html', {
      'doType': 'query',
      'xnm': xnm,
      'xqm': xqm,
      'queryModel.showCount': '100',
      'queryModel.currentPage': '1',
      'queryModel.sortName': 'kssj',
      'queryModel.sortOrder': 'asc'
    });
    let root: ESObject;
    try {
      root = JSON.parse(res.body);
    } catch (e) {
      LogStore.logNet(T('考试'), '解析', T('异常'),
        { url: '/jwglxt/kwgl/kscx_cxXsksxxIndex.html', status: `${res.code}`, error: LogStore.errorOf(e as Object), body: res.body, detail: `xnm=${xnm} xqm=${xqm}` });
      throw e as Error;
    }
    const items: ESObject[] = (root['items'] as ESObject[]) ?? [];
    const list: ExamItem[] = [];
    for (let i = 0; i < items.length; i++) {
      list.push(JwApi.mapExam(items[i]));
    }
    // 按学期分别缓存：同一键会被不同学期的结果互相覆盖，切回上学期会读到别的学期考试
    // 空列表不落盘（同课表：一次空响应不该把已缓存的考试清掉）
    if (list.length > 0) {
      DataStore.cacheJSON(JwApi.examCacheKey(termId), JSON.stringify(list));
    }
    LogStore.logNet(T('考试'), '获取', T('成功'),
      { url: '/jwglxt/kwgl/kscx_cxXsksxxIndex.html', status: `${res.code}`, detail: `${list.length}条 xnm=${xnm} xqm=${xqm}` });
    return list;
  }

  /** 考试缓存键（按学期隔离） */
  private static examCacheKey(termId: string): string {
    // v2：修正课程名字段（kcmc）后升版，旧缓存里的「学期期末考试」标题自然失效
    return `cache_exams_v2_${termId}`;
  }

  /**
   * 该学期考试缓存是否仍在有效期内（10 分钟）。
   *
   * `getExams()` 本体刻意**不做** TTL 判断：切学期、下拉刷新必须能真发请求。
   * 节流交给页面 —— 反复进出考试页不该每次都 POST 一次（考点/座位号当天不会变）。
   */
  static examsFresh(termId: string): boolean {
    return CacheTtl.isFreshNormal(JwApi.examCacheKey(termId));
  }

  /** 等级考试（考级项目报名 kjbm_cxXskjbm）请求 URL（xmlbfl 只能放 query，不能进 body） */
  private static readonly LEVEL_EXAM_URL: string =
    '/jwglxt/kjgl/kjbm_cxXskjbm.html?doType=query&pkey=&xmlbfl=1001&gnmkdm=N2510';

  /**
   * 等级考试成绩（四六级 CET4/CET6 + 全国计算机等级）。
   * 南医大无独立「等级考试成绩查询」模块，四六级与计算机等级成绩都挤在
   * 「考级项目报名」接口 kjbm_cxXskjbm.html?doType=query 的列表里。
   * 关键：通过判定只能用 xmcj（项目成绩），不能用 shjg（那是报名审核，不是考试通过）。
   */
  /**
   * 等级考试（四六级 / 全国计算机）。
   *
   * @param force true = 用户主动同步 / 手动刷新，**无视 TTL 真发一次**
   *
   * ★ TTL 短路（2026-11-07 第 9 轮）：改前每进一次学业页、每次启动 refreshAll
   *   都会 POST 一次这个接口。等级考试一年就两次出分，30 分钟内重复拉纯属浪费，
   *   而且它和「总评成绩」一起构成学业页的两条大请求（离线时白等）。
   *   语义与其它接口一致：**TTL 只决定要不要发请求，不影响失败回退缓存**。
   */
  static async getLevelExams(force: boolean = false): Promise<LevelExamSummary> {
    const empty: LevelExamSummary = {
      hasData: false, cet4: -1, cet4Passed: false, cet6: -1, cet6Passed: false,
      computerName: '', computerPassed: false, items: []
    };
    if (JwApi.USE_MOCK) {
      return JwApi.delay(MockData.levelExams(), 300);
    }
    if (!force && CacheTtl.isFreshHeavy(DataStore.KEY_LEVEL_EXAMS)) {
      const hit: LevelExamSummary | null = JwApi.loadCachedLevelExams();
      // 只有"确实有数据"才算命中：`hasData:false` 的缓存不该拦住一次真实查询
      // （否则用户考完试永远看不到新成绩，要等缓存过期）
      if (hit !== null && hit.hasData) {
        return hit;
      }
    }
    try {
      const res: HttpResult = await HttpClient.postForm(JwApi.LEVEL_EXAM_URL, {
        '_search': 'false',
        'nd': `${Date.now()}`,
        'queryModel.showCount': '500',
        'queryModel.currentPage': '1',
        'queryModel.sortName': 'bmsj ',
        'queryModel.sortOrder': 'desc',
        'time': '0'
      });
      const root: ESObject = JSON.parse(res.body);
      const items: ESObject[] = (root['items'] as ESObject[]) ?? [];
      const list: LevelExamItem[] = [];
      for (let i = 0; i < items.length; i++) {
        const it: ESObject = items[i];
        const catCode: string = (it['xmlbdm'] as string) ?? '';
        // 过滤火车票优惠卡（03）等无成绩项目，只留 CET(05) 与全国计算机(08)
        if (catCode !== '05' && catCode !== '08') {
          continue;
        }
        const scoreRaw: string = (it['xmcj'] as string) ?? '';
        list.push({
          id: (it['xsbmqk_id'] as string) ?? '',
          categoryCode: catCode,
          categoryName: (it['xmlbmc'] as string) ?? '',
          name: (it['xmmc'] as string) ?? '',
          score: scoreRaw,
          examTime: (it['kssj'] as string) ?? '',
          schoolYear: (it['xnmc'] as string) ?? '',
          certNo: (it['zsbh'] as string) ?? ''
        });
      }
      const summary: LevelExamSummary = JwApi.summarizeLevelExams(list);
      // 无记录的 summary 不落盘：一次空响应会把四六级/计算机成绩整块抹掉
      if (summary.hasData) {
        DataStore.cacheJSON(DataStore.KEY_LEVEL_EXAMS, JSON.stringify(summary));
      }
      LogStore.logNet(T('等级考试'), '获取', T('成功'),
        { url: JwApi.LEVEL_EXAM_URL, status: `${res.code}`, detail: `${list.length}条` });
      return summary;
    } catch (e) {
      LogStore.log('等级考试', '获取', '失败，回退缓存', LogStore.errorOf(e as Object));
      // 有缓存就交回缓存（这才符合「网络失败不该让已显示的数据消失」），
      // 没有缓存才抛出去，让调用方走「保留现状 + 下一轮补拉」而不是把空值当结果收下。
      const cachedLevel: LevelExamSummary | null = JwApi.loadCachedLevelExams();
      if (cachedLevel !== null) {
        // 标记「本轮静默回退了缓存」：否则 fetchWithRetry 看到的是一次成功调用，
        // 刷新状态会显示"全部最新"，而实际上这一项是旧值
        JwApi.noteCacheFallback('level');
        return cachedLevel;
      }
      throw e as Error;
    }
  }

  /** 汇总等级考试记录：按类别取最优成绩 + 通过判定（CET≥425，计算机"合格"档） */
  private static summarizeLevelExams(items: LevelExamItem[]): LevelExamSummary {
    const out: LevelExamSummary = {
      hasData: items.length > 0, cet4: -1, cet4Passed: false, cet6: -1, cet6Passed: false,
      computerName: '', computerPassed: false, items: items
    };
    for (const it of items) {
      if (it.categoryCode === '05') {
        // CET：取 float(xmcj) 最高分
        const num: number = JwApi.levelExamScoreNumber(it.score);
        if (it.name.indexOf('CET4') >= 0 || it.name.indexOf('四级') >= 0) {
          if (num > out.cet4) {
            out.cet4 = num;
          }
        } else if (it.name.indexOf('CET6') >= 0 || it.name.indexOf('六级') >= 0) {
          if (num > out.cet6) {
            out.cet6 = num;
          }
        }
      } else if (it.categoryCode === '08') {
        // 全国计算机：任一条 xmcj 为"合格"档即通过
        if (JwApi.levelExamComputerPassed(it.score)) {
          out.computerPassed = true;
        }
        if (out.computerName.length === 0 && it.name.length > 0) {
          out.computerName = it.name;
        }
      }
    }
    out.cet4Passed = out.cet4 >= 425;
    out.cet6Passed = out.cet6 >= 425;
    return out;
  }

  /** 等级考试分数转数字：数字字符串转 float，中文/空返回 -1 */
  private static levelExamScoreNumber(score: string): number {
    const t: string = (score ?? '').trim();
    if (t.length === 0) {
      return -1;
    }
    const num: number = Number(t);
    if (isNaN(num)) {
      return -1;
    }
    return num;
  }

  /** 计算机等级是否通过：xmcj 为"合格"档（合格/优秀/良好等非"不及格/不合格"） */
  private static levelExamComputerPassed(score: string): boolean {
    const t: string = (score ?? '').trim();
    if (t.length === 0) {
      return false;
    }
    if (t.indexOf('不合格') >= 0 || t.indexOf('不及格') >= 0) {
      return false;
    }
    // 五级制合格档：合格 / 良好 / 优秀 / 中等 / 及格 均视为通过
    return t.indexOf('合格') >= 0 || t.indexOf('良好') >= 0 || t.indexOf('优秀') >= 0
      || t.indexOf('中等') >= 0 || t.indexOf('及格') >= 0 || t.indexOf('通过') >= 0;
  }

  /** 读取等级考试缓存（浏览模式返回演示数据，理由同 loadCachedCourses） */
  static loadCachedLevelExams(): LevelExamSummary | null {
    if (JwApi.USE_MOCK) {
      return MockData.levelExams();
    }
    const stamp: string = DataStore.cacheStamp(DataStore.KEY_LEVEL_EXAMS);
    if (JwApi.levelExamsMem !== null && stamp === JwApi.levelExamsMemStamp) {
      return JwApi.levelExamsMem;
    }
    const raw: string = DataStore.loadJSON(DataStore.KEY_LEVEL_EXAMS);
    if (raw.length === 0) {
      return null;
    }
    try {
      const v: LevelExamSummary = JSON.parse(raw) as LevelExamSummary;
      JwApi.levelExamsMem = v;
      JwApi.levelExamsMemStamp = stamp;
      return v;
    } catch (e) {
      return null;
    }
  }

  /** 读取缓存中的培养方案完成情况（浏览模式返回演示数据，理由同 loadCachedCourses） */
  static loadCachedPlanProgress(): PlanProgress | null {
    if (JwApi.USE_MOCK) {
      // 传 JwApi.term 而不是让 Mock 自己按"今天"推学期：用户切过学期后两处会打架
      return MockData.planProgress(JwApi.term);
    }
    const stamp: string = DataStore.cacheStamp(DataStore.KEY_PLAN_PROGRESS);
    if (JwApi.planProgressMem !== null && stamp === JwApi.planProgressMemStamp) {
      return JwApi.planProgressMem;
    }
    const raw: string = DataStore.loadJSON(DataStore.KEY_PLAN_PROGRESS);
    if (raw.length === 0) {
      return null;
    }
    try {
      const v: PlanProgress = JSON.parse(raw) as PlanProgress;
      JwApi.planProgressMem = v;
      JwApi.planProgressMemStamp = stamp;
      return v;
    } catch (e) {
      return null;
    }
  }

  /** 学期列表：本地生成（与正方学年/学期 select 一致，不依赖网络），保证学年学期选择可用 */
  static async getTerms(): Promise<TermInfo[]> {
    if (JwApi.USE_MOCK) {
      return JwApi.delay(MockData.terms(JwApi.term), 150);
    }
    return JwApi.buildLocalTerms();
  }

  /** 各学期成绩（默认当前学期，可传入指定学期 id 如 2024-2025-2） */
  static async getTermScores(termId?: string): Promise<TermScore[]> {
    const key: string = termId ?? '';
    const running: Promise<TermScore[]> | undefined = JwApi.scoresInflight.get(key);
    if (running !== undefined) {
      return running;
    }
    const task: Promise<TermScore[]> = JwApi.getTermScoresFetch(termId).then((v: TermScore[]) => {
      JwApi.scoresInflight.delete(key);
      return v;
    }).catch((e: Object) => {
      JwApi.scoresInflight.delete(key);
      throw e as Error;
    });
    JwApi.scoresInflight.set(key, task);
    return task;
  }

  /** getTermScores 的外层（mock + 失败回退缓存），真实拉取在 getTermScoresInner */
  private static async getTermScoresFetch(termId?: string): Promise<TermScore[]> {
    if (JwApi.USE_MOCK) {
      return JwApi.delay(MockData.termScores(MockData.terms(JwApi.term)), 600);
    }
    const realTermId: string = termId ?? JwApi.term.id;
    try {
      return await JwApi.getTermScoresInner(realTermId);
    } catch (e) {
      // 失败回退缓存：当前学期与历史学期**各有各的键**，都能回退。
      // （改前只回退当前学期，因为历史学期根本没落盘 ⇒ 离线翻历史成绩必然空白，
      //   而"翻历史成绩"恰恰是最不需要联网的时刻。）
      const cached: TermScore[] = JwApi.loadCachedTermScores(realTermId);
      if (cached.length > 0) {
        LogStore.log('成绩', '获取', '失败回退缓存', LogStore.errorOf(e as Object));
        // ★ 必须标记：否则 fetchWithRetry 认为「成功拿到新数据」⇒ isFreshResult 通过
        //   ⇒ fromCacheCount 少算 ⇒ allFresh 误为 true ⇒ 把一次真实失败当成
        //   「会话有效」，顺手 clearSessionExpired() + resetRecoverBudget()。
        JwApi.noteCacheFallback('scores');
        return cached;
      }
      throw e as Error;
    }
  }

  /** 各学期成绩真实拉取（内部，失败由 getTermScores 统一回退缓存） */
  private static async getTermScoresInner(realTermId: string): Promise<TermScore[]> {
    const parts: string[] = realTermId.split('-');
    const xnm: string = parts[0];
    const xqm: string = JwApi.xqmOf(realTermId);
    const res: HttpResult = await HttpClient.postForm('/jwglxt/cjcx/cjcx_cxDgXscj.html',
      { 'doType': 'query', 'xnm': xnm, 'xqm': xqm, 'queryModel.showCount': '100' });
    const root: ESObject = JSON.parse(res.body);
    const items: ESObject[] = (root['items'] as ESObject[]) ?? [];
    const scores: ScoreItem[] = [];
    for (let i = 0; i < items.length; i++) {
      scores.push(JwApi.mapScore(items[i], realTermId));
    }
    let gpaW: number = 0;
    let creditSum: number = 0;
    let scoreSum: number = 0;
    let scoreCount: number = 0;
    for (const s of scores) {
      gpaW += s.gradePoint * s.credit;
      creditSum += s.credit;
      if (s.score > 0) {
        scoreSum += s.score;
        scoreCount++;
      }
    }
    // 查询学期 label（用 JwApi.terms 映射，未找到时回退为 id）
    const termLabel: string = JwApi.term.id === realTermId ? JwApi.term.label : realTermId;
    const ts: TermScore = {
      termId: realTermId,
      termLabel: termLabel,
      gpa: creditSum > 0 ? gpaW / creditSum : 0,
      avgScore: scoreCount > 0 ? scoreSum / scoreCount : 0,
      totalCredit: creditSum,
      earnedCredit: creditSum,
      rank: 0, // ⚠ 排名**不在教务系统**：真源是自助打印 tydy.njmu.edu.cn（POST /admin/springReport/show）
      classSize: 0,
      items: scores
    };
    const result: TermScore[] = [ts];
    // ★ `scores.length > 0` 不能省：result 恒为 1 元素（ts 即使 items 为空也非空），
    //   所以「result.length > 0」这种判空天然失效。没有这道闸门时，开学初/接口
    //   偶发返空就会把「空壳 TermScore」落盘，同时刷新 cache_time:cache_term_scores
    //   ⇒ HEAVY_MS(30min) 内不再重试 ⇒ 总评 / 成绩分布 / 学期档案 / 绩点走势一起空。
    //
    //   历史学期改成**各自独立键**落盘（改前只存当前学期）：键按学期分开 ⇒
    //   不会互相覆盖，也不会把几份几百 KB 的成绩塞进同一个大值文件。
    if (scores.length > 0) {
      DataStore.cacheJSON(JwApi.termScoresKey(realTermId), JSON.stringify(result));
    }
    LogStore.logNet(T('成绩'), '获取', T('成功'),
      { method: 'POST', url: '/jwglxt/cjcx/cjcx_cxDgXscj.html', status: `${res.code}`,
        detail: `${scores.length}条 GPA=${ts.gpa.toFixed(2)} ${termLabel}` });
    return result;
  }

  /** 消息/通知（真实接口：POST /jwglxt/xtgl/index_cxDbsy.html?doType=query
   *  Form: sfyy=0(全部)/1(已阅)/2(待阅) + queryModel.sortName=cjsj+(末尾空格) -> JSON items[]
   *  状态字段是 clzt：0=已处理(已读)、2=未处理(未读)；xxbt=标题、xxnr=正文、cjsj=创建时间。
   *  注：sfyy 不是分页，是读未读筛选；totalResult 在 items 内是字符串。 */
  static async getNotices(force: boolean = false): Promise<NoticeItem[]> {
    if (JwApi.USE_MOCK) {
      const list: NoticeItem[] = MockData.notices();
      // 演示数据不写真实缓存（避免污染真实登录后的消息列表）
      return JwApi.delay(list, 400);
    }
    // ★ TTL 短路：CacheTtl 一直把「通知」列在 NORMAL（10 分钟）里，但此前没有任何地方判断它。
    //   后果：启动预热（Splash.prewarm）+ Index 三处 + 前台切回 + 首页 loadData 各拉一次，
    //   同一批消息被 POST 四五遍。切后台再切回来就能再触发一轮，纯属白跑。
    //   `force = true`（下拉刷新 / 点「立即同步」/ 消息中心进入 / 后台保活）绕过。
    //   注意：TTL 只决定「要不要发请求」，不决定「要不要丢缓存」——缓存照常先上屏。
    if (!force && CacheTtl.isFreshNormal(DataStore.KEY_NOTICES)) {
      const fresh: NoticeItem[] = JwApi.loadCachedNotices();
      if (fresh.length > 0) {
        return fresh;
      }
    }
    // 并发单飞：refreshAll 与首页 loadData 常同时请求通知，去重后只发一次网络请求
    if (JwApi.noticesInflight !== null) {
      return JwApi.noticesInflight;
    }
    const task: Promise<NoticeItem[]> = JwApi.getNoticesInner();
    JwApi.noticesInflight = task;
    try {
      return await task;
    } finally {
      JwApi.noticesInflight = null;
    }
  }

  /** 通知真实拉取（内部） */
  private static async getNoticesInner(): Promise<NoticeItem[]> {
    // 真实拉取（POST 表单，sfyy=0 拉全部消息，按创建时间倒序）。
    // 注意：缓存秒开由页面层 loadCachedNotices 负责，这里始终拉最新，避免旧缓存一直显示。
    try {
      const res: HttpResult = await HttpClient.postForm(
        '/jwglxt/xtgl/index_cxDbsy.html?doType=query',
        {
          'sfyy': '0',
          'flag': '',
          '_search': 'false',
          'nd': `${Date.now()}`,
          'queryModel.showCount': '50',
          'queryModel.currentPage': '1',
          'queryModel.sortName': 'cjsj ',
          'queryModel.sortOrder': 'desc',
          'time': '1'
        });
      const root: ESObject = JSON.parse(res.body);
      const items: ESObject[] = (root['items'] as ESObject[]) ?? [];
      const list: NoticeItem[] = [];
      let index: number = 0;
      for (let i = 0; i < items.length; i++) {
        const it: ESObject = items[i];
        const title: string = (it['xxbt'] as string) ?? '';
        const content: string = (it['xxnr'] as string) ?? '';
        if (title.length < 2 && content.length < 2) {
          continue;
        }
        const cjsj: string = (it['cjsj'] as string) ?? '';
        const date: string = cjsj.length >= 19 ? cjsj.substring(0, 19) : cjsj;
        // clzt：0=已处理(已读)、2=未处理(未读)
        const read: boolean = `${it['clzt']}` !== '2';
        index += 1;
        list.push({
          id: `n${index}-${date}`,
          title: title.length > 0 ? title : content,
          // jsmc 是角色名（"学生"），无展示意义；消息来源统一标"教务处"
          source: '教务处',
          date: date,
          tag: T('通知'),
          isTop: false,
          read: read,
          summary: content,
          content: content.length > 0 ? content : title,
          url: ''
        });
      }
      // ★ 空列表不落盘：HTTP 200 + items 为空（换学期、教务侧临时清库）时，
      //   写 "[]" 会把上一次成功拉到的消息整体抹掉；而 Notices 页 loadCachedNotices
      //   命中的正是这份空缓存，用户看到的就是「消息全没了」。宁可保留旧列表。
      if (list.length > 0) {
        DataStore.cacheJSON(DataStore.KEY_NOTICES, JSON.stringify(list));
      }
      LogStore.logNet(T('通知'), '加载', T('成功'),
        { method: 'POST', url: '/jwglxt/xtgl/index_cxDbsy.html', status: `${res.code}`, detail: `${list.length}条` });
      return list;
    } catch (e) {
      LogStore.log('通知', '加载', '失败', LogStore.errorOf(e as Object));
      // 标记：下面回退的是旧列表（或空数组），不是"刚拉到的新数据"
      JwApi.noteCacheFallback('notices');
      // 失败回退上次成功缓存（有缓存返回缓存，无缓存才返回空数组）
      const cached: NoticeItem[] = JwApi.loadCachedNotices();
      if (cached.length > 0) {
        LogStore.log('通知', '加载', '失败回退缓存', `缓存${cached.length}条`);
        return cached;
      }
      return [];
    }
  }


  /** 相对链接转绝对（官网 www.njmu.edu.cn / 教学管理处 jxglc.njmu.edu.cn；已绝对地址原样返回） */
  private static absJwcUrl(href: string, baseHost: string = 'www.njmu.edu.cn'): string {
    if (href.startsWith('http')) {
      return href;
    }
    if (href.startsWith('//')) {
      return 'https:' + href;
    }
    return href.startsWith('/') ? `https://${baseHost}${href}` : `https://${baseHost}/${href}`;
  }

  /** 从校历栏目列表页取最新一条校历文章 URL（返回绝对地址，无则空串）。
   *  2026-10 实测：教学管理处「下载专区」列表 DOM 为 <li class="news n1 clearfix">
   *  <a href='/2026/0407/c20004a299333/page.htm' target='_blank' title='2026-2027学年校历'>（单引号属性）。 */
  private static firstCalendarArticle(html: string): string {
    // 优先匹配 title 含「校历」的文章链接（单引号属性）
    const re1: RegExp = /<a[^>]*href=['"]([^'"]+page\.htm)['"][^>]*title=['"]([^'"]*校历[^'"]*)['"]/gi;
    let m1: ESObject | null = re1.exec(html);
    if (m1 !== null) {
      return JwApi.absJwcUrl(String(m1[1]), 'jxglc.njmu.edu.cn');
    }
    // 兜底：匹配任意 page.htm 链接（旧 DOM / 无 title）
    const re2: RegExp = /<a[^>]+href=['"]([^'"]+page\.htm)['"][^>]*>([\s\S]{0,150}?)<\/a>/gi;
    let m2: ESObject | null = re2.exec(html);
    while (m2 !== null) {
      const title: string = String(m2[2]).replace(/<[^>]+>/g, '').trim();
      if (title.indexOf('校历') >= 0 || title.length > 0) {
        return JwApi.absJwcUrl(String(m2[1]), 'jxglc.njmu.edu.cn');
      }
      m2 = re2.exec(html);
    }
    return '';
  }

  /** 从校历文章页提取附件 URL（校历附件为 xlsx/jpg，返回绝对地址，无则空串） */
  private static async findCalendarPdfUrl(articleUrl: string): Promise<string> {
    try {
      const res: HttpResult = await HttpClient.get(articleUrl);
      // 校历附件优先 xlsx/jpg（教学管理处「下载专区」），兼容 pdf
      const pm: ESObject | null = /href=["']([^"']+\.(?:xlsx|jpg|jpeg|png|pdf)[^"']*)["']/i.exec(res.body);
      if (pm !== null) {
        return JwApi.absJwcUrl(String(pm[1]), 'jxglc.njmu.edu.cn');
      }
    } catch (e) {
      // ignore
    }
    return '';
  }

  /** 内置校历转换结果（预置的"最新校历 PDF 转换数据"，真实模式兜底） */
  static builtinCal(): TeachingCalendar | null {
    try {
      return JSON.parse(MockData.jwcCalendarJson()) as TeachingCalendar;
    } catch (e) {
      return null;
    }
  }

  /** 从缓存原始串中解出 TeachingCalendar（无则 null） */
  private static cachedCal(raw: string): TeachingCalendar | null {
    if (raw.length === 0) {
      return null;
    }
    try {
      const obj: ESObject = JSON.parse(raw);
      const data: string = (obj['data'] as string) ?? '';
      if (data.length > 0) {
        return JSON.parse(data) as TeachingCalendar;
      }
    } catch (e) {
      // ignore
    }
    return null;
  }

  /**
   * 校历（日历）：数据源为南医大教学管理处官网「下载专区」（Const.JXRL_LIST_URL / 20004/list.htm）。
   * 流程：列表 → 最新校历文章 → 文章页附件（xlsx/jpg）→ 转换结果缓存（KEY_JWC_CAL）。
   * 转换完成后的数据直接缓存；重新获取时对比最新文章 URL（来源），无变化直接用缓存，有变化才更新。
   * 说明：客户端受限于 PDF 表头为矢量图无法可靠自动转换，转换结果由预置数据（MockData.jwcCalendarJson，
   * 即沙箱内由最新校历转换生成）提供；真实模式负责抓取来源与变化检测。
   */
  static async getTeachingCalendar(): Promise<TeachingCalendar | null> {
    const cal: TeachingCalendar | null = await JwApi.getTeachingCalendarInner();
    if (cal !== null) {
      // 校历是"第几周"的最准来源：拉到后沉淀进学期基线映射表，缓存被清也不丢
      TermBase.rememberCalendar(cal, JwApi.term.id);
    }
    return cal;
  }

  private static async getTeachingCalendarInner(): Promise<TeachingCalendar | null> {
    if (JwApi.USE_MOCK) {
      return JwApi.builtinCal();
    }
    // 1) 缓存秒开
    const cachedRaw: string = DataStore.loadJSON(DataStore.KEY_JWC_CAL);
    const cached: TeachingCalendar | null = JwApi.cachedCal(cachedRaw);
    // 缓存有效期内直接返回：改前每进一次首页、每开一次校历页都要打一次教学管理处官网列表，
    // 一次冷启动能打出三四次（首页 + 校历页 + 桌面卡片），纯属浪费且容易被限流。
    if (cached !== null && CacheTtl.isFreshHeavy(DataStore.KEY_JWC_CAL)) {
      return cached;
    }
    let cachedSrc: string = '';
    if (cachedRaw.length > 0) {
      try {
        const obj: ESObject = JSON.parse(cachedRaw);
        cachedSrc = (obj['sourceArticleUrl'] as string) ?? '';
      } catch (e) {
        // ignore
      }
    }
    try {
      // 2) 拉列表，取最新校历文章 URL（教学管理处官网，桌面 UA 避免被门户拦截）
      const calHeader: Record<string, string> = {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8'
      };
      const res: HttpResult = await HttpClient.getExtra(Const.JXRL_LIST_URL, calHeader);
      LogStore.logNet(T('校历'), '拉取', T('成功'),
        { method: 'GET', url: Const.JXRL_LIST_URL, status: `${res.code}`, detail: `本地缓存=${cached !== null ? '有' : '无'}` });
      const article: string = JwApi.firstCalendarArticle(res.body);
      if (article.length === 0) {
        LogStore.log('校历', '解析', '无文章', '列表页未匹配到校历文章');
        return cached !== null ? cached : JwApi.builtinCal();
      }
      // 3) 来源无变化 → 直接返回缓存（不更新）
      if (cached !== null && article === cachedSrc) {
        LogStore.log('校历', '更新', '来源未变', article);
        return cached;
      }
      // 4) 来源有变化 → 找 PDF、更新来源标记；转换结果以缓存/预置兜底
      const pdfUrl: string = await JwApi.findCalendarPdfUrl(article);
      const cal: TeachingCalendar | null = cached !== null ? cached : JwApi.builtinCal();
      if (cal !== null) {
        const store: JwcCalCacheStore = {
          'sourceArticleUrl': article,
          'sourcePdfUrl': pdfUrl,
          'data': JSON.stringify(cal)
        };
        DataStore.cacheJSON(DataStore.KEY_JWC_CAL, JSON.stringify(store));
      }
      LogStore.log('校历', '更新', '成功', `新来源 ${article}`);
      return cal;
    } catch (e) {
      LogStore.log('校历', '拉取', '失败', LogStore.errorOf(e as Object));
      // 网络失败也回退内置校历（官方 xlsx 数据已内置），绝不返回 null 导致日历空转
      return cached !== null ? cached : JwApi.builtinCal();
    }
  }

  /**
   * 拉取学生证件照（/jwglxt/xtgl/photo_cxXszp4.html?xh_id=&zplx=rxhzp）。
   * 返回 base64（不含 data: 前缀）；失败/未登录返回空串。
   */
  static async getPhoto(): Promise<string> {
    if (JwApi.USE_MOCK) {
      return '';
    }
    // 优先读缓存
    const cached: string = DataStore.loadJSON(DataStore.KEY_PHOTO);
    if (cached.length > 0) {
      return cached;
    }
    const sid: string = AppState.account.length > 0 ? AppState.account : (AppState.profile?.studentId ?? '');
    if (sid.length === 0) {
      return '';
    }
    try {
      const b64: string = await HttpClient.getImageBase64(`/jwglxt/xtgl/photo_cxXszp4.html?xh_id=${sid}&zplx=rxhzp&_t=${Date.now()}`);
      if (b64.length > 0) {
        DataStore.cacheJSON(DataStore.KEY_PHOTO, b64);
      }
      return b64;
    } catch (e) {
      return '';
    }
  }

  /**
   * 登录成功 / 手动刷新时：把课表、成绩、考试、学业、消息、头像全部重新拉取并写入本地缓存。
   * 界面可先用旧缓存秒开，后台静默刷新覆盖。
   *
   * ★ 单飞锁：并发调用（日志实测 3 秒内被触发 7 次）只执行一次，其余复用同一个 Promise。
   * ★ 广播前置：五接口完成后立即写缓存+广播+成功日志；头像/资料移到广播之后异步执行，
   *   绝不阻塞广播（此前广播排在最后，任一环节卡住/抛异常 → 首页回填永不触发 → 首页空白）。
   */
  static async refreshAll(force: boolean = false): Promise<void> {
    if (JwApi.USE_MOCK) {
      return;
    }
    if (JwApi.refreshInflight !== null) {
      return JwApi.refreshInflight;
    }
    // 节流：2s 内重复触发直接忽略（日志实测曾出现每秒一次连刷 10 次，避免网络风暴与日志刷屏）
    // force = 用户主动要求的刷新（下拉 / 点「立即同步」）→ 不能节流，否则点了没反应
    const now: number = Date.now();
    if (!force && now - JwApi.lastRefreshAt < 2000) {
      return;
    }
    JwApi.lastRefreshAt = now;
    const task: Promise<void> = JwApi.refreshAllInner(force);
    JwApi.refreshInflight = task;
    try {
      await task;
    } finally {
      JwApi.refreshInflight = null;
    }
  }

  /** refreshAll 实际执行体（由 refreshAll 单飞包裹） */
  private static async refreshAllInner(force: boolean): Promise<void> {
    LogStore.log('首页', '刷新', '开始', '并行拉取课表/成绩/考试/学业/通知（失败回退缓存）');
    // 本轮起跑时刻：用来判定"接口内部是否偷偷回退了缓存"。
    // 必须在发出任何请求**之前**取，否则迟到的回退标记会被算到下一轮头上。
    const t0: number = Date.now();
    try {
      const term: TermInfo = JwApi.term;

      // 容错拉取：每个子任务独立 catch，失败回退上次成功缓存，单点失败不拖垮整体。
      // 返回 [数据, 是否来自缓存] 以便汇总刷新状态提示。
      // ★ 并行发起（总耗时≈最慢一个，而非串行累加），加速登录后首页数据就绪。
      const pCourses: Promise<FetchResult<CourseItem[]>> =
        JwApi.fetchWithRetry(T('课表'), () => JwApi.getCoursesSmart(term.id, false), JwApi.loadCachedCourses());
      const pScores: Promise<FetchResult<TermScore[]>> =
        JwApi.fetchWithRetry(T('成绩'), () => JwApi.getTermScores(), JwApi.loadCachedTermScores());
      const pExams: Promise<FetchResult<ExamItem[]>> =
        JwApi.fetchWithRetry(T('考试'), () => JwApi.getExams(term.id), JwApi.loadCachedExams());
      const pAcademic: Promise<FetchResult<AcademicReport>> =
        JwApi.fetchWithRetry(T('学业'), () => JwApi.getAcademic(force), JwApi.loadCachedAcademic());
      const pNotices: Promise<FetchResult<NoticeItem[]>> =
        JwApi.fetchWithRetry(T('通知'), () => JwApi.getNotices(force), JwApi.loadCachedNotices());
      // ★ 学业页另外三块（总成绩 / 等级考试 / 培养方案）此前**完全不在这里**。
      //   后果：登录、启动、手动同步全都"成功"了，学业页的总成绩、累计绩点、绩点走势、
      //   学期档案、培养方案、等级考试却仍是空的 —— 必须等用户第一次点进学业页才去拉。
      //   现在这八项一起拉、一起落盘，任何一次刷新成功后，下次冷启动全部有缓存可显示。
      const pOverall: Promise<FetchResult<OverallGrades | null>> =
        JwApi.fetchWithRetry<OverallGrades | null>(T('总体成绩'),
          () => JwApi.getOverallGrades(force), JwApi.loadCachedOverallGrades());
      const pLevel: Promise<FetchResult<LevelExamSummary | null>> =
        JwApi.fetchWithRetry<LevelExamSummary | null>(T('等级考试'),
          () => JwApi.getLevelExams(force), JwApi.loadCachedLevelExams());
      const pPlan: Promise<FetchResult<PlanProgress | null>> =
        JwApi.fetchWithRetry<PlanProgress | null>(T('培养方案'),
          () => JwApi.getPlanProgress(force), JwApi.loadCachedPlanProgress());

      const coursesRes: FetchResult<CourseItem[]> = await pCourses;
      const scoresRes: FetchResult<TermScore[]> = await pScores;
      const examsRes: FetchResult<ExamItem[]> = await pExams;
      const academicRes: FetchResult<AcademicReport> = await pAcademic;
      const noticesRes: FetchResult<NoticeItem[]> = await pNotices;
      const overallRes: FetchResult<OverallGrades | null> = await pOverall;
      const levelRes: FetchResult<LevelExamSummary | null> = await pLevel;
      const planRes: FetchResult<PlanProgress | null> = await pPlan;

      const courses: CourseItem[] = coursesRes.data;
      const scores: TermScore[] = scoresRes.data;
      const exams: ExamItem[] = examsRes.data;
      const academic: AcademicReport = academicRes.data;
      const notices: NoticeItem[] = noticesRes.data;

      // ★ 这里**不再**二次落盘（改前对 8 个键各 `cacheJSON` 一遍，注释自称"兜底补齐"）。
      //
      //   三个实际后果，每一个都踩过：
      //     ① **时间戳滑坡**：`fromCache` 只反映「会话失效」，接口内部命中 TTL 并返回缓存时
      //        它是 false ⇒ 外层照样重写一遍并把 `cache_time:<key>` 刷成 now。而刷新频率
      //        一定高于 30 分钟的 HEAVY TTL（启动 / 回前台 / 手动同步都触发 refreshAll），
      //        于是学业情况与培养方案**永远不会真正重新拉取**——成绩更新了本机也看不到。
      //     ② **绕过各接口的"空值不落盘"闸门**：`hasData:false` 的等级考试、
      //        `available:false` 的培养方案会被外层原样写盘 + 刷时间戳，正是各接口注释里
      //        反复警告的"一次抖动锁死 30 分钟"。
      //     ③ 上百 KB 的课表被 `JSON.stringify` 两遍（一次落盘一次白算）。
      //
      //   现在 8 个接口内部**各自**落盘且各自带判定（非空 / hasData / available / reportHasData），
      //   外层只负责汇总状态与广播。唯一保留的是 `KEY_EXAMS`：它是历史单键，
      //   既供旧版缓存兼容读取（loadCachedExams 的 fallback），也是 NetState 新鲜度文案的取数源。
      if (JwApi.isFreshResult('exams', examsRes.ok, examsRes.fromCache, t0) && exams.length > 0) {
        DataStore.cacheJSON(DataStore.KEY_EXAMS, JSON.stringify(exams));
      }

      // ★ 广播前置：缓存已写入，立即广播 + 成功日志（首页据此回填），不再被 profile/photo 阻塞
      // 「来自缓存」= 这次没拿到新数据（ok 为 false），或整体会话已失效（fromCache）
      const missed: number =
        (JwApi.isFreshResult('courses', coursesRes.ok, coursesRes.fromCache, t0) ? 0 : 1)
        + (JwApi.isFreshResult('scores', scoresRes.ok, scoresRes.fromCache, t0) ? 0 : 1)
        + (JwApi.isFreshResult('exams', examsRes.ok, examsRes.fromCache, t0) ? 0 : 1)
        + (JwApi.isFreshResult('academic', academicRes.ok, academicRes.fromCache, t0) ? 0 : 1)
        + (JwApi.isFreshResult('notices', noticesRes.ok, noticesRes.fromCache, t0) ? 0 : 1)
        + (JwApi.isFreshResult('overall', overallRes.ok, overallRes.fromCache, t0) ? 0 : 1)
        + (JwApi.isFreshResult('level', levelRes.ok, levelRes.fromCache, t0) ? 0 : 1)
        + (JwApi.isFreshResult('plan', planRes.ok, planRes.fromCache, t0) ? 0 : 1);
      const fromCacheCount: number = missed;
      const status: RefreshStatus = {
        allFresh: fromCacheCount === 0,
        fromCacheCount: fromCacheCount,
        totalCount: 8,
        time: Date.now()
      };
      AppStorage.setOrCreate(JwApi.KEY_REFRESH_STATUS, status);
      // 刷新完成信号（数字时间戳）。
      // `KEY_REFRESH_STATUS` 是个对象，`@StorageProp` 对对象的变更通知不可靠；
      // 常驻页面（学业页挂在 TabContent 里，`aboutToAppear` 只跑一次）需要一个
      // 可靠的小信号来触发「从缓存重新回填」。
      AppStorage.setOrCreate<number>('dataRefreshTick', Date.now());
      // 八接口全部成功拿到真实数据 → 会话有效，清除「登录已过期」标记
      if (fromCacheCount === 0) {
        HttpClient.clearSessionExpired();
        // 全真数据 = 会话确实有效 → 归还自动恢复预算（否则累积用完后彻底失效）
        JwApi.resetRecoverBudget();
      }
      LogStore.log('首页', '刷新', '成功',
        `课表${courses.length}节 成绩${scores.length}学期 考试${exams.length}门 学业GPA=${academic.gpa} 通知${notices.length}条 总成绩${overallRes.ok ? '有' : '缓存'} 等级考${levelRes.ok ? '有' : '缓存'} 培养方案${planRes.ok ? '有' : '缓存'}（${fromCacheCount}/8 项未拿到新数据）`);
      // ★ 只有真拿到过新数据才更新「上次同步时间」。
      //   原来无条件写：8 项全部回退缓存（彻底断网/会话失效）时，MineView 的
      //   lastSyncText() 仍显示「刚刚同步」—— 把一次全败的刷新包装成了成功。
      //   阈值用 totalCount 而不是 0：8 项里 7 项拿到新的，说「同步过」是诚实的。
      if (fromCacheCount < status.totalCount) {
        DataStore.put(DataStore.KEY_CACHE_TIME, `${Date.now()}`);
      }
    } catch (e) {
      // 全局兜底：任何未预期异常也必须广播 + 记录（否则首页回填永不触发，且问题无从排查）
      LogStore.log('首页', '刷新', '异常', LogStore.errorOf(e as Object));
      const status: RefreshStatus = {
        allFresh: false,
        fromCacheCount: 8,
        totalCount: 8,
        time: Date.now()
      };
      AppStorage.setOrCreate(JwApi.KEY_REFRESH_STATUS, status);
      // 失败也要发信号：各页面据此从磁盘缓存回填（失败时缓存没被写坏，回填是安全的）
      AppStorage.setOrCreate<number>('dataRefreshTick', Date.now());
    }
    // 桌面卡片跟随刷新（fire-and-forget；无卡片或卡片服务未就绪时内部直接返回）
    FormRefresh.refreshAll('refreshAll').catch((_: Object) => {
    });
    // 会话过期自动恢复：本轮刷新已检测到会话失效 → 后台静默重登并自动重拉（失败才提示手动重登）
    JwApi.autoRecoverIfNeeded();
    // 头像与资料：广播之后异步执行（fire-and-forget，各带 10s 超时，绝不阻塞/绝不抛出）
    JwApi.refreshProfilePhoto();
  }

  /** 清除可能被「功能浏览模式」演示数据污染的缓存（切回真实登录时调用一次）。
   *  历史版本 mock 分支会把演示课表/考试/通知/学业写入真实缓存键，
   *  导致真实登录后首页出现演示学生数据，这里统一清理。 */
  static clearMockPollutedCache(): void {
    const keys: string[] = [DataStore.KEY_COURSES, DataStore.KEY_EXAMS, DataStore.KEY_NOTICES,
      DataStore.KEY_ACADEMIC, DataStore.KEY_TERM_SCORES, DataStore.KEY_COURSES_FETCH];
    for (let i: number = 0; i < keys.length; i++) {
      DataStore.remove(keys[i]);
    }
    // 内存层必须一起清：loadCachedCourses 命中内存层时会继续返回旧/演示数据
    JwApi.clearMemCaches();
    DataStore.remove(DataStore.KEY_CACHE_TIME);
    DataStore.clearCacheStamps();
    LogStore.log('数据', '缓存', '清理演示数据', `已清 ${keys.length} 项缓存键（含内存层）`);
  }

  /** 学业报告里是否有任何有效内容（本校 gpa / totalRequired 恒为 0，不能只看这两个） */
  private static reportHasData(r: AcademicReport): boolean {
    return r.gpa > 0 || r.totalEarned > 0 || r.totalRequired > 0 || r.categories.length > 0;
  }

  /** 重置刷新节流（网络恢复 / 手动重登 / 会话恢复成功后应立即重拉） */
  static lastRefreshReset(): void {
    JwApi.lastRefreshAt = 0;
  }

  /**
   * 安排一次"稍后重试会话恢复"。
   *
   * 为什么必须有：`autoRecoverIfNeeded` 的三个早退分支（冷却中 / 锁被占 / 正在恢复）
   * 以前都是**静默 return**，而它的唯一调用点是 `refreshAll` 收尾 —— 于是错过这一次，
   * 就再也没有下一次触发点，用户看到的就是"登录已过期，必须手动点重登"。
   *
   * 三个保险：① 只在仍标记为过期时排；② 同一时刻只留一个定时器；
   * ③ 连续自动重试次数封顶（`RECOVER_RETRY_MAX`），锁被长期占用时不无限自旋。
   */
  private static scheduleRecoverRetry(delay: number): void {
    if (!AppState.sessionExpired || JwApi.recoverRetryTimer >= 0 || JwApi.recoverRetryLeft <= 0) {
      return;
    }
    JwApi.recoverRetryLeft -= 1;
    JwApi.recoverRetryTimer = setTimeout(() => {
      JwApi.recoverRetryTimer = -1;
      JwApi.autoRecoverIfNeeded();
    }, delay < 1000 ? 1000 : delay);
  }

  /**
   * 归还自动恢复预算（会话真的恢复了 / 用户手动登录成功时调用）。
   *
   * 语义上"连续失败 2 次"是用来防账号被锁的，一旦有任一成功路径，计数必须归零 ——
   * 否则一整天里累积两次偶发失败后，后面再掉线就彻底不自动登了（改前的原始 bug）。
   * 顺带把自动重试额度也补满：新的一轮掉线理应重新享有自愈机会。
   */
  static resetRecoverBudget(): void {
    JwApi.recoverCount = 0;
    JwApi.recoverAt = 0;
    JwApi.recoverRetryLeft = JwApi.RECOVER_RETRY_MAX;
  }

  /**
   * 上一次「用户手动完成登录」的时间戳。
   *
   * 存在的唯一理由：冷启动的 `SessionWarmup` 是 fire-and-forget（Splash / Index 都不 await），
   * 它可能在用户手动登录**之后**才回来并失败 → 无条件把 `sessionExpired` 置起来 →
   * 横幅在刚登进去的页面上又亮一遍。有了这个时间戳，预热失败分支可以判断
   * 「刚刚手动登录过，这次失败是过期的」并直接放弃。
   */
  private static manualLoginAt: number = 0;
  /** 「刚刚手动登录过」的判定窗口：足够覆盖预热最长链路（10~13s），又不会掩盖真实掉线 */
  private static readonly MANUAL_LOGIN_HOLD_MS: number = 60 * 1000;
  /** 自动恢复整体上限：链路挂住时必须能主动放弃，否则 recovering 永真、恢复永久停摆 */
  private static readonly RECOVER_TIMEOUT_MS: number = 45000;

  /** 标记一次手动登录成功（由 LoginView 的统一出口调用） */
  static markManualLogin(): void {
    JwApi.manualLoginAt = Date.now();
  }

  /** 是否刚刚手动登录过（窗口内） */
  static isRecentManualLogin(): boolean {
    return JwApi.manualLoginAt > 0
      && Date.now() - JwApi.manualLoginAt < JwApi.MANUAL_LOGIN_HOLD_MS;
  }

  /** 单飞锁：并发 refreshAll 去重 */
  private static refreshInflight: Promise<void> | null = null;
  /** 上次 refreshAll 触发时间（节流：2s 内重复触发忽略） */
  private static lastRefreshAt: number = 0;
  /** 会话自动恢复：进行中标记 + 连续失败次数（上限 RECOVER_MAX）+ 上次尝试时间（冷却判定） */
  private static recovering: boolean = false;
  private static recoverCount: number = 0;
  private static recoverAt: number = 0;
  /** 连续失败上限（达到后进入冷却，冷却结束重新计数） */
  private static readonly RECOVER_MAX: number = 2;
  /** 冷却时长：10 分钟后再给 2 次机会 */
  private static readonly RECOVER_COOLDOWN_MS: number = 10 * 60 * 1000;
  /** 「恢复被别的登录链路占用」时的重试间隔（冷启动预热通常 1~3s 就放锁） */
  private static readonly RECOVER_RETRY_MS: number = 5000;
  /** 一段掉线里最多连续安排几次自动重试（防止锁被长期占用时无限自旋） */
  private static readonly RECOVER_RETRY_MAX: number = 6;
  /** 待触发的自动重试定时器句柄（-1 = 没有） */
  private static recoverRetryTimer: number = -1;
  /** 本轮还剩几次自动重试额度 */
  private static recoverRetryLeft: number = 6;

  /** 单飞锁：通知并发请求去重（refreshAll 与首页同时拉取时只发一次） */
  private static noticesInflight: Promise<NoticeItem[]> | null = null;
  /** 课表缓存内存层（避免每次回填都读文件 + JSON.parse 116 条） */
  private static coursesMem: CourseItem[] | null = null;
  private static coursesMemStamp: string = '';
  /** 考试缓存内存层（按学期，键为 termId） */
  private static examsMem: Map<string, ExamItem[]> = new Map<string, ExamItem[]>();
  /**
   * 学业 / 成绩 / 总成绩 / 等级考试的内存层（与 `coursesMem` 同一套 stamp 比对）。
   *
   * 学业页一进去要回填六份缓存，其中 `KEY_OVERALL_GRADES` 装的是最多 12 个学期的
   * 全部课程（几百 KB），`KEY_ACADEMIC` 也不小。每次都 `JSON.parse` 这几份，
   * 首帧就白白多花几十到上百毫秒 —— 而这正是「进学业页先白屏一下」的另一半原因
   * （另一半是骨架屏，见 `AcademicPage.load`）。
   */
  private static academicMem: AcademicReport | null = null;
  private static academicMemStamp: string = '';
  private static termScoresMem: TermScore[] | null = null;
  private static termScoresMemStamp: string = '';
  private static overallMem: OverallGrades | null = null;
  private static overallMemStamp: string = '';
  private static levelExamsMem: LevelExamSummary | null = null;
  private static levelExamsMemStamp: string = '';
  /** 培养方案内存层（这块 JSON 有几十 KB，进页面每次都 parse 一下并不便宜） */
  private static planProgressMem: PlanProgress | null = null;
  private static planProgressMemStamp: string = '';
  /** 考试请求单飞（按学期）：refreshAll 与考试页并发时只发一次网络请求 */
  private static examsInflight: Map<string, Promise<ExamItem[]>> = new Map<string, Promise<ExamItem[]>>();

  /**
   * 清空全部「纯缓存型」内存层。
   *
   * ⚠ 登出 / 切换账号 / 清缓存时必须调用。改前只清了课表与考试，学业与成绩的内存层
   *   会继续把上一个账号的数据喂给新账号 —— 这是「换人登录后还看到别人的绩点」
   *   这类串号问题的标准成因。
   * ⚠ 清内存层必须**连同 stamp 一起清**：`clearCacheStamps()` 之后 stamp 变空串，
   *   若 memStamp 还留着旧值就会不匹配而重解析（正确），但若两者都为空则会被误判
   *   为命中 —— 反正一起清最省心。
   */
  private static clearMemCaches(): void {
    JwApi.coursesMem = null;
    JwApi.coursesMemStamp = '';
    JwApi.examsMem.clear();
    JwApi.examsMemStamp = '';
    JwApi.academicMem = null;
    JwApi.academicMemStamp = '';
    JwApi.termScoresMem = null;
    JwApi.termScoresMemStamp = '';
    JwApi.overallMem = null;
    JwApi.overallMemStamp = '';
    JwApi.levelExamsMem = null;
    JwApi.levelExamsMemStamp = '';
    JwApi.planProgressMem = null;
    JwApi.planProgressMemStamp = '';
  }
  /** 课表单飞（按 termId+force）：冷启动时 Index/HomeView/ScheduleView 并发打同一接口 */
  private static coursesInflight: Map<string, Promise<CourseItem[]>> = new Map<string, Promise<CourseItem[]>>();
  /** 成绩单飞（按 termId） */
  private static scoresInflight: Map<string, Promise<TermScore[]>> = new Map<string, Promise<TermScore[]>>();
  private static examsMemStamp: string = '';

  /** 带超时的 Promise 竞速（超时返回 fallback，防单个请求挂起拖死链路） */
  private static withTimeout<T>(p: Promise<T>, ms: number, fallback: T): Promise<T> {
    return new Promise<T>((resolve: (v: T) => void) => {
      let done: boolean = false;
      const timer: number = setTimeout(() => {
        if (!done) {
          done = true;
          resolve(fallback);
        }
      }, ms);
      p.then((v: T) => {
        if (!done) {
          done = true;
          clearTimeout(timer);
          resolve(v);
        }
      }).catch((_e: Object) => {
        if (!done) {
          done = true;
          clearTimeout(timer);
          resolve(fallback);
        }
      });
    });
  }

  /** 异步刷新个人资料与头像（10s 超时保护，失败静默） */
  private static async refreshProfilePhoto(): Promise<void> {
    const emptyProfile: UserProfile = {
      studentId: '', name: '', college: '', major: '', className: '', grade: '', counselor: '', eduSystem: '', status: ''
    };
    try {
      const task: Promise<UserProfile> = JwApi.getProfile().catch((_e: Object): UserProfile => emptyProfile);
      const profile: UserProfile = await JwApi.withTimeout<UserProfile>(task, 10000, emptyProfile);
      if (profile.name.length > 0) {
        AppState.profile = profile;
        DataStore.cacheProfile(profile);
      }
    } catch (e) {
      // ignore
    }
    try {
      const p: string = await JwApi.withTimeout<string>(JwApi.getPhoto(), 10000, '');
      if (p.length > 0) {
        DataStore.cacheJSON(DataStore.KEY_PHOTO, p);
      }
    } catch (e) {
      // ignore
    }
  }

  /**
   * 「本轮请求内部静默回退了缓存」的标记（key = 接口名，value = 时间戳）。
   *
   * ── 为什么非要有这个 ──────────────────────────────────────────────────
   *  `getAcademic` / `getCoursesSmart` / `getExams` / `getNotices` 失败时会**吞掉异常**
   *  返回上次的缓存（这是对的：不能让界面上已有的数据凭空消失）。于是 `fetchWithRetry`
   *  看到的是一次成功调用（`ok = true`），`refreshAll` 就放心地把这份**旧数据**重新写盘
   *  并刷新时间戳 —— 时间戳一刷新，TTL 判定"刚拉过、还新鲜"，接下来 30 分钟不再重试。
   *  用户看到的现象：教务服务器抽风一次，学业页/课表就卡在旧数据半小时，回网也不自愈。
   *  （只有"整网断开又恢复"能被 `netAvailable` 监听救回来，单接口失败救不回来。）
   *
   * 用法：接口 catch 回退缓存时 `noteCacheFallback('courses')`；`refreshAll` 记下起跑时刻，
   * 落盘与"几项来自缓存"的统计都用 `hadCacheFallback(key, t0)` 一起判定。
   */
  private static cacheFallbacks: Map<string, number> = new Map<string, number>();

  /** 标记某接口本轮内部回退了缓存 */
  static noteCacheFallback(key: string): void {
    JwApi.cacheFallbacks.set(key, Date.now());
  }

  /** `since` 之后该接口是否发生过缓存回退 */
  private static hadCacheFallback(key: string, since: number): boolean {
    const t: number = JwApi.cacheFallbacks.get(key) ?? 0;
    return t >= since;
  }

  /**
   * 这次是否真的拿到了新数据 = 请求没抛异常（ok）且不是会话失效回退（!fromCache）
   * 且接口内部没有静默回退缓存（!hadCacheFallback）。
   * 三个条件缺一，写盘就等于把旧值包装成"最新缓存"。
   */
  private static isFreshResult(key: string, ok: boolean, fromCache: boolean, since: number): boolean {
    return ok && !fromCache && !JwApi.hadCacheFallback(key, since);
  }

  /**
   * 容错拉取：优先走 fetcher 拿最新数据，失败**补拉一次**，仍失败才回退 fallback（上次成功缓存）。
   *
   * 两个字段的分工（改前只有一个 `fromCache`，是缓存被写坏的根因）：
   *   · `fromCache` —— 给 UI 的「本轮有几项来自缓存」提示；
   *   · `ok` —— **落盘许可**。只有 ok 才允许 `cacheJSON`。
   *
   * 为什么必须分开：失败回退的 fallback 可能是一份旧数据，也可能是一个空数组。
   * 改前两者都被无条件 `cacheJSON` 写盘并刷新时间戳 → TTL 判定"刚拉过还新鲜" →
   * 接下来 30 分钟不再重试。旧数据被锁死、空数据被当成"有效缓存"（页面于是既不显示
   * 骨架屏也不显示空态提示，只有一堆 0）。
   *
   * 补拉一次的理由：教务接口的失败大多是瞬时抖动（连接被复用回收、网关 502 一闪），
   * 隔 220ms 再打一次的成功率很高，比让用户等下个刷新周期划算。
   */
  static async fetchWithRetry<T>(label: string, fetcher: () => Promise<T>,
    fallback: T): Promise<FetchResult<T>> {
    try {
      const data: T = await fetcher();
      // 会话失效时各接口会内部回退缓存并"正常返回"，这里按全局过期标记判定数据实为缓存，
      // 使刷新状态提示（N 项来自缓存）准确
      return { data: data, fromCache: AppState.sessionExpired, ok: true };
    } catch (e) {
      LogStore.log('刷新', label, '失败，220ms 后补拉', LogStore.errorOf(e as Object));
      // 会话失效也会走到这里：`autoRecoverIfNeeded` 内部只认 `sessionExpired`，
      // 没置位时是一句 no-op。以前只有 `refreshAll` 收尾会踢它，
      // 于是"直接拉课表/成绩的页面撞上掉线"要等到下一次整轮刷新才可能自愈。
      JwApi.autoRecoverIfNeeded();
    }
    try {
      await JwApi.delay<number>(0, 220);
      const data: T = await fetcher();
      return { data: data, fromCache: AppState.sessionExpired, ok: true };
    } catch (e2) {
      LogStore.log('刷新', label, '补拉仍失败，回退缓存', LogStore.errorOf(e2 as Object));
      return { data: fallback, fromCache: true, ok: false };
    }
  }

  /** 读取缓存中的课程表（功能浏览模式不读真实缓存，避免泄露真实用户数据；无缓存返回空数组） */
  /**
   * 读取缓存中的课程表（功能浏览模式不读真实缓存，避免泄露真实用户数据）。
   *
   * @param termId 目标学期。省略或等于当前学期 → 读全局键 KEY_COURSES（带内存缓存）；
   *               其他学期 → 读该学期专属键 cache_courses_<termId>，读不到返回空数组。
   *               历史学期**绝不回落到全局键**，否则会把本学期课表显示成上学期。
   */
  static loadCachedCourses(termId?: string): CourseItem[] {
    if (JwApi.USE_MOCK) {
      // 浏览模式必须返回演示课表：本方法既是首屏秒开的数据源，也是刷新失败时的兜底。
      // 早先这里直接 `return []`，导致「进课表页先空白、再等 500ms 才出内容」，
      // 以及网络异常时整页空白（演示场景里看起来就是功能坏了）。
      // 不落盘、不读真实缓存，所以不存在覆盖真实用户数据的问题。
      return MockData.courses();
    }
    const want: string = (termId === undefined || termId.length === 0) ? JwApi.term.id : termId;
    if (want !== JwApi.term.id) {
      const rawHist: string = DataStore.loadJSON(JwApi.termCoursesKey(want));
      if (rawHist.length === 0) {
        return [];
      }
      try {
        const hist: CourseItem[] = JSON.parse(rawHist) as CourseItem[];
        // 旧版本缓存里已经存着拆分出来的重复条目：读的时候补一次合并，
        // 否则升级后不点刷新就一直是「同一时间两门一样的课」
        return CourseOverlay.apply(JwApi.dedupeCourses(hist), want);
      } catch (e) {
        return [];
      }
    }
    // 内存层：首页刷新广播会多次回填（课表/今日课/下一节），每次都读大值文件 + 解析 116 条开销明显。
    // 用**该键自己的**写入时间戳做失效判断：以前读全局 KEY_CACHE_TIME，导致「写成绩/通知」
    // 也会让课表内存层失效并重新 parse —— 分键后互不干扰。
    const stamp: string = DataStore.cacheStamp(DataStore.KEY_COURSES);
    if (JwApi.coursesMem !== null && stamp === JwApi.coursesMemStamp) {
      return CourseOverlay.apply(JwApi.coursesMem, want);
    }
    const raw: string = DataStore.loadJSON(DataStore.KEY_COURSES);
    if (raw.length === 0) {
      JwApi.coursesMem = [];
      JwApi.coursesMemStamp = stamp;
      return JwApi.coursesMem;
    }
    let parsed: CourseItem[] = [];
    try {
      parsed = JSON.parse(raw) as CourseItem[];
    } catch (e) {
      parsed = [];
    }
    // 磁盘里可能是旧版本写入的、含重复条目的课表：进内存前合并一次，
    // 下游（课表网格 / 今日课表 / 下一节 / 卡片）拿到的就都是干净的
    JwApi.coursesMem = JwApi.dedupeCourses(parsed);
    JwApi.coursesMemStamp = stamp;
    // 内存里存 raw，对外返回应用过覆盖层的版本
    return CourseOverlay.apply(JwApi.coursesMem, want);
  }

  // ───────── 磁盘反序列化的数值归一化 ─────────
  //
  // 为什么必须有：`JSON.parse(raw) as TermScore[]` 的 `as` 只是**编译期断言**，
  // 运行期字段可能是字符串（旧版缓存 / 手工编辑过的备份 / importAll 原样写入）、
  // 也可能是 undefined（半截文件）。而这些值最终会走到 `build()` 里的
  // `.toFixed()`，字符串一调就抛 TypeError ⇒ 整页白屏（不是布局错，是渲染中断）。
  // 同类坑本仓库已踩过两次（CET4 字段、GPA），见 view/AcademicPage.ets:1281 的注释。

  /** 任意值 → number，非数字回落 fallback（声明为 number 是给编译器看的，运行期仍防御） */
  private static numOf(v: number, fallback: number = 0): number {
    const n: number = Number(v);
    return Number.isNaN(n) ? fallback : n;
  }

  /** 归一化学期成绩的数值字段（磁盘反序列化后立即调用） */
  private static normalizeTermScores(list: TermScore[]): TermScore[] {
    for (const t of list) {
      t.gpa = JwApi.numOf(t.gpa);
      t.avgScore = JwApi.numOf(t.avgScore);
      t.totalCredit = JwApi.numOf(t.totalCredit);
      t.earnedCredit = JwApi.numOf(t.earnedCredit);
      t.rank = JwApi.numOf(t.rank);
      t.classSize = JwApi.numOf(t.classSize);
      if (t.items === undefined || t.items === null) {
        t.items = [];
      }
      for (const it of t.items) {
        it.credit = JwApi.numOf(it.credit);
        it.score = JwApi.numOf(it.score, -1);
        it.gradePoint = JwApi.numOf(it.gradePoint);
        // scoreText 缺失时补一份，别让下游 `.length` / `.replace` 撞 undefined
        if (typeof it.scoreText !== 'string') {
          it.scoreText = it.score > 0 ? `${it.score}` : '';
        }
      }
    }
    return list;
  }

  /** 归一化学业情况的数值字段（磁盘反序列化后立即调用） */
  private static normalizeAcademic(r: AcademicReport): AcademicReport {
    r.gpa = JwApi.numOf(r.gpa);
    r.totalRequired = JwApi.numOf(r.totalRequired);
    r.totalEarned = JwApi.numOf(r.totalEarned);
    r.rank = JwApi.numOf(r.rank);
    r.classSize = JwApi.numOf(r.classSize);
    r.failedCount = JwApi.numOf(r.failedCount);
    r.unearnedCount = JwApi.numOf(r.unearnedCount);
    r.studyingCount = JwApi.numOf(r.studyingCount);
    r.outsideCount = JwApi.numOf(r.outsideCount);
    if (r.categories === undefined || r.categories === null) {
      r.categories = [];
    }
    for (const c of r.categories) {
      c.required = JwApi.numOf(c.required);
      c.earned = JwApi.numOf(c.earned);
    }
    return r;
  }

  /**
   * 读取缓存中的学期成绩（浏览模式返回演示成绩，理由同 loadCachedCourses）。
   *
   * @param termId 目标学期。省略或等于当前学期 → 读全局键（带内存缓存）；
   *               历史学期 → 读 `cache_term_scores_<termId>`，**不进内存缓存**
   *               （内存里那一份属于当前学期，混进来会让总评/GPA 分布串学期）。
   */
  static loadCachedTermScores(termId?: string): TermScore[] {
    if (JwApi.USE_MOCK) {
      return MockData.termScores(MockData.terms(JwApi.term));
    }
    const tid: string = termId ?? JwApi.term.id;
    if (tid !== JwApi.term.id) {
      const rawHist: string = DataStore.loadJSON(JwApi.termScoresKey(tid));
      if (rawHist.length === 0) {
        return [];
      }
      try {
        return JwApi.normalizeTermScores(JSON.parse(rawHist) as TermScore[]);
      } catch (e) {
        return [];
      }
    }
    const stamp: string = DataStore.cacheStamp(DataStore.KEY_TERM_SCORES);
    if (JwApi.termScoresMem !== null && stamp === JwApi.termScoresMemStamp) {
      return JwApi.termScoresMem;
    }
    const raw: string = DataStore.loadJSON(DataStore.KEY_TERM_SCORES);
    if (raw.length === 0) {
      JwApi.termScoresMem = [];
      JwApi.termScoresMemStamp = stamp;
      return [];
    }
    try {
      const v: TermScore[] = JwApi.normalizeTermScores(JSON.parse(raw) as TermScore[]);
      JwApi.termScoresMem = v;
      JwApi.termScoresMemStamp = stamp;
      return v;
    } catch (e) {
      return [];
    }
  }

  /** 读取缓存中的考试安排（浏览模式返回演示考试，理由同 loadCachedCourses） */
  static loadCachedExams(termId?: string): ExamItem[] {
    if (JwApi.USE_MOCK) {
      return MockData.exams();
    }
    const tid: string = termId ?? '';
    // 覆盖层的学期归属：调用方不给学期时（首页/桌面卡片）按当前学期算，
    // 否则用户自建的考试在首页「近期考试」里会凭空消失
    const ovTerm: string = tid.length > 0 ? tid : ExamOverlay.activeTermId();
    // 内存层：缓存时间戳未变时直接返回，避免切学期/回填时反复读大值文件（分键戳，见 loadCachedCourses）
    const stamp: string = tid.length > 0 ? DataStore.cacheStamp(JwApi.examCacheKey(tid)) : '';
    if (tid.length > 0 && JwApi.examsMem.has(tid) && stamp === JwApi.examsMemStamp) {
      return ExamOverlay.apply(ovTerm, JwApi.examsMem.get(tid) as ExamItem[]);
    }
    let raw: string = tid.length > 0 ? DataStore.loadJSON(JwApi.examCacheKey(tid)) : '';
    // 兼容旧版本单键缓存：仅当前学期可信（旧键会被不同学期互相覆盖）
    if (raw.length === 0 && (tid.length === 0 || tid === JwApi.term.id)) {
      raw = DataStore.loadJSON(DataStore.KEY_EXAMS);
    }
    if (raw.length === 0) {
      // 教务一条都没拉到（未登录 / 接口空）：用户自己补录的考试照样要显示，
      // 否则「加了一场考试，退出重进就没了」
      return ExamOverlay.apply(ovTerm, []);
    }
    try {
      const list: ExamItem[] = JSON.parse(raw) as ExamItem[];
      if (tid.length > 0) {
        JwApi.examsMem.clear();
        JwApi.examsMem.set(tid, list);
        JwApi.examsMemStamp = stamp;
      }
      return ExamOverlay.apply(ovTerm, list);
    } catch (e) {
      return [];
    }
  }

  /** 读取缓存中的学业情况（浏览模式返回演示报告，理由同 loadCachedCourses） */
  static loadCachedAcademic(): AcademicReport {
    if (JwApi.USE_MOCK) {
      return MockData.academic(JwApi.term);
    }
    const stamp: string = DataStore.cacheStamp(DataStore.KEY_ACADEMIC);
    if (JwApi.academicMem !== null && stamp === JwApi.academicMemStamp) {
      return JwApi.academicMem;
    }
    const raw: string = DataStore.loadJSON(DataStore.KEY_ACADEMIC);
    if (raw.length === 0) {
      JwApi.academicMem = EMPTY_REPORT;
      JwApi.academicMemStamp = stamp;
      return EMPTY_REPORT;
    }
    try {
      const r: AcademicReport = JwApi.normalizeAcademic(JSON.parse(raw) as AcademicReport);
      JwApi.academicMem = r;
      JwApi.academicMemStamp = stamp;
      return r;
    } catch (e) {
      return EMPTY_REPORT;
    }
  }

  /** 读取缓存中的消息列表（浏览模式返回演示通知，理由同 loadCachedCourses） */
  static loadCachedNotices(): NoticeItem[] {
    if (JwApi.USE_MOCK) {
      return MockData.notices();
    }
    const raw: string = DataStore.loadJSON(DataStore.KEY_NOTICES);
    if (raw.length === 0) {
      return [];
    }
    try {
      return JSON.parse(raw) as NoticeItem[];
    } catch (e) {
      return [];
    }
  }

  /** 读取缓存中的学生照片 base64（功能浏览模式不读真实缓存，无则空串） */
  static loadCachedPhoto(): string {
    if (JwApi.USE_MOCK) {
      return '';
    }
    return DataStore.loadJSON(DataStore.KEY_PHOTO);
  }

  /** 上次刷新时间（时间戳），0 表示从未刷新 */
  static lastRefreshTime(): number {
    const raw: string = DataStore.get(DataStore.KEY_CACHE_TIME);
    const n: number = Number(raw);
    return isNaN(n) ? 0 : n;
  }

  /**
   * 学业情况（真实接口：GET /jwglxt/xsxy/xsxyqk_cxXsxyqkIndex.html?gnmkdm=N105515
   *  -> HTML 内嵌纯文本，去 script/标签后正则解析）。不要 POST（POST 会 500/911）。
   */
  static async getAcademic(force: boolean = false): Promise<AcademicReport> {
    if (JwApi.USE_MOCK) {
      const report: AcademicReport = MockData.academic(JwApi.term);
      // 演示数据不写真实缓存（避免污染真实登录后的学业数据）
      return JwApi.delay(report, 550);
    }
    // 1) 缓存存在且仍在有效期内（30 分钟）才直接返回。
    //    改前是「缓存非空即 return」，导致学业 Gpa/学分/未通过门数**永远停在第一次拉取的版本**，
    //    教务那边出了新成绩本机也看不到，只能清缓存或重装。
    const cached: string = DataStore.loadJSON(DataStore.KEY_ACADEMIC);
    if (cached.length > 0 && !force && CacheTtl.isFreshHeavy(DataStore.KEY_ACADEMIC)) {
      try {
        const r: AcademicReport = JSON.parse(cached) as AcademicReport;
        LogStore.log('学业', '读取', '缓存命中', `GPA=${r.gpa} 分类${r.categories.length}门`);
        return r;
      } catch (e) {
        // 缓存坏了就走网络
      }
    }
    // 2) 真实拉取 + 解析
    try {
      const res: HttpResult = await HttpClient.get(
        '/jwglxt/xsxy/xsxyqk_cxXsxyqkIndex.html?gnmkdm=N105515&layout=default');
      const report: AcademicReport = JwApi.parseAcademicText(res.body);
      // 解析出空报告不落盘：本校未部署 xsxyqk 时正文可能整块缺失，
      // 空报告写盘会盖掉已有的 GPA / 学分，页面显示一页 0 且 30 分钟内不重试
      if (JwApi.reportHasData(report)) {
        DataStore.cacheJSON(DataStore.KEY_ACADEMIC, JSON.stringify(report));
      }
      LogStore.logNet(T('学业'), '加载', T('成功'),
        { method: 'GET', url: '/jwglxt/xsxy/xsxyqk_cxXsxyqkIndex.html', status: `${res.code}`,
          detail: `GPA=${report.gpa} 分类${report.categories.length}门 警告${report.warnings.length}条` });
      return report;
    } catch (e) {
      LogStore.log('学业', '加载', '失败', LogStore.errorOf(e as Object));
      // 标记：下面要回退的是旧报告，不是"刚拉到的新数据"
      JwApi.noteCacheFallback('academic');
      // 失败回退缓存（改前直接 return EMPTY_REPORT，把手上完好的学业数据一起丢掉，
      // 表现为「网络抖一下，学业页 GPA 变成 0」）
      if (cached.length > 0) {
        try {
          return JSON.parse(cached) as AcademicReport;
        } catch (e2) {
          // ignore
        }
      }
      return EMPTY_REPORT;
    }
  }

  /**
   * 培养方案完成情况（教学执行计划 N153540 计算）。
   * 南医大无「培养方案完成情况」页面、xsxyqk 学业情况模块也未部署（404），
   * 故「计划总门数/已通过/在读/未修/计划外/应修学分」全部由
   * 67 门课程池 ∩ 成绩(课程名) ∩ 本学期课表(课程名) 自己算。
   *
   * 数据链（2026-10 抓包实测）：
   *  ① POST jxzxjhck_cxJxzxjhckIndex.html?doType=query&gnmkdm=N153540
   *     body: jg_id/njdm_id/zyh_id → jxzxjhxx_id（计划主记录）
   *  ② POST jxzxjhkcxx_cxJxzxjhkcxxIndex.html?doType=query&gnmkdm=N153540
   *     body: jxzxjhxx_id + showCount=500 → 67 门课程池（kcmc/xf/xfyqjdmc/kcxzmc）
   *  ③ GET  jxzxjhck_cxJxzxjhxdyqIndex.html?jxzxjhxx_id=... → 类别应修学分（jdkcxf）
   */
  static async getPlanProgress(force: boolean = false): Promise<PlanProgress> {
    const empty: PlanProgress = JwApi.emptyPlanProgress();
    if (JwApi.USE_MOCK) {
      return JwApi.delay(MockData.planProgress(JwApi.term), 300);
    }
    // 1) 读缓存的条件：仅在有效期内（30 分钟）且缓存里确实有可用方案。
    //
    //    ⚠ 这里曾经还有一个「缓存不比成绩缓存旧」的条件（`ageOf(PLAN) <= ageOf(TERM_SCORES)`）。
    //      它恒为假：`KEY_TERM_SCORES` 会在每次启动 / 回前台 / 登录后被 refreshAll 重写，
    //      时间戳永远比培养方案新 —— 于是缓存永不命中，每次进学业页都整条重算，
    //      顺带把 `getOverallGrades()` 再拉一次。成绩变化带来的口径更新由页面在
    //      成绩刚刷新时传 `force` 承担，比这里猜时间戳可靠。
    const cached: string = DataStore.loadJSON(DataStore.KEY_PLAN_PROGRESS);
    if (cached.length > 0 && !force
      && CacheTtl.isFreshHeavy(DataStore.KEY_PLAN_PROGRESS)) {
      try {
        const r: PlanProgress = JSON.parse(cached) as PlanProgress;
        if (r.available) {
          LogStore.log('学业', '培养方案', '缓存命中', `计划${r.totalRequired}门 已过${r.totalEarned} 在读${r.studyingCount} 未修${r.unearnedCount}`);
          return r;
        }
      } catch (e) {
        // ignore
      }
    }
    try {
      // ②-前置：拿 jxzxjhxx_id（计划主记录）
      const planId: string = await JwApi.fetchPlanId();
      if (planId.length === 0) {
        LogStore.log('学业', '培养方案', '无计划', 'jxzxjhxx_id 取不到，回退缓存');
        // 取不到 id 可能是「确实没下发」，也可能是一次抖动 —— 有缓存就先用，
        // 直接返回 available:false 会把在读/未修门数一起打成 0。
        return JwApi.loadCachedPlanProgress() ?? empty;
      }
      // ②：拿 67 门课程池
      const pool: PlanCourse[] = await JwApi.fetchPlanPoolCourses(planId);
      if (pool.length === 0) {
        LogStore.log('学业', '培养方案', '无课程池', '课程池为空，回退缓存');
        return JwApi.loadCachedPlanProgress() ?? empty;
      }
      // ③：拿类别应修学分
      const cats: CreditCategory[] = await JwApi.fetchPlanCategories(planId);

      // ④：成绩（课程名集合，判定通过）+ 本学期课表（课程名集合）
      const passedNames: Set<string> = new Set();
      const failedNames: Set<string> = new Set();
      const scoreNames: Set<string> = new Set();
      const overall: OverallGrades = await JwApi.getOverallGrades();
      for (const s of overall.courses) {
        const nm: string = s.courseName.trim();
        if (nm.length === 0 || scoreNames.has(nm)) {
          continue;
        }
        scoreNames.add(nm);
        if (JwApi.isPassedScore(s)) {
          passedNames.add(nm);
        } else {
          failedNames.add(nm);
        }
      }
      const studyingNames: Set<string> = new Set();
      const curCourses: CourseItem[] = await JwApi.getCoursesSmart(JwApi.term.id, false);
      for (const c of curCourses) {
        if (c.name.trim().length > 0) {
          studyingNames.add(c.name.trim());
        }
      }

      // 手动已修白名单（用户自定义，课程名集合）：白名单课程视为"已通过"，优先于其它判定
      const whitelist: Set<string> = new Set();
      const wlList: string[] = DataStore.planPassWhitelist();
      for (const w of wlList) {
        if (w.length > 0) {
          whitelist.add(w);
        }
      }

      // ⑤：计算交集（课程名 trim 后匹配）
      let earned: number = 0;
      let failedInPlan: number = 0;
      let studying: number = 0;
      const unearnedList: string[] = [];
      const studyingList: string[] = [];
      for (const pc of pool) {
        const nm: string = pc.name;
        if (whitelist.has(nm)) {
          earned++; // 手动标记已修，计入已通过
        } else if (passedNames.has(nm)) {
          earned++;
        } else if (failedNames.has(nm)) {
          failedInPlan++;
        } else if (studyingNames.has(nm)) {
          studying++;
          studyingList.push(nm);
        } else {
          unearnedList.push(nm);
        }
      }
      const total: number = pool.length;
      const outside: number = JwApi.countOutside(scoreNames, pool);

      // ⑥：学分类别（已修学分按课程名匹配累加）
      const catMap: Map<string, CreditCategory> = new Map();
      for (const pc of pool) {
        const catName: string = pc.category.length > 0 ? pc.category : '其他';
        let cat: CreditCategory | undefined = catMap.get(catName);
        if (cat === undefined) {
          cat = { name: catName, required: 0, earned: 0 };
          catMap.set(catName, cat);
        }
        cat.required += pc.credit;
        if (whitelist.has(pc.name) || passedNames.has(pc.name)) {
          cat.earned += pc.credit;
        }
      }
      // 类别应修学分用 jdkcxf 覆盖（更准：核心80/非核心117/毕业考试2）
      for (const c of cats) {
        const cat: CreditCategory | undefined = catMap.get(c.name);
        if (cat !== undefined) {
          cat.required = c.required;
        }
      }
      const catList: CreditCategory[] = [];
      catMap.forEach((v: CreditCategory) => {
        catList.push(v);
      });

      const result: PlanProgress = {
        available: true,
        totalRequired: total,
        totalEarned: earned,
        studyingCount: studying,
        unearnedCount: unearnedList.length,
        outsideCount: outside,
        failedCount: failedInPlan,
        categories: catList,
        unearnedNames: unearnedList,
        studyingNames: studyingList
      };
      DataStore.cacheJSON(DataStore.KEY_PLAN_PROGRESS, JSON.stringify(result));
      LogStore.log('学业', '培养方案', '计算完成',
        `计划${total}门 已过${earned} 在读${studying} 未修${unearnedList.length} 计划外${outside}`);
      return result;
    } catch (e) {
      LogStore.log('学业', '培养方案', '失败', LogStore.errorOf(e as Object));
      // 失败回退缓存（改前直接返回空，网络抖一下「未修门数」就全变成 0）
      if (cached.length > 0) {
        try {
          const old: PlanProgress = JSON.parse(cached) as PlanProgress;
          if (old.available) {
            // ★ 同 scores：回退缓存必须标记，否则刷新状态把旧数据统计成「最新」
            JwApi.noteCacheFallback('plan');
            return old;
          }
        } catch (e2) {
          // ignore
        }
      }
      // 既没有可用缓存、这次又真的失败了 → 抛出去。
      // 返回 available:false 会被调用方当成"本校没下发培养方案"而写盘，
      // 于是一次网络抖动就能把在读/未修门数锁成 0 直到下次手动刷新。
      throw e as Error;
    }
  }

  /** 空培养方案结果（取不到计划时） */
  private static emptyPlanProgress(): PlanProgress {
    return {
      available: false, totalRequired: 0, totalEarned: 0, studyingCount: 0,
      unearnedCount: 0, outsideCount: 0, failedCount: 0, categories: [],
      unearnedNames: [], studyingNames: []
    };
  }

  /** 拿教学执行计划主记录 id（jxzxjhxx_id）。用学号→jg_id/njdm_id/zyh_id 反查，
   *  失败则用课表 xsxx 里的 ZYH_ID + 年级 NJDM_ID 兜底。 */
  private static async fetchPlanId(): Promise<string> {
    // 从课表 xsxx 拿专业号 + 年级（与抓包记录 body 的 jg_id=101/njdm_id=2024/zyh_id=0220 对应）
    const parts: string[] = JwApi.term.id.split('-');
    const xnm: string = parts[0];
    const xqm: string = JwApi.xqmOf(JwApi.term.id);
    let zyhId: string = '';
    let njdmId: string = '';
    let jgId: string = '101'; // 南医大机构代码（抓包实测固定 101）
    try {
      const res: HttpResult = await HttpClient.postForm('/jwglxt/kbcx/xskbcx_cxXsgrkb.html',
        { 'xnm': xnm, 'xqm': xqm });
      const root: ESObject = JSON.parse(res.body);
      const xs: ESObject = (root['xsxx'] as ESObject) ?? {};
      zyhId = (xs['ZYH_ID'] as string) ?? '';
      njdmId = (xs['NJDM_ID'] as string) ?? '';
      // 年级字段 NJDM_ID 是"2024"（不带"级"），直接用
    } catch (e) {
      // ignore，下面还会兜底
    }
    if (zyhId.length === 0 || njdmId.length === 0) {
      return '';
    }
    const form: Record<string, string> = {
      'jg_id': jgId,
      'njdm_id': njdmId,
      'dlbs': '',
      'zyh_id': zyhId,
      'currentPage_cx': '',
      '_search': 'false',
      'nd': `${Date.now()}`,
      'queryModel.showCount': '15',
      'queryModel.currentPage': '1',
      'queryModel.sortName': ' ',
      'queryModel.sortOrder': 'asc',
      'time': '0'
    };
    const planRes: HttpResult = await HttpClient.postFormExtra(
      '/jwglxt/jxzxjhgl/jxzxjhck_cxJxzxjhckIndex.html?doType=query&gnmkdm=N153540', form, {});
    const planRoot: ESObject = JSON.parse(planRes.body);
    const items: ESObject[] = (planRoot['items'] as ESObject[]) ?? [];
    if (items.length === 0) {
      return '';
    }
    return (items[0]['jxzxjhxx_id'] as string) ?? '';
  }

  /** 拿培养方案课程池（67 门）。showCount=500 拉全量，否则默认只回 15 条。 */
  private static async fetchPlanPoolCourses(planId: string): Promise<PlanCourse[]> {
    const form: Record<string, string> = {
      'jyxdxnm': '', 'jyxdxqm': '', 'yxxdxnm': '', 'yxxdxqm': '', 'shzt': '', 'kch': '',
      'jxzxjhxx_id': planId, 'xdlx': '',
      '_search': 'false', 'nd': `${Date.now()}`,
      'queryModel.showCount': '500', 'queryModel.currentPage': '1',
      'queryModel.sortName': 'jyxdxnm,jyxdxqm,kch ',
      'queryModel.sortOrder': 'asc', 'time': '0'
    };
    const res: HttpResult = await HttpClient.postFormExtra(
      '/jwglxt/jxzxjhgl/jxzxjhkcxx_cxJxzxjhkcxxIndex.html?doType=query&gnmkdm=N153540', form, {});
    const root: ESObject = JSON.parse(res.body);
    const items: ESObject[] = (root['items'] as ESObject[]) ?? [];
    const out: PlanCourse[] = [];
    const seen: Set<string> = new Set();
    for (let i = 0; i < items.length; i++) {
      const it: ESObject = items[i];
      const kch: string = (it['kch'] as string) ?? '';
      const name: string = ((it['kcmc'] as string) ?? '').trim();
      if (kch.length === 0 || seen.has(kch)) {
        continue;
      }
      seen.add(kch);
      out.push({
        kch: kch,
        name: name,
        credit: Number(it['xf'] ?? 0),
        category: (it['xfyqjdmc'] as string) ?? '',
        courseType: (it['kcxzmc'] as string) ?? ''
      });
    }
    return out;
  }

  /** 拿培养方案类别应修学分（jdkcxf）。接口 B 返回脚本拼 DOM 的裸 HTML，正则提取。 */
  private static async fetchPlanCategories(planId: string): Promise<CreditCategory[]> {
    const res: HttpResult = await HttpClient.get(
      `/jwglxt/jxzxjhgl/jxzxjhck_cxJxzxjhxdyqIndex.html?jxzxjhxx_id=${encodeURIComponent(planId)}&_=${Date.now()}&gnmkdm=N153540`);
    const html: string = res.body;
    const out: CreditCategory[] = [];
    // 结构：<p class='title1' yqzdxf='0' ...>非核心课程&nbsp;...课程总学分:<span>0</span>
    // 真正的应修学分在父节点属性 jdkcxf='117'；类别名在 title1 的文本。
    // 用正则配对：jdkcxf='(\d+)' 与紧随的 title1 文本。
    const re: RegExp = /jdkcxf='([\d.]+)'[\s\S]*?class='title1'[^>]*>([^<&]{2,20})&nbsp;/g;
    let m: RegExpExecArray | null = re.exec(html);
    const seen: Set<string> = new Set();
    while (m !== null) {
      const name: string = m[2].trim();
      const credit: number = Number(m[1]);
      if (name.length > 0 && !seen.has(name)) {
        seen.add(name);
        out.push({ name: name, required: credit, earned: 0 });
      }
      m = re.exec(html);
    }
    return out;
  }

  /** 计划外通过门数：成绩集合里不在课程池中的（按课程名） */
  private static countOutside(scoreNames: Set<string>, pool: PlanCourse[]): number {
    const poolNames: Set<string> = new Set();
    for (const pc of pool) {
      poolNames.add(pc.name);
    }
    let n: number = 0;
    scoreNames.forEach((nm: string) => {
      if (!poolNames.has(nm)) {
        n++;
      }
    });
    return n;
  }

  /** 判定成绩是否通过（数值 ≥60 或等级"优/良/中/及格/合格/通过/免修"） */
  private static isPassedScore(s: ScoreItem): boolean {
    const digits: string = JwApi.scoreDigitsText(s.scoreText);
    const num: number = digits.length > 0 ? Number(digits) : -1;
    const gradeText: string = s.scoreText.replace(/\s/g, '');
    if (gradeText.length === 0) {
      return false; // 无成绩（在读/未出分），不算通过
    }
    if (digits.length > 0 && num >= 0 && num < 60) {
      return false;
    }
    if (gradeText.indexOf('不及格') >= 0 || gradeText.indexOf('不合格') >= 0) {
      return false;
    }
    if (gradeText.indexOf('优') >= 0 || gradeText.indexOf('良') >= 0 ||
      gradeText.indexOf('中') >= 0 || gradeText.indexOf('及格') >= 0 ||
      gradeText.indexOf('合格') >= 0 || gradeText.indexOf('通过') >= 0 ||
      gradeText.indexOf('免修') >= 0) {
      return true;
    }
    // 纯数值且 ≥60
    return digits.length > 0 && num >= 60;
  }

  /**
   * 从学业页 HTML 提取关键数据：
   *  - GPA / 计划总课程 / 通过 / 未通过 / 未修 / 在读 / 计划外（去 script/标签后正则）
   *  - 课程分类学分（yxxf=已获得 yqzdxf=要求 + 类别名，直接从原始 HTML 正则，不去标签）
   */
  private static parseAcademicText(html: string): AcademicReport {
    let text: string = html.replace(/<script[\s\S]*?<\/script>/gi, ' ');
    text = text.replace(/<style[\s\S]*?<\/style>/gi, ' ');
    text = text.replace(/<[^>]+>/g, ' ');
    text = text.replace(/&nbsp;/g, ' ').replace(/\s+/g, ' ');

    const gpa: number = JwApi.matchFirstNumber(text, /平均学分绩点\s*（GPA）[：:]\s*([\d.]+)/);
    const total: number = JwApi.matchFirstNumber(text, /计划总课程\s*(\d+)\s*门/);
    const passed: number = JwApi.matchFirstNumber(text, /通过\s*(\d+)\s*门/);
    const failed: number = JwApi.matchFirstNumber(text, /未通过\s*(\d+)\s*门/);
    const unearned: number = JwApi.matchFirstNumber(text, /未修\s*(\d+)\s*门/);
    const studying: number = JwApi.matchFirstNumber(text, /在读\s*(\d+)\s*门/);
    const outside: number = JwApi.matchFirstNumber(text, /计划外\s*[：:]\s*通过\s*(\d+)\s*门/);

    // ── 课程分类学分（从原始 HTML 直接正则，类别名在属性后）──
    // 结构：yxxf='已获得' yqzdxf='要求' sftg='..'>" + "类别名&nbsp;"
    // 注意：ArkTS 正则字面量不支持裸双引号，用 new RegExp 字符串构造
    const categories: CreditCategory[] = [];
    const catRe: RegExp = /yxxf='([\d.]+)'\s*yqzdxf='([\d.]+)'\s*sftg='(\d)'[^>]*>\s*"\s*\+\s*"([^"&]{2,30})&nbsp;/g;
    let cm: RegExpExecArray | null = catRe.exec(html);
    while (cm !== null) {
      const name: string = cm[4].trim();
      const earned: number = Number(cm[1]);
      const required: number = Number(cm[2]);
      // 排除顶层汇总节点（节点名 = 入学年份 + 专业名），只保留真实分类。
      // 用通用特征替代专业名硬编码（保证不同专业学生使用都正常）：
      // 汇总节点名称以 4 位年份开头且要求学分=0；真实分类（通识教育/专业基础课等）不以年份开头。
      const isSummaryNode: boolean = name.length >= 4 && (name.match(/^\d{4}/) !== null);
      if (name.length > 0 && !isSummaryNode) {
        // 只加入有"要求学分"的真实分类（要求>0），且去重
        if (!isNaN(required) && required > 0 && !JwApi.hasCategory(categories, name)) {
          categories.push({ name: name, required: required, earned: isNaN(earned) ? 0 : earned });
        }
      }
      cm = catRe.exec(html);
    }

    const warnings: string[] = [];
    if (failed > 0) {
      warnings.push(`计划内未通过课程 ${failed} 门，建议尽快补考/重修。`);
    } else {
      warnings.push('计划内课程全部通过，保持节奏即可。');
    }
    if (unearned > 0) {
      warnings.push(`还有 ${unearned} 门课程未修、${studying} 门在读。`);
    }
    if (outside > 0) {
      warnings.push(`另有计划外课程通过 ${outside} 门（跨专业/辅修等）。`);
    }

    return {
      // 计划总课程门数 / 已通过门数（含计划外），用于概览统计
      totalRequired: total > 0 ? total : 60,
      totalEarned: passed + outside,
      gpa: gpa,
      rank: 0,
      classSize: 0,
      failedCount: failed,
      unearnedCount: unearned,
      studyingCount: studying,
      outsideCount: outside,
      passRate: (total > 0 && passed > 0) ? Math.round(passed / total * 100) : 0,
      categories: categories,
      warnings: warnings,
      gpaTrend: []
    };
  }

  /** 检查分类数组里是否已有同名分类（去重） */
  private static hasCategory(list: CreditCategory[], name: string): boolean {
    for (const c of list) {
      if (c.name === name) {
        return true;
      }
    }
    return false;
  }

  // ══════════ 总体成绩（移植自参考项目 zhengfang-apk「成绩 - 总体」的读取方式）══════════

  /** 学业情况索引页（总体成绩与课程修读同一入口页面；本校未开放，返回无权限，仅作兜底） */
  private static readonly ACADEMIC_INDEX_URL: string =
    '/jwglxt/xsxy/xsxyqk_cxXsxyqkIndex.html?gnmkdm=N105515&layout=default';
  /** 课程修读（逐 xfyqjd_id 拉取课程成绩明细） */
  private static readonly ACADEMIC_PLAN_URL: string =
    '/jwglxt/xsxy/xsxyqk_cxJxzxjhxfyqKcxx.html?gnmkdm=N105515';
  /** 学业总评体检单页（学业总评成绩官方直出，无 JSON 接口，数值服务端渲染在 HTML 正文里） */
  private static readonly OVERALL_CHECKUP_URL: string =
    '/jwglxt/cjpmtj/cjpmtj_cxXsxytjdIndex.html?gnmkdm=N309175&layout=default';

  /**
   * 总体成绩（累计）：南医大真实数据来源已切换为「学业总评体检单」页
   * （/jwglxt/cjpmtj/cjpmtj_cxXsxytjdIndex.html，无 JSON 接口，数值服务端直出 HTML）。
   *
   * 流程：
   * ① GET 体检单页 → 正则提取官方「学业总评成绩 / 核心课程平均学分绩点 GPA / 必修课程平均学分绩点 / CET4 / 任选课学分 / 不及格门数」
   * ② 课程明细改用成绩接口（cjcx_cxXsgrcj 全量）补齐，用于成绩分布与核心/非核心均分兜底计算
   * ③ 官方「学业总评成绩」直出值优先；缺失时回退为 CC×70% + NC×30% 估算
   */
  /**
   * 总体成绩（体检单直出值 + 全学期成绩表 → 统计）。
   *
   * @param force true = 用户主动同步 / 手动刷新，无视 TTL
   *
   * ★ TTL 短路（2026-11-07 第 9 轮）：这是全应用**最重的一条**（先抓体检单 HTML，
   *   再逐页抓总评成绩表）。改前每次 `refreshAll` 与每次进学业页都跑一遍，
   *   而成绩在两次考试之间根本不变。现在 30 分钟内直接返回缓存。
   */
  static async getOverallGrades(force: boolean = false): Promise<OverallGrades> {
    if (JwApi.USE_MOCK) {
      const mockCourses: ScoreItem[] = JwApi.mockOverallCourses();
      const mockStats: OverallGradeStats = JwApi.buildOverallStats(mockCourses, '', 0, 0);
      const mockOut: OverallGrades = { stats: mockStats, courses: mockCourses };
      return JwApi.delay(mockOut, 400);
    }
    // TTL：30 分钟内、缓存里有课且统计有效 → 直接用，不发请求
    if (!force && CacheTtl.isFreshHeavy(DataStore.KEY_OVERALL_GRADES)) {
      // 走本地可用版本：总成绩缓存缺失时用学期成绩明细兜底（离线时尤其重要）
      const hit: OverallGrades | null = JwApi.loadOverallGradesLocal();
      if (hit !== null && hit.courses.length > 0) {
        return hit;
      }
    }
    // 单飞（single-flight）：并发重复调用（如 AcademicPage 的 p4 与 getPlanProgress 内部）
    // 共享同一次请求结果，避免同一接口被反复拉取
    if (JwApi.overallInflight !== null) {
      return JwApi.overallInflight;
    }
    const task: Promise<OverallGrades> = JwApi.fetchOverallGradesInner();
    JwApi.overallInflight = task;
    try {
      return await task;
    } finally {
      JwApi.overallInflight = null;
    }
  }

  /** getOverallGrades 实际执行体（单飞缓存内层） */
  private static async fetchOverallGradesInner(): Promise<OverallGrades> {
    // ① 官方体检单页（学业总评成绩直出）
    let official: OfficialOverall = JwApi.emptyOfficial();
    let officialOk: boolean = false;
    let officialFailed: boolean = false;
    try {
      const res: HttpResult = await HttpClient.get(JwApi.OVERALL_CHECKUP_URL);
      const html: string = res.body;
      if (html.indexOf('slogin.html') >= 0 || html.indexOf('notLogin') >= 0
        || html.indexOf('用户登录') >= 0) {
        throw new Error('登录状态已过期，请重新登录后再试');
      }
      if (html.indexOf('无功能权限') < 0 && html.length > 500) {
        official = JwApi.parseOfficialOverall(html);
        officialOk = official.officialOverall.length > 0 || official.coreGpa >= 0;
      }
    } catch (e) {
      officialOk = false;
      officialFailed = true;
    }

    // ② 课程明细：优先走体检单外挂的成绩全量接口（任务C），失败再退回旧培养方案逻辑
    const courses: ScoreItem[] = [];
    let allTermOk: boolean = false;
    let allTermFailed: boolean = false;
    try {
      await JwApi.fetchAllTermScoreCourses(courses);
      allTermOk = courses.length > 0;
    } catch (e) {
      allTermOk = false;
      allTermFailed = true;
    }
    if (!allTermOk) {
      // 兜底：旧培养方案（xsxyqk）逻辑（本校未开放，通常拿不到）
      await JwApi.fetchLegacyOverallCourses(courses);
    }

    // ③ 两条来源都**没给出任何数据** → 绝不能把全 0 的 stats 交给页面
    //    （累计绩点变 0.00、已修学分变 0.0、课程明细「教务暂未提供」），磁盘上的旧缓存通常还在。
    //
    //    ⚠ 条件**不能**再写 `&& officialFailed && allTermFailed`：
    //      `fetchAllTermScoreCourses` 失败时自己吞掉异常、只记一条日志，`allTermFailed` 恒为 false，
    //      于是这个分支历史上**从来没被执行过**。
    //      2026-11-28 真机日志就是证据：`总体成绩 — 完成 · 课程0门 核心GPA=-1`，
    //      而学业页随后「缓存命中 · GPA=0 分类0门」，用户看到绩点被清零。
    if (!officialOk && courses.length === 0) {
      const cached: OverallGrades | null = JwApi.loadCachedOverallGrades();
      if (cached !== null && cached.courses.length > 0) {
        LogStore.log('学业', '总体成绩', '回退缓存',
          `本次两路皆空，返回缓存 ${cached.courses.length} 门`);
        return cached;
      }
      LogStore.log('学业', '总体成绩', '失败',
        `体检单=${officialFailed ? '失败' : '空'} 明细=${allTermFailed ? '失败' : '空'}，且无缓存可回退`);
      throw new Error('总体成绩拉取失败（体检单与成绩明细均不可用）');
    }

    const stats: OverallGradeStats = JwApi.buildOverallStats(courses, '', 0, 0);
    // ③ 官方直出值覆盖
    // 学校体检单页常不返回核心 GPA（-1）：用必修 GPA 兜底，保证学位预警规则仍可用
    stats.coreGpa = official.coreGpa >= 0
      ? official.coreGpa
      : (official.requiredGpa >= 0 ? official.requiredGpa : stats.coreGpa);
    stats.requiredGpa = official.requiredGpa;
    stats.officialOverall = official.officialOverall;
    stats.cet4 = official.cet4;
    stats.electiveCredit = official.electiveCredit;
    stats.failedCount = official.failedCount;
    // 官方学业总评成绩直出（如 86.72）优先于估算值
    if (official.officialOverall.length > 0) {
      const ov: number = Number(official.officialOverall);
      if (!isNaN(ov)) {
        stats.overallScore = ov;
      }
    }
    const out: OverallGrades = { stats: stats, courses: courses };
    if (courses.length > 0 || officialOk) {
      DataStore.cacheJSON(DataStore.KEY_OVERALL_GRADES, JSON.stringify(out));
    }
    LogStore.log('学业', '总体成绩', '完成',
      `课程${courses.length}门 总评${official.officialOverall || '估算'} 核心GPA=${official.coreGpa} 必修GPA=${official.requiredGpa} CET4=${official.cet4}`);
    return out;
  }

  /** 兜底：旧培养方案（xsxyqk）课程明细（本校未开放，通常返回空） */
  private static async fetchLegacyOverallCourses(courses: ScoreItem[]): Promise<void> {
    try {
      const res: HttpResult = await HttpClient.get(JwApi.ACADEMIC_INDEX_URL);
      const html: string = res.body;
      if (html.indexOf('无功能权限') >= 0 || html.indexOf('slogin.html') >= 0) {
        return;
      }
      const ids: string[] = JwApi.extractLoopIds(html);
      const xhId: string = JwApi.hiddenValue(html, 'xh_id');
      const cjlrxn: string = JwApi.hiddenValue(html, 'cjlrxn');
      const cjlrxq: string = JwApi.hiddenValue(html, 'cjlrxq');
      const bkcjlrxn: string = JwApi.hiddenValue(html, 'bkcjlrxn');
      const bkcjlrxq: string = JwApi.hiddenValue(html, 'bkcjlrxq');
      for (let i: number = 0; i < ids.length; i++) {
        await JwApi.fetchPlanCourses(ids[i], xhId, cjlrxn, cjlrxq, bkcjlrxn, bkcjlrxq, courses);
      }
    } catch (e) {
      // ignore
    }
  }

  /** 官方体检单汇总值（学业总评成绩直出） */
  private static emptyOfficial(): OfficialOverall {
    return {
      coreGpa: -1, requiredGpa: -1, officialOverall: '', cet4: -1,
      electiveCredit: -1, failedCount: -1
    };
  }

  /** 解析学业总评体检单 HTML，提取官方数值（无 JSON 接口，正则匹配固定句式） */
  private static parseOfficialOverall(html: string): OfficialOverall {
    // 去标签/脚本后压缩空白，得到纯文本便于匹配「为 X」句式
    let text: string = html.replace(/<script[\s\S]*?<\/script>/gi, ' ');
    text = text.replace(/<style[\s\S]*?<\/style>/gi, ' ');
    text = text.replace(/<[^>]+>/g, ' ');
    text = text.replace(/&nbsp;/g, ' ').replace(/\s+/g, ' ');
    const out: OfficialOverall = JwApi.emptyOfficial();
    // 学业总评成绩为 86.72
    const ov: string = JwApi.textOf(text, '学业总评成绩为\\s*([\\d.]+)');
    if (ov.length > 0) {
      out.officialOverall = ov;
    }
    // 核心课程平均学分绩点（GPA）为 3.69
    const cg: string = JwApi.textOf(text, '核心课程平均学分绩点\\s*（GPA）为\\s*([\\d.]+)');
    if (cg.length > 0) {
      out.coreGpa = Number(cg);
    }
    // 必修课程平均学分绩点为 3.65
    const rg: string = JwApi.textOf(text, '必修课程平均学分绩点为\\s*([\\d.]+)');
    if (rg.length > 0) {
      out.requiredGpa = Number(rg);
    }
    // CET4成绩为 456.00 分
    const c4: string = JwApi.textOf(text, 'CET4成绩为\\s*([\\d.]+)');
    if (c4.length > 0) {
      out.cet4 = Number(c4);
    }
    // 已获得任选课学分共 23 分
    const ec: string = JwApi.textOf(text, '已获得任选课学分共\\s*([\\d.]+)');
    if (ec.length > 0) {
      out.electiveCredit = Number(ec);
    }
    // 不及格课程 0 门
    const fc: string = JwApi.textOf(text, '不及格课程\\s*([\\d.]+)\\s*门');
    if (fc.length > 0) {
      out.failedCount = Number(fc);
    }
    return out;
  }

  /**
   * 读取总体成绩缓存（无返回 null）。
   *
   * 浏览模式下不能返回 null —— gpaTrend() 依赖它算「学期 GPA 走势」，
   * 返回 null 会让学业页的走势图恒为 0 个点（`length < 2` 直接隐藏图表），
   * 演示时看起来像图表坏了。这里按 mock 明细即时构造，不落盘。
   */
  /**
   * 学业总评**口径升级**的一次性迁移（ver=2 → 3）。
   *
   * 为什么要作废旧数据：改口径（任选课排除 + 等级制折算 + 小数成绩解析）之后，
   * 磁盘上那份统计是用旧算法算出来的，而它的时间戳是新的 —— TTL 会认为"刚拉过还新鲜"，
   * 用户升级完看到的还是那个错数字。
   *
   * ⚠ **只重建派生统计，绝不动原始课程明细**（ver=3 修的就是这一点）。
   *   改前这里 `DataStore.remove(KEY_OVERALL_GRADES)` 把整份缓存删掉，
   *   于是升级后的第一次打开：离线 / 教务抽风时拉不回来 ⇒ 顶部学业总评、成绩分布、
   *   学期档案、绩点走势**同时变空**，用户看到的是"我的成绩没了"，而不是"口径更新了"。
   *   `courses` 是原始成绩（与口径无关），拿它重新 `buildOverallStats()` 就能得到新口径结果。
   */
  private static readonly OVERALL_CACHE_VER: string = '3';

  private static migrateOverallCacheOnce(): void {
    const verKey: string = 'overall_cache_ver';
    if (DataStore.get(verKey) === JwApi.OVERALL_CACHE_VER) {
      return;
    }
    let kept: boolean = false;
    const raw: string = DataStore.loadJSON(DataStore.KEY_OVERALL_GRADES);
    if (raw.length > 0) {
      try {
        const old: OverallGrades = JSON.parse(raw) as OverallGrades;
        if (old.courses.length > 0) {
          const rebuilt: OverallGrades = {
            stats: JwApi.buildOverallStats(old.courses, old.stats.officialOverall, 0, 0),
            courses: old.courses
          };
          DataStore.cacheJSON(DataStore.KEY_OVERALL_GRADES, JSON.stringify(rebuilt));
          kept = true;
        }
      } catch (e) {
        kept = false;
      }
    }
    if (!kept) {
      // 确实没有可复用的明细才清（避免旧格式 JSON 每次读取都解析失败）
      DataStore.remove(DataStore.KEY_OVERALL_GRADES);
      DataStore.remove(DataStore.KEY_CACHE_TIME + ':' + DataStore.KEY_OVERALL_GRADES);
    }
    DataStore.put(verKey, JwApi.OVERALL_CACHE_VER);
    JwApi.overallMem = null;
    JwApi.overallMemStamp = '';
    LogStore.log('学业', '缓存', '口径升级',
      kept ? '已按新口径重建统计（课程明细保留）' : '无可用明细，已清空待重拉');
  }

  static loadCachedOverallGrades(): OverallGrades | null {
    JwApi.migrateOverallCacheOnce();
    if (JwApi.USE_MOCK) {
      const mockCourses: ScoreItem[] = JwApi.mockOverallCourses();
      const mockStats: OverallGradeStats = JwApi.buildOverallStats(mockCourses, '', 0, 0);
      const mockOut: OverallGrades = { stats: mockStats, courses: mockCourses };
      return mockOut;
    }
    const stamp: string = DataStore.cacheStamp(DataStore.KEY_OVERALL_GRADES);
    if (JwApi.overallMem !== null && stamp === JwApi.overallMemStamp) {
      return JwApi.overallMem;
    }
    const raw: string = DataStore.loadJSON(DataStore.KEY_OVERALL_GRADES);
    if (raw.length === 0) {
      return null;
    }
    try {
      const v: OverallGrades = JSON.parse(raw) as OverallGrades;
      JwApi.overallMem = v;
      JwApi.overallMemStamp = stamp;
      return v;
    } catch (e) {
      return null;
    }
  }

  /**
   * 本机成绩明细兜底：把学期成绩缓存（KEY_TERM_SCORES）里的逐门成绩拼成
   * 与总成绩缓存相同的 `ScoreItem[]`。
   *
   * 为什么需要：总成绩接口是"全量历史成绩"的**唯一**来源，一旦它没拉到
   * （离线 / 首次打开学业页 / 教务 502 / 口径升级后的第一次），
   * 所有依赖 `overallCourses` 的模块会**一起变空** —— 学业总评、成绩分布、
   * 学期档案、绩点走势同时显示 `--`，用户会认为数据丢了。
   * 而学期成绩缓存通常是有值的（首页/成绩页都会写），足以把这张脸撑住。
   *
   * 只读本地，不发请求。
   */
  static localCoursesFallback(): ScoreItem[] {
    const out: ScoreItem[] = [];
    for (const t of JwApi.loadCachedTermScores()) {
      for (const it of t.items) {
        // 学期成绩里的每一门有时自带 termId，有时靠外层 termId 补 —— 两种都兼容
        const tid: string = it.termId !== undefined && it.termId.length > 0 ? it.termId : t.termId;
        out.push({
          id: it.id,
          courseName: it.courseName,
          credit: it.credit,
          score: it.score,
          scoreText: it.scoreText,
          gradePoint: it.gradePoint,
          courseType: it.courseType,
          examType: it.examType,
          teacher: it.teacher,
          termId: tid,
          kclbmc: it.kclbmc,
          isCore: it.isCore
        });
      }
    }
    return out;
  }

  /**
   * 总成绩的**本地可用版本**：缓存优先，缓存缺失/为空时用学期成绩明细兜底重建统计。
   *
   * 页面与内嵌卡片一律走这个入口，不要直接调 `loadCachedOverallGrades()` ——
   * 后者只认那一个缓存键，键没了就返回 null，于是"离线时部分数据不显示"。
   */
  static loadOverallGradesLocal(): OverallGrades | null {
    const hit: OverallGrades | null = JwApi.loadCachedOverallGrades();
    if (JwApi.USE_MOCK) {
      return hit;
    }
    if (hit !== null && hit.courses.length > 0) {
      return hit;
    }
    const courses: ScoreItem[] = JwApi.localCoursesFallback();
    if (courses.length === 0) {
      return hit;
    }
    // 官方体检单直出的总评只在总成绩缓存里有，兜底时保持空（页面按"未提供"处理）
    const official: string = hit !== null ? hit.stats.officialOverall : '';
    LogStore.log('学业', '总成绩', '明细兜底',
      `总成绩缓存缺失，用学期成绩明细重建（${courses.length} 门）`);
    return {
      stats: JwApi.buildOverallStats(courses, official, 0, 0),
      courses: courses
    };
  }

  /**
   * 学期 GPA 走势（纯本地计算，**不发任何网络请求**）。
   *
   * 数据源优先级：
   *   1. KEY_OVERALL_GRADES —— getOverallGrades() 已把最多 12 个学期的成绩拉全并落盘，
   *      每条 ScoreItem 自带 termId，按学期分组加权即可；
   *   2. 若上面只有 1 个学期（用户还没打开过学业页），用 KEY_TERM_SCORES 的当前学期补一个点。
   *
   * 只返回有数据的学期；不足 2 个点时由 UI 决定隐藏图表。
   */
  static gpaTrend(): TermGpa[] {
    let stats: TermStat[] = [];
    // 走本地可用版本：总成绩缓存缺失时用学期成绩明细兜底，
    // 否则离线启动图上直接"需要至少两个学期数据"，看起来像成绩没了
    const og: OverallGrades | null = JwApi.loadOverallGradesLocal();
    if (og !== null) {
      stats = GpaStat.fromOverallCourses(og.courses);
    }
    if (stats.length < 2) {
      const cur: TermScore[] = JwApi.loadCachedTermScores();
      stats = GpaStat.merge(stats, GpaStat.fromTermScores(cur));
    }
    return GpaStat.trend(stats);
  }

  /** 提取所有 xfyqjd_id（培养方案/轮次 id），两种写法都尝试 */
  private static extractLoopIds(html: string): string[] {
    const out: string[] = [];
    const pats: string[] = [
      'xfyqjd_id=["\']?(\\w{6,})',
      'name=["\']xfyqjd_id["\'][^>]*value=["\']([^"\']{6,})["\']'
    ];
    for (const p of pats) {
      const re: RegExp = new RegExp(p, 'g');
      let m: RegExpExecArray | null = re.exec(html);
      while (m !== null) {
        const v: string = m[1];
        if (v.length > 0 && out.indexOf(v) < 0) {
          out.push(v);
        }
        m = re.exec(html);
      }
    }
    return out;
  }

  /** 读取页面隐藏域值（兼容 name/value 两种书写顺序） */
  private static hiddenValue(html: string, name: string): string {
    const p1: string = 'name=["\']' + name + '["\'][^>]*value=["\']([^"\']*)["\']';
    const p2: string = 'value=["\']([^"\']*)["\'][^>]*name=["\']' + name + '["\']';
    const v1: string = JwApi.textOf(html, p1);
    if (v1.length > 0) {
      return v1;
    }
    return JwApi.textOf(html, p2);
  }

  /** 正则取第一个捕获组文本（无匹配返回空串） */
  private static textOf(text: string, pattern: string): string {
    const re: RegExp = new RegExp(pattern, 'i');
    const m: RegExpExecArray | null = re.exec(text);
    return m !== null && m[1] !== undefined ? m[1] : '';
  }

  /** 正则取第一个捕获组数字（无匹配返回 0） */
  private static numberOf(text: string, pattern: string): number {
    const v: string = JwApi.textOf(text, pattern);
    const n: number = Number(v);
    return isNaN(n) ? 0 : n;
  }

  /** 解析课程修读接口返回的课程明细（成绩/学分/绩点），兼容 {items:[...]} 与纯数组两种结构 */
  private static parseOverallItems(body: string, termId: string): ScoreItem[] {
    const list: ScoreItem[] = [];
    let root: ESObject;
    try {
      root = JSON.parse(body);
    } catch (e) {
      return list;
    }
    if (root === null || root === undefined) {
      return list;
    }
    let items: ESObject[] = [];
    if (Array.isArray(root)) {
      items = root as ESObject[];
    } else {
      const maybe: ESObject = root['items'] as ESObject;
      if (maybe !== undefined && maybe !== null && Array.isArray(maybe)) {
        items = maybe as ESObject[];
      }
    }
    for (let i: number = 0; i < items.length; i++) {
      const raw: ESObject = items[i];
      const name: string = (raw['kcmc'] as string) ?? '';
      if (name.length === 0) {
        continue;
      }
      const creditNum: number = Number(raw['xf'] ?? 0);
      const jdNum: number = Number(raw['jd'] ?? 0);
      const cjText: string = `${raw['cj'] ?? ''}`.trim();
      const cjNum: number = Number(cjText);
      const kclbmc: string = (raw['kclbmc'] as string) ?? (raw['kcxzmc'] as string) ?? '';
      const kcxzmc: string = (raw['kcxzmc'] as string) ?? '';
      const item: ScoreItem = {
        id: `${name}_${raw['jxb_id'] ?? ''}`,
        courseName: name,
        credit: isNaN(creditNum) ? 0 : creditNum,
        score: cjText.length > 0 && !isNaN(cjNum) ? cjNum : -1,
        scoreText: cjText.length > 0 ? cjText : '--',
        gradePoint: isNaN(jdNum) ? 0 : jdNum,
        courseType: kcxzmc,
        examType: (raw['ksxz'] as string) ?? '',
        teacher: (raw['jsxm'] as string) ?? '',
        termId: termId,
        kclbmc: kclbmc,
        isCore: JwApi.isCoreCourse(kclbmc, kcxzmc)
      };
      list.push(item);
    }
    return list;
  }

  /**
   * 拉取某个培养方案（xfyqjd_id）下的课程明细：**分页循环直到不足一页**。
   * 正方列表接口支持 queryModel.showCount / queryModel.currentPage；
   * 若接口忽略分页参数（一次性返回全部），则首屏即返回、不会多发请求。
   */
  private static async fetchPlanCourses(id: string, xhId: string, cjlrxn: string, cjlrxq: string,
    bkcjlrxn: string, bkcjlrxq: string, out: ScoreItem[]): Promise<void> {
    const pageSize: number = 100;
    for (let page: number = 1; page <= 20; page++) {
      const form: Record<string, string> = {};
      form['xfyqjd_id'] = id;
      form['xh_id'] = xhId;
      form['cjlrxn'] = cjlrxn;
      form['cjlrxq'] = cjlrxq;
      form['bkcjlrxn'] = bkcjlrxn;
      form['bkcjlrxq'] = bkcjlrxq;
      form['xscjcxkz'] = '0';
      form['cjcxkzzt'] = '2';
      form['cjztkz'] = '0';
      form['cjzt'] = '';
      form['queryModel.showCount'] = `${pageSize}`;
      form['queryModel.currentPage'] = `${page}`;
      try {
        const r: HttpResult = await HttpClient.postForm(JwApi.ACADEMIC_PLAN_URL, form);
        const items: ScoreItem[] = JwApi.parseOverallItems(r.body, id);
        for (const it of items) {
          if (!JwApi.hasScoreCourse(out, it.courseName)) {
            out.push(it);
          }
        }
        if (items.length < pageSize) {
          return;
        }
      } catch (e) {
        // 单个方案/页失败跳过，不阻塞整体（与参考项目一致）
        LogStore.logNet(T('学业'), T('总体成绩'), '轮次失败',
          { url: JwApi.ACADEMIC_PLAN_URL, status: '-', error: LogStore.errorOf(e as Object), detail: `id=${id} page=${page}` });
        return;
      }
    }
  }

  /** 用成绩数据补齐课程明细（同名课程保留已有项） */
  private static mergeScoreCourses(out: ScoreItem[], scores: TermScore[]): void {
    for (const t of scores) {
      for (const it of t.items) {
        if (!JwApi.hasScoreCourse(out, it.courseName)) {
          out.push(it);
        }
      }
    }
  }

  /** 明细覆盖的学期数量（用于判断是否需要补齐其它学期） */
  private static countDistinctTerms(courses: ScoreItem[]): number {
    const ids: string[] = [];
    for (const c of courses) {
      if (c.termId.length > 0 && ids.indexOf(c.termId) < 0) {
        ids.push(c.termId);
      }
    }
    return ids.length;
  }

  /** 兜底：遍历本地学期列表逐个拉取成绩补齐课程明细（覆盖全部学期） */
  /**
   * 学生个人成绩：**一次请求拉全部记录**（不分学期）。
   *
   * 接口：`POST /jwglxt/cjcx/cjcx_cxXsgrcj.html?doType=query&gnmkdm=N305005`
   * 关键点（2026-11-07 实测，48 条 / 4 学期 / 2 学年）：
   *   · `xnm`、`xqm` 必须**留空**，传了就变成"按学年取数"，返回会被裁到只剩那一学年；
   *   · `queryModel.showCount=100` 一次拿全，不需要翻页；
   *   · 必须 POST + 表单体，GET 返回 HTML。
   * 每行自带 `xnmmc`（'2024-2025'）与 `xqm`（3/12/16），据此归到学期 id `x-x-1|2|3`——
   * 与 `buildLocalTerms()` 生成的 id 同一套编码，走势图/学期档案才能对上。
   */
  private static async fetchAllScoresOnce(): Promise<ScoreItem[]> {
    const res: HttpResult = await HttpClient.postForm('/jwglxt/cjcx/cjcx_cxXsgrcj.html?doType=query&gnmkdm=N305005', {
      'xnm': '',
      'xqm': '',
      'sfzgcj': '',
      'cxbkjgcj': '',
      'kcbj': '',
      'pkey': '',
      '_search': 'false',
      'nd': `${Date.now()}`,
      'queryModel.showCount': '100',
      'queryModel.currentPage': '1',
      'queryModel.sortName': '',
      'queryModel.sortOrder': 'asc',
      'time': '0'
    });
    const out: ScoreItem[] = [];
    if (res.code !== 200 || res.body.length === 0) {
      return out;
    }
    const root: ESObject = JSON.parse(res.body);
    const items: ESObject[] = (root['items'] as ESObject[]) ?? [];
    for (let i: number = 0; i < items.length; i++) {
      const raw: ESObject = items[i];
      const name: string = (raw['kcmc'] as string) ?? '';
      if (name.length === 0) {
        continue;
      }
      const termId: string = JwApi.termIdOfRow(raw);
      if (termId.length === 0) {
        continue;
      }
      out.push(JwApi.mapScore(raw, termId));
    }
    return out;
  }

  /**
   * 由一行成绩推出学期 id（`2024-2025-1`），与 `buildLocalTerms()` 同编码。
   *
   * `xqm` 是 3 / 12 / 16（第1/2/3学期），不是 1/2/3 —— 直接拼会得到
   * `2024-2025-12`，排序时"第2学期"会跑到"第3学期"后面。
   */
  private static termIdOfRow(raw: ESObject): string {
    const xnmmc: string = (raw['xnmmc'] as string) ?? '';
    if (xnmmc.length === 0) {
      return '';
    }
    const xqm: string = `${raw['xqm'] ?? ''}`;
    let idx: string = '1';
    if (xqm === '12') {
      idx = '2';
    } else if (xqm === '16') {
      idx = '3';
    }
    return `${xnmmc}-${idx}`;
  }

  private static async fetchAllTermScoreCourses(out: ScoreItem[]): Promise<void> {
    // ① 一次拉全（实证路径，1 个请求）
    //
    // 为什么换接口：旧路径走 `cjcx_cxDgXscj.html`，**按学期逐次查**（4~8 个请求），
    // 而且它的返回里 `kcxzmc`（核心/非核心/任选）不一定存在 —— 学业总评要按
    // 「非任选课加权」算，缺这个字段就只能把任选课算进去（86.72 → 87.59，差 0.87）。
    // 学生个人成绩接口 `cjcx_cxXsgrcj.html` 在 `xnm`/`xqm` 留空时**一次返回全部记录**
    // 且带 `kcxzmc` / `kclbmc` / `xnmmc` / `xqm`，正是分组要用的字段。
    try {
      const all: ScoreItem[] = await JwApi.fetchAllScoresOnce();
      if (all.length > 0) {
        for (const it of all) {
          out.push(it);
        }
        LogStore.log('学业', '总体成绩', '全量拉取', `${all.length} 门课程（覆盖 ${JwApi.countDistinctTerms(out)} 个学期）`);
        return;
      }
    } catch (e) {
      LogStore.log('学业', '总体成绩', '全量拉取失败，回退逐学期', LogStore.errorOf(e as Object));
    }

    // ② 兜底：逐学期查询（旧路径，接口或字段异常时仍能拿到数据）
    const terms: TermInfo[] = JwApi.buildLocalTerms();
    const limit: number = terms.length < 12 ? terms.length : 12;
    for (let i: number = 0; i < limit; i++) {
      try {
        const list: TermScore[] = await JwApi.getTermScores(terms[i].id);
        JwApi.mergeScoreCourses(out, list);
      } catch (e) {
        // 单个学期失败跳过
      }
    }
    LogStore.log('学业', '总体成绩', '补齐',
      `遍历 ${limit} 个学期后共 ${out.length} 门课程（覆盖 ${JwApi.countDistinctTerms(out)} 个学期）`);
  }

  /** 课程名去重判断 */
  private static hasScoreCourse(list: ScoreItem[], name: string): boolean {
    for (const it of list) {
      if (it.courseName === name) {
        return true;
      }
    }
    return false;
  }

  /**
   * 按课程名归并「同一门课的多次修读记录」（正常考试 / 补考 / 重修）。
   *
   * 为什么要归并：总评成绩表里一门课挂科再补考会有两行，两行学分相同。
   * 按行统计必然出三类错：
   *   ① 已获得学分虚高（同一门课算两遍学分）；
   *   ② 「共 N 门」比学业页「已修 M 门」多，两页口径打架；
   *   ③ 绩点被补考那行再摊一次权重。
   * 归并规则：取「最优」一条 —— 通过优先（有绩点或分数及格），同为通过比分数、比绩点。
   * 比较函数与 AcademicPage.uniqueOverallCourses() 完全一致，两边不会再分叉。
   */
  /**
   * 学业总评（**唯一口径**，见下方实现头部的实证说明）。
   *
   * 这个数在三个地方出现，口径一旦分叉同一页就会自相矛盾：
   *   · `buildOverallStats()` 给顶部大数字；
   *   · 学业页走势图的「总评」模式按学期画柱/折线；
   *   · 导出卡与分享图。
   * 三者全部调用本方法，不允许多写一份。
   */
  static officialScoreParts(courses: ScoreItem[]): OfficialScoreParts {
    // ── 口径来源：用真实数据反向验证过（2026-11-07，48 门 / 127 学分 / 4 学期）──
    //   学业总评 = Σ(课程分数 × 学分) / Σ学分
    //     · 课程集合 = **必修课**（`kcxzmc != '任选课'`）——这是关键，学校审计口径明确排除任选课
    //     · 等级制课程折算：优秀 95 / 良好 85 / 中等 75 / 合格 75 / 及格 65 / 不合格 50
    //     · 其余无百分制分数的，按 `jd × 10 + 50` 反推（本校换算就是线性的，无 4.5 封顶）
    //   校验：核心 GPA 3.6907→3.69（官方 3.69）、必修 GPA 3.6451→3.65（官方 3.65）、
    //        总评 86.7394（官方 86.72，差 0.02）。把任选课算进去会得到 87.59 —— 差 0.87，不是舍入误差。
    //
    // ⚠ 曾经按注释里那句「CC×70% + NC×30%」实现，结果是错的：那句是推测，实测不成立。
    //   另外 `kcxzmc` 的值域是「核心课程 / 非核心课程 / 任选课」，**不是**「必修 / 选修」，
    //   所以判 `courseType === '必修'` 永远为假 —— 那是上一版算出离谱数字的根因。
    //
    // 同课多行（补考 / 重修）：学校按**最高成绩**计，取分数最高的一条参与加权。
    // ⚠ 不用 `Array.from(map.values())`：项目里凡是"去重后遍历"都走「数组 + 索引 Map」。
    const picked: ScoreItem[] = [];
    const idx: Map<string, number> = new Map<string, number>();
    for (const c of courses) {
      const base: string = c.courseName.replace(/（补考）/g, '').replace(/（重修）/g, '').trim();
      if (base.length === 0) {
        continue;
      }
      const at: number | undefined = idx.get(base);
      if (at === undefined) {
        idx.set(base, picked.length);
        picked.push(c);
        continue;
      }
      // 已有同门：取分数更高的一条（拿不到分数的（-1）不覆盖已有有效分）
      const prev: ScoreItem = picked[at];
      const prevScore: number = JwApi.scoreValueOf(prev);
      const curScore: number = JwApi.scoreValueOf(c);
      if (curScore > prevScore + 0.0001) {
        picked[at] = c;
      }
    }

    let reqSum: number = 0;
    let reqCredit: number = 0;
    let coreSum: number = 0;
    let coreCredit: number = 0;
    let ncSum: number = 0;
    let ncCredit: number = 0;
    let allSum: number = 0;
    let allCredit: number = 0;
    for (const c of picked) {
      const score: number = JwApi.scoreValueOf(c);
      if (score < 0 || c.credit <= 0) {
        continue;
      }
      allSum += score * c.credit;
      allCredit += score >= 0 ? c.credit : 0;
      // 任选课排除（kcxzmc 落在 courseType）
      if (JwApi.isFreeElective(c)) {
        continue;
      }
      reqSum += score * c.credit;
      reqCredit += c.credit;
      // 核心课程：kcxzmc 本身就是「核心课程」，isCore 也是按"含核心"推的，两者取或
      if (c.isCore || c.courseType.indexOf('核心') >= 0) {
        coreSum += score * c.credit;
        coreCredit += c.credit;
      } else {
        ncSum += score * c.credit;
        ncCredit += c.credit;
      }
    }
    const coreAvg: number = coreCredit > 0 ? coreSum / coreCredit : -1;
    const ncAvg: number = ncCredit > 0 ? ncSum / ncCredit : -1;
    let scoreValue: number = -1;
    let estimated: boolean = false;
    if (reqCredit > 0) {
      scoreValue = reqSum / reqCredit;
    } else if (allCredit > 0) {
      // 一门必修都识别不出来（字段缺失 / 老接口）→ 退化为全部课程加权，并标记为估算。
      // 返回 -1 会让走势图整块空掉，比"给一个近似值且标注估算"更糟。
      scoreValue = allSum / allCredit;
      estimated = true;
    }
    const out: OfficialScoreParts = {
      coreAvg: coreAvg,
      ncAvg: ncAvg,
      score: scoreValue,
      estimated: estimated
    };
    return out;
  }

  /** 任选课判定：`kcxzmc` 落在 `courseType`（核心课程 / 非核心课程 / 任选课） */
  private static isFreeElective(c: ScoreItem): boolean {
    if (c.courseType.indexOf('任选') >= 0) {
      return true;
    }
    // 字段缺失时看类别名兜底（公共选修课A~D类、专业选修课在部分年份被算作任选）
    return c.courseType.length === 0 && c.kclbmc.indexOf('任选') >= 0;
  }

  /**
   * 一门课的百分制分值（用于学业总评与"最高成绩"比较）。三种来源依次尝试：
   * ① 成绩文本里的数字（'82.4'）；
   * ② 等级制折算（优秀 95 / 良好 85 / 中等 75 / 合格 75 / 及格 65 / 不合格 50）——
   *    这些课**不能丢**：丢掉会让分母少掉几学分，总评整体偏移；
   * ③ 绩点反推 `jd × 10 + 50`（本校线性换算，实测 45/45 门零偏差）。
   * 都拿不到返回 -1（缓考 / 未出分），调用方跳过。
   */
  private static scoreValueOf(c: ScoreItem): number {
    const digits: number = JwApi.scoreDigits(c.scoreText);
    if (digits >= 0 && digits <= 100) {
      return digits;
    }
    const text: string = c.scoreText.replace(/\s/g, '');
    // ⚠ 顺序不能反：'不合格' 里含 '合格'
    if (text.indexOf('不合格') >= 0 || text.indexOf('不及格') >= 0 || text.indexOf('未通过') >= 0) {
      return 50;
    }
    if (text.indexOf('优秀') >= 0) {
      return 95;
    }
    if (text.indexOf('良好') >= 0) {
      return 85;
    }
    if (text.indexOf('中等') >= 0) {
      return 75;
    }
    if (text.indexOf('合格') >= 0 || text.indexOf('通过') >= 0 || text.indexOf('免修') >= 0) {
      return 75;
    }
    if (text.indexOf('及格') >= 0) {
      return 65;
    }
    // 缓考 / 缺考 / 空：没有可加权分数
    if (text.indexOf('缓考') >= 0 || text.indexOf('缺考') >= 0 || text.length === 0) {
      return -1;
    }
    if (c.gradePoint > 0) {
      return c.gradePoint * 10 + 50;
    }
    return -1;
  }

  private static mergeScoreRows(courses: ScoreItem[]): ScoreItem[] {
    const out: ScoreItem[] = [];
    const idxOf: Map<string, number> = new Map<string, number>();
    for (const s of courses) {
      const base: string = s.courseName.replace(/（补考）/g, '').replace(/（重修）/g, '').trim();
      if (base.length === 0) {
        continue;
      }
      const at: number | undefined = idxOf.get(base);
      if (at === undefined) {
        idxOf.set(base, out.length);
        out.push(s);
        continue;
      }
      if (JwApi.scoreRankOf(s) > JwApi.scoreRankOf(out[at])) {
        out[at] = s;
      }
    }
    return out;
  }

  /** 成绩优劣排序分：通过优先（1000+百分制分数），未通过次之（原分），无成绩最低。
   *  与 AcademicPage.scoreRank() 同算法，供 mergeScoreRows 使用。 */
  private static scoreRankOf(s: ScoreItem): number {
    const digits: string = JwApi.scoreDigitsText(s.scoreText);
    const n: number = digits.length > 0 ? Number(digits) : -1;
    const isFail: boolean = (n >= 0 && n < 60)
      || s.scoreText.indexOf('不及格') >= 0 || s.scoreText.indexOf('不合格') >= 0;
    if (s.scoreText.trim().length > 0 && !isFail) {
      return n >= 0 ? 1000 + n : 1000;
    }
    if (isFail) {
      return n >= 0 ? n : 0;
    }
    return -1;
  }

  /** 课表课程名去重判断（合并 sjkList 时避免与 kbList 同名课程重复） */
  private static hasCourseName(list: CourseItem[], name: string): boolean {
    for (const it of list) {
      if (it.name === name) {
        return true;
      }
    }
    return false;
  }

  /**
   * 合并「同一时段、同一门课」的重复条目（课表出现两只一模一样的卡的根因）。
   *
   * 教务 `kbList` 会把一门课按**周次段拆成多条**返回：1-8 周一条、9-16 周一条，
   * 课名 / 教师 / 星期 / 节次 / 教室全部相同，只有 `zcd` 不同。
   * 而 `mapCourse` 生成的 id 是 `${name}_${teacher}_${xqj}_${jcs}` —— **不含周次**，
   * 于是两条记录 id 相同：课表格子用绝对定位叠加渲染，用户看到的就是「同一时间两门一样的课」，
   * 同时 `ForEach` 的 key 重复还会让节点被复用、内容互相覆盖（点开哪一门都可能错）。
   *
   * 合并键**必须含教室**：同一门课同一时段换教室上（实验课分批）是真事，并掉就丢信息。
   * 键里刻意不含周次/周次文本 —— 那正是要合并的维度。
   *
   * 必须在 `CourseOverlay.apply()` **之前**调用：覆盖层会生成 id 形如 `原id#ov12` 的派生条目，
   * 停课派生条目的时段可能与原课相同，先 apply 再合并会把「停掉的那一周」又并回整门课。
   */
  private static dedupeCourses(list: CourseItem[]): CourseItem[] {
    if (list.length < 2) {
      return list;
    }
    // 「同时段同名课合并」开关（课程表设置，默认开）：只影响**有固定时段**的课
    const mergeSame: boolean = DataStore.courseMergeSame();
    const map: Map<string, CourseItem> = new Map<string, CourseItem>();
    const order: string[] = [];
    let labelMerges: number = 0;
    for (let i: number = 0; i < list.length; i++) {
      const c: CourseItem = list[i];
      const key: string = JwApi.dedupeKey(c, mergeSame);
      const hit: CourseItem | undefined = map.get(key);
      if (hit === undefined) {
        map.set(key, c);
        order.push(key);
        continue;
      }
      const before: number = hit.weeks.length;
      const seen: number[] = hit.weeks.slice();
      for (let j: number = 0; j < c.weeks.length; j++) {
        if (seen.indexOf(c.weeks[j]) < 0) {
          seen.push(c.weeks[j]);
        }
      }
      if (seen.length > before) {
        seen.sort((a: number, b: number) => a - b);
        hit.weeks = seen;
        // 合并后才重算周次文案：两条周次完全一致时保留原始的「1-16周(单)」写法，
        // 否则会变成「1-15单」这种和教务原文对不上的形式
        hit.weeksText = `${CourseOverlay.weeksTextOf(seen)}周`;
      }
      // 学分/类别取「有值的那一份」：拆段返回时偶尔只有其中一条带 xf / kcxzmc
      if (hit.credit <= 0 && c.credit > 0) {
        hit.credit = c.credit;
      }
      if (hit.courseType.length === 0 && c.courseType.length > 0) {
        hit.courseType = c.courseType;
      }
      // 同时段同名课（不同教学班 / 分批实验）：把地点与教师拼成一行，而不是并掉信息
      if (mergeSame && !c.noSchedule) {
        const loc: string = JwApi.mergeLabel(hit.location, c.location);
        const tch: string = JwApi.mergeLabel(hit.teacher, c.teacher);
        if (loc !== hit.location || tch !== hit.teacher) {
          hit.location = loc;
          hit.teacher = tch;
          labelMerges++;
        }
      }
    }
    if (map.size === list.length) {
      return list;
    }
    const out: CourseItem[] = [];
    for (let i: number = 0; i < order.length; i++) {
      const it: CourseItem | undefined = map.get(order[i]);
      if (it !== undefined) {
        out.push(it);
      }
    }
    LogStore.log('课表', '去重', '合并重复',
      `${list.length} → ${out.length} 条（同名合并${mergeSame ? '开' : '关'}，地点/教师合并${labelMerges}处）`);
    return out;
  }

  /**
   * 去重键。
   *
   *  `mergeSame=false`：键里含教师 + 教室 ⇒ 只有"课名/教师/教室全等、仅周次不同"才合并
   *    （教务按周次段拆课时就是这种情况）。
   *  `mergeSame=true`：键只到「星期|起节|止节|课名」⇒ 同一时段的同名课合并成一条，
   *    教师与教室在合并分支里拼成「A / B」。
   *
   *  ⚠ 无固定时段的课（sjkList / 线上课）**不参与同名合并**：它们没有"同一时间段"
   *    这个概念，按课名并会把两门不同教师开的同名选修课合成一门。
   */
  private static dedupeKey(c: CourseItem, mergeSame: boolean): string {
    if (c.noSchedule) {
      return `ns|${(c.name ?? '').trim()}|${(c.teacher ?? '').trim()}`;
    }
    const head: string = `${c.weekday}|${c.startSection}|${c.endSection}|${(c.name ?? '').trim()}`;
    if (mergeSame) {
      return head;
    }
    return `${head}|${(c.teacher ?? '').trim()}|${(c.location ?? '').trim()}`;
  }

  /**
   * 把两个展示字段拼成一行：忽略空值、去重、用 ` / ` 连接。
   *
   * 幂等：`mergeLabel('A / B', 'B')` 返回 `'A / B'`，不会拼成 `'A / B / B'`。
   */
  private static mergeLabel(a: string, b: string): string {
    const x: string = (a ?? '').trim();
    const y: string = (b ?? '').trim();
    if (y.length === 0) {
      return x;
    }
    if (x.length === 0) {
      return y;
    }
    const parts: string[] = x.split(' / ');
    for (let i: number = 0; i < parts.length; i++) {
      if (parts[i].trim() === y) {
        return x;
      }
    }
    return `${x} / ${y}`;
  }

  /** 汇总统计（对应参考项目 updateOverallStats：学分加权绩点 + 90/80/70/60 分布）
   *  并计算南医大学业总评成绩 = CC 加权均分 × 70% + NC 加权均分 × 30%（仅初修百分制课程）。 */
  private static buildOverallStats(courses: ScoreItem[], summaryGpa: string,
    summaryCredits: number, summaryCount: number): OverallGradeStats {
    // ★ 同一门课在总评成绩表里可能同时有「正常考试」与「补考/重修」两行。
    //   改前这里按行累加：学分多算一份（补考 4 学分 → 已获得学分虚高 4），
    //   分布统计里补考行又进一次「及格」，于是「共 N 门」永远比学业页「已修 M 门」多，
    //   两页数字对不上。这里先按课程名（去补考/重修后缀）归并取最优，再统一统计。
    const rows: ScoreItem[] = JwApi.mergeScoreRows(courses);
    let totalCredits: number = 0;
    // 已获得学分（只算通过的课）：与 totalCredits（修读总学分，含挂科）分开记。
    // 改前只有 totalCredits 一个数，被当成「已修学分」直接显示 —— 挂科那几门的学分
    // 明明没拿到，却算进"已获得"，学业页的完成率也跟着虚高。
    let earnedCredits: number = 0;
    // 累计 GPA 走**必修口径**（排除任选课），与学校体检单「必修课程平均学分绩点」一致。
    // 全部课程加权会偏高 0.0x~0.1：任选课普遍给分宽松，混进来就与学校数字对不上。
    let weightedGpa: number = 0;
    let requiredCreditForGpa: number = 0;
    let excellent: number = 0;
    let good: number = 0;
    let medium: number = 0;
    let pass: number = 0;
    let failBand: number = 0;
    for (const c of rows) {
      totalCredits += c.credit;
      // 绩点：优先用服务端 jd 字段；缺失（gradePoint=0 但分数有效）时按南医大官方算法从分数换算
      // （依据教务处官网「课程及学分」kcjxf：95+→4.5 / 90→4 / 85→3.5 / 80→3 / 75→2.5 / 70→2 / 65→1.5 / 60→1 / <60→0）
      let gp: number = c.gradePoint;
      const score: number = JwApi.scoreDigits(c.scoreText);
      if (gp <= 0 && score >= 0 && c.credit > 0) {
        gp = gpaOfScore(score);
      }
      if (!JwApi.isFreeElective(c)) {
        weightedGpa += c.credit * gp;
        requiredCreditForGpa += c.credit;
      }
      // 通过判定（与 ScoreMetrics / AcademicPage 同口径）：
      //   有成绩且不是「百分制 <60」也不是「不及格/不合格」→ 通过 → 学分计入已获得。
      //   等级制（优秀/良好/合格/通过/免修/缓考）同样算通过。
      const gradeText: string = c.scoreText.replace(/\s/g, '');
      const isFailed: boolean = (score >= 0 && score < 60)
        || gradeText.indexOf('不及格') >= 0 || gradeText.indexOf('不合格') >= 0;
      if (gradeText.length > 0 && !isFailed) {
        earnedCredits += c.credit;
      }
      if (score >= 90) {
        excellent++;
      } else if (score >= 80) {
        good++;
      } else if (score >= 70) {
        medium++;
      } else if (score >= 60) {
        pass++;
      } else if (score >= 0) {
        // 0~59：以前这一档直接漏掉，分布四段之和永远小于「共 N 门」，
        // 分段条占比加起来不到 100%，挂科的课在图上看不见
        failBand++;
      }
    }
    // 官方索引页直出值优先；否则按必修口径自算
    const gpaText: string = summaryGpa.length > 0
      ? summaryGpa
      : (requiredCreditForGpa > 0 ? (weightedGpa / requiredCreditForGpa).toFixed(2) : '0.00');
    // 已获得学分：官方索引页给的 summaryCredits 优先（那是学校口径，可能含学分认定等
    // 成绩表里没有的来源），缺失时用「只算通过课程」的 earnedCredits。
    // ⚠ 绝不能再退回 totalCredits —— 那是「修读总学分」，含挂科，会让完成率虚高。
    const creditValue: number = summaryCredits > 0 ? summaryCredits : earnedCredits;
    const attemptedValue: number = totalCredits > 0 ? totalCredits : summaryCredits;
    // 学业总评走唯一口径（CC×70% + NC×30%，仅初修）。
    // ⚠ 必须传**未归并**的原始 courses：该方法自己挑初修行（见 officialScoreParts 注释），
    //   传 rows（已取最优=可能是补考行）会把初修 58 补考 62 的课两头算错。
    const parts: OfficialScoreParts = JwApi.officialScoreParts(courses);
    const coreAvg: number = parts.coreAvg;
    const ncAvg: number = parts.ncAvg;
    const overallScore: number = parts.score;
    const stats: OverallGradeStats = {
      gpa: gpaText,
      credits: creditValue.toFixed(1),
      attemptedCredits: attemptedValue.toFixed(1),
      courseCount: rows.length > 0 ? rows.length : summaryCount,
      excellent: excellent,
      good: good,
      medium: medium,
      pass: pass,
      failBand: failBand,
      coreAvg: coreAvg,
      ncAvg: ncAvg,
      overallScore: overallScore,
      coreGpa: -1,
      requiredGpa: -1,
      officialOverall: '',
      cet4: -1,
      electiveCredit: -1,
      failedCount: -1
    };
    return stats;
  }

  /** 从成绩文本提取分数（"90"→90；"优秀"/"通过"等非数字→-1） */
  /**
   * 从成绩文本取百分制分数（-1 = 没有分数）。
   *
   * ⚠ **必须支持小数**。教务的 `cj` 是 `82.4` 这种带小数的字符串，旧实现是把所有数字字符
   * 拼起来（`'82.4'` → `'824'` → 824），于是：
   *   · 成绩分布把 82.4 算进「优秀 ≥90」（824 ≥ 90）；
   *   · 学业总评的分母里混进 800 多分的假成绩；
   *   · 「不及格」判定当然也全错。
   * 现在取**第一个连续数字（允许小数点）**，`'82.4'` → 82.4，`'优秀'` → -1（交给等级折算）。
   */
  private static scoreDigits(text: string): number {
    if (text.length === 0) {
      return -1;
    }
    const direct: number = Number(text.trim());
    if (!isNaN(direct) && direct >= 0 && direct <= 100) {
      return direct;
    }
    const re: RegExp = /\d+(\.\d+)?/;
    const m: RegExpExecArray | null = re.exec(text);
    if (m === null) {
      return -1;
    }
    const n: number = Number(m[0]);
    return isNaN(n) ? -1 : n;
  }

  /** 从成绩文本提取数字字符串（"90"→"90"；"优秀"/"通过"等非数字→""）。供学业提醒等页面判断使用。 */
  static scoreDigitsText(text: string): string {
    let digits: string = '';
    let dotUsed: boolean = false;
    for (let i: number = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      // 小数点只收一个：'82.4' → '82.4'（旧实现漏掉小数点会得到 '824'）
      if (ch === '.' && digits.length > 0 && !dotUsed) {
        digits += ch;
        dotUsed = true;
        continue;
      }
      if (ch >= '0' && ch <= '9') {
        digits += ch;
      }
    }
    return digits;
  }

  /**
   * 功能浏览模式的总体成绩演示数据（覆盖**全部学期**）。
   *
   * ⚠ 必须传入 `MockData.terms()` 生成的完整 4 段学期数组，不能只传 `[JwApi.term]`：
   * `termScores()` 内部固定读 `terms[1] / terms[2] / terms[3]` 来挂三个历史学期，
   * 只给 1 个元素时取到 undefined → `terms[1].id` 直接抛 TypeError，
   * 学业页一进入就白屏（GPA 走势也依赖这里）。
   */
  private static mockOverallCourses(): ScoreItem[] {
    const out: ScoreItem[] = [];
    const scores: TermScore[] = MockData.termScores(MockData.terms(JwApi.term));
    for (const t of scores) {
      for (const it of t.items) {
        if (!JwApi.hasScoreCourse(out, it.courseName)) {
          out.push(it);
        }
      }
    }
    return out;
  }

  /** 正则取第一个数字（规避 RegExpMatchArray 结构类型：用 RegExpExecArray） */
  private static matchFirstNumber(text: string, re: RegExp): number {
    const m: RegExpExecArray | null = re.exec(text);
    if (m !== null && m[1] !== undefined) {
      const n: number = Number(m[1]);
      return isNaN(n) ? 0 : n;
    }
    return 0;
  }

  /**
   * 空闲教室查询条件（校区/楼号/场地类别）。
   * 真实入口：信息查询-查询空闲教室（cdjy），条件数据来自 cdjy_cxKxcdlb.html 页面 <select> 选项
   * （xqh_id 校区 / lh 楼号 / cdlb_id 场地类别一级）。解析失败返回空数组，页面降级为"全部"。
   */
  static async getEmptyRoomConditions(): Promise<EmptyRoomConditions> {
    const empty: EmptyRoomConditions = { campus: [], building: [], roomType: [] };
    if (JwApi.USE_MOCK) {
      // 功能浏览模式：返回固定校区/楼号/场地类别，便于演示
      return {
        campus: [
          { code: '1', name: '江宁校区' },
          { code: '2', name: '五台校区' }
        ],
        building: [
          { code: '01', name: '博学楼' },
          { code: '02', name: '明达楼' },
          { code: '03', name: '善志楼' },
          { code: '04', name: '逸夫楼' },
          { code: '05', name: '德馨楼' }
        ],
        roomType: [
          { code: '1', name: '普通教室' },
          { code: '2', name: '多媒体教室' },
          { code: '3', name: '实验室' },
          { code: '4', name: '机房' }
        ]
      };
    }
    try {
      const res: HttpResult = await HttpClient.get(
        `/jwglxt/cdjy/cdjy_cxKxcdlb.html?gnmkdm=N2155&layout=default&su=${AppState.account}`);
      const body: string = res.body;
      const parseSelect = (name: string): EmptyRoomCondition[] => {
        const out: EmptyRoomCondition[] = [];
        const m: RegExpExecArray | null = new RegExp(
          `<select[^>]*name="${name}"[^>]*>([\\s\\S]*?)</select>`).exec(body);
        if (m === null) {
          return out;
        }
        const optRe: RegExp = /<option[^>]*value="([^"]*)"[^>]*>([^<]*)<\/option>/g;
        let om: RegExpExecArray | null = null;
        while ((om = optRe.exec(m[1])) !== null) {
          const code: string = om[1];
          const text: string = om[2].trim();
          if (text.length > 0 && (code.length > 0 || text === '全部')) {
            out.push({ code: code, name: text });
          }
        }
        return out;
      };
      const campus: EmptyRoomCondition[] = parseSelect('xqh_id');
      const building: EmptyRoomCondition[] = parseSelect('lh');
      const roomType: EmptyRoomCondition[] = parseSelect('cdlb_id');
      const cond: EmptyRoomConditions = { campus: campus, building: building, roomType: roomType };
      // ⚠ 只有真解析出东西才落盘：教务改版 / 被登录页顶掉时三张表全是空数组，
      //   照写会把上一次好的条件树覆盖成空，下次离线连校区都选不出来。
      if (cond.campus.length + cond.building.length + cond.roomType.length > 0) {
        DataStore.cacheJSON(DataStore.KEY_EMPTY_COND, JSON.stringify(cond));
        return cond;
      }
      const keep: EmptyRoomConditions | null = JwApi.cachedEmptyCond();
      return keep !== null ? keep : cond;
    } catch (e) {
      const keep: EmptyRoomConditions | null = JwApi.cachedEmptyCond();
      if (keep !== null) {
        LogStore.log('空教室', '条件', '失败回退缓存', LogStore.errorOf(e as Object));
        JwApi.noteCacheFallback('rooms');
        return keep;
      }
      return empty;
    }
  }

  /** 读回缓存的条件树（离线 / 解析失败时用）；没有或无效应返回 null */
  private static cachedEmptyCond(): EmptyRoomConditions | null {
    const raw: string = DataStore.loadJSON(DataStore.KEY_EMPTY_COND);
    if (raw.length === 0) {
      return null;
    }
    try {
      const v: EmptyRoomConditions = JSON.parse(raw) as EmptyRoomConditions;
      if (v.campus.length + v.building.length + v.roomType.length === 0) {
        return null;
      }
      return v;
    } catch (e) {
      return null;
    }
  }

  /**
   * 场地二级类别（选完一级类别 cdlb_id 后联动加载）。
   * 真实接口：/jwglxt/query/query_cxEjjxcdlbList.html?sscdlb_id=xxx&cdyysfkj=1
   * 返回数组项 { CDLB_ID, CDLBMC }（大写字段）。
   */
  static async getSubRoomTypes(parentId: string): Promise<EmptyRoomCondition[]> {
    if (parentId.length === 0) {
      return [];
    }
    if (JwApi.USE_MOCK) {
      const mocks: Record<string, EmptyRoomCondition[]> = {
        '1': [{ code: '11', name: '普通小教室' }, { code: '12', name: '普通大教室' }],
        '2': [{ code: '21', name: '多媒体小教室' }, { code: '22', name: '多媒体大教室' }, { code: '23', name: '智慧教室' }],
        '3': [{ code: '31', name: '医学形态学实验室' }, { code: '32', name: '机能学实验室' }, { code: '33', name: '计算机实验室' }],
        '4': [{ code: '41', name: '公共机房' }, { code: '42', name: '专业机房' }],
        '5': [{ code: '51', name: '大型报告厅' }, { code: '52', name: '中型报告厅' }]
      };
      const list: EmptyRoomCondition[] = mocks[parentId];
      return list !== undefined ? list : [];
    }
    try {
      const res: HttpResult = await HttpClient.postForm('/jwglxt/query/query_cxEjjxcdlbList.html', {
        'sscdlb_id': parentId,
        'cdyysfkj': '1'
      });
      const out: EmptyRoomCondition[] = [];
      const root: ESObject = JSON.parse(res.body);
      if (Array.isArray(root)) {
        for (let i: number = 0; i < root.length; i++) {
          const row: ESObject = root[i] as ESObject;
          const code: string = String(row['CDLB_ID'] ?? row['cdlb_id'] ?? '');
          const name: string = String(row['CDLBMC'] ?? row['cdlbmc'] ?? '');
          if (code.length > 0 && name.length > 0) {
            out.push({ code: code, name: name });
          }
        }
      }
      return out;
    } catch (e) {
      return [];
    }
  }

  /** 功能浏览模式用的模拟空闲教室 */
  private static buildMockEmptyRooms(p: EmptyRoomQueryParams): EmptyRoomItem[] {
    const name: string = p.roomName.length > 0 ? p.roomName : '';
    const out: EmptyRoomItem[] = [];
    const buildings: string[] = ['博学楼', '明达楼', '善志楼', '逸夫楼'];
    const roomNames: string[] = ['101', '102', '201', '202', '301', '305', '401', '408', '502', '506'];
    for (let i: number = 0; i < roomNames.length; i++) {
      const b: string = buildings[i % buildings.length];
      const r: string = roomNames[i];
      out.push({
        cdbh: `${b.charAt(0)}${r}`,
        cdmc: `${b} ${r}室`,
        xqmc: '江宁校区',
        jxlmc: b,
        lch: `${1 + Math.floor(i / 3)}`,
        cdlbmc: i % 3 === 0 ? '多媒体教室' : (i % 3 === 1 ? '普通教室' : '实验室'),
        cdejlbmc: i % 3 === 0 ? '多媒体小教室' : (i % 3 === 1 ? '普通小教室' : '医学形态学实验室'),
        sjzws: `${40 + (i % 5) * 20}`,
        sybmmc: i % 2 === 0 ? '教务处' : '学院',
        sybj: '',
        bz: '',
        sfkfy: '1',
        time: JwApi.buildEmptyRoomTimeText(p)
      });
    }
    if (name.length > 0) {
      return out.filter((item) => item.cdmc.indexOf(name) >= 0 || item.cdbh.indexOf(name) >= 0);
    }
    return out;
  }


  /**
   * 空闲教室查询（网页版"查询"）：走 cdjy_cxKxcdlb.html?doType=query 分页拉 JSON。
   * 2026-10 抓包实测：本校导出方案 JW_N2155_CXKXJS 服务端异常（exportInitDcpz 返回空、
   * exportConfig 返回错误兜底页、最终导出抛"系统运行异常"），导出拿不到 xlsx。
   * 但查询接口是好的：totalResult=481，按 queryModel.showCount/currentPage 分页拉全量，
   * 本地生成表格。字段：cdbh(带\t前缀需trim)/cdmc/cdlbmc/xqmc/jxlmc/lch/zws/cdejlbmc/
   * sydxmc/sybj/bz/sfkjy。
   */
  static async queryEmptyRooms(p: EmptyRoomQueryParams): Promise<EmptyRoomResult> {
    const emptyResult: EmptyRoomResult = { rooms: [], message: '' };
    if (JwApi.USE_MOCK) {
      const mockResult: EmptyRoomResult = { rooms: JwApi.buildMockEmptyRooms(p), message: '' };
      return JwApi.delay(mockResult, 300);
    }
    // 查询接口用桌面浏览器请求头（移动端 UA 曾触发网关异常）
    const browserHeader: Record<string, string> = {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      'Accept': 'application/json, text/javascript, */*; q=0.01',
      'X-Requested-With': 'XMLHttpRequest',
      'Referer': `https://jwpt.njmu.edu.cn/jwglxt/cdjy/cdjy_cxKxcdlb.html?gnmkdm=N2155&layout=default&su=${AppState.account}`
    };
    const tparts: string[] = p.termId.split('-');
    const xnm: string = tparts.length >= 3 ? tparts[0] : '';
    const xqm: string = JwApi.xqmOf(p.termId);
    const zcd: number = p.weeks.reduce((s: number, w: number) => s + Math.pow(2, Math.max(0, w - 1)), 0);
    const jcd: number = p.sections.reduce((s: number, n: number) => s + Math.pow(2, Math.max(0, n - 1)), 0);
    const out: EmptyRoomItem[] = [];
    const pageSize: number = 100;
    /** 当前查询条件签名 + 人读摘要（缓存与离线提示都用它们） */
    const sig: string = JwApi.emptyRoomsSig(p);
    const condText: string = JwApi.emptyRoomsCondText(p);
    try {
      // 分页循环拉全量（服务端 totalResult 可能 >100，showCount 上限由服务端决定，逐页累加）
      for (let page: number = 1; page <= 60; page++) {
        const form: Record<string, string> = {
          'xqh_id': p.campus, 'xnm': xnm, 'xqm': xqm,
          'cdlb_id': p.roomType, 'cdejlb_id': p.roomSubType,
          'qszws': p.seatMin, 'jszws': p.seatMax, 'cdmc': p.roomName,
          'lh': p.building, 'jyfs': '0', 'cdjylx': '', 'sfbhkc': '',
          'zcd': `${zcd}`, 'xqj': p.weekdays.join(','), 'jcd': `${jcd}`,
          '_search': 'false', 'nd': `${Date.now()}`,
          'queryModel.showCount': `${pageSize}`,
          'queryModel.currentPage': `${page}`,
          'queryModel.sortName': 'cdbh',
          'queryModel.sortOrder': 'asc',
          'time': '0'
        };
        const res: HttpResult = await HttpClient.postFormExtra(
          '/jwglxt/cdjy/cdjy_cxKxcdlb.html?doType=query&gnmkdm=N2155', form, browserHeader);
        if (res.code !== 200) {
          const fb: EmptyRoomResult | null = JwApi.cachedEmptyRooms(sig, condText);
          if (fb !== null) {
            return fb;
          }
          emptyResult.message = `查询失败(code=${res.code})，请检查网络后重试`;
          return emptyResult;
        }
        let root: ESObject;
        try {
          root = JSON.parse(res.body);
        } catch (e) {
          // 返回非 JSON（登录失效/错误页）
          const fb: EmptyRoomResult | null = JwApi.cachedEmptyRooms(sig, condText);
          if (fb !== null) {
            return fb;
          }
          if (res.body.indexOf('login_slogin') >= 0 || res.body.indexOf('登录') >= 0) {
            emptyResult.message = '登录会话已失效，请到"我的-网页版教务系统"重新登录后再试';
          } else {
            emptyResult.message = '查询返回数据格式异常，请稍后重试';
          }
          return emptyResult;
        }
        const items: ESObject[] = (root['items'] as ESObject[]) ?? [];
        const timeText: string = JwApi.buildEmptyRoomTimeText(p);
        for (let i = 0; i < items.length; i++) {
          const row: ESObject = items[i];
          const str = (v: Object | undefined): string => (v === undefined || v === null) ? '' : String(v);
          out.push({
            cdbh: str(row['cdbh']).replace(/^\s+/, ''),
            cdmc: str(row['cdmc']),
            xqmc: str(row['xqmc']),
            jxlmc: str(row['jxlmc']),
            lch: str(row['lch']),
            cdlbmc: str(row['cdlbmc']),
            cdejlbmc: str(row['cdejlbmc']),
            sjzws: str(row['zws']),
            sybmmc: str(row['sydxmc']),
            sybj: str(row['sybj']),
            bz: str(row['bz']),
            sfkfy: str(row['sfkjy']),
            time: timeText
          });
        }
        // 本页不足一页 → 已拉完
        if (items.length < pageSize) {
          break;
        }
      }
      if (out.length === 0) {
        emptyResult.message = '该条件下暂无可用的空闲教室，可尝试调整条件';
        return emptyResult;
      }
      emptyResult.rooms = out;
      // 只有真查到东西才落盘：空结果照写会把上次那份好结果覆盖成"没有教室"
      const box: EmptyRoomCacheBox = { sig: sig, cond: condText, at: DateUtil.stamp(new Date()), rooms: out };
      DataStore.cacheJSON(DataStore.KEY_EMPTY_ROOMS, JSON.stringify(box));
      LogStore.logNet('空教室', '查询', T('成功'),
        { method: 'POST', url: '/jwglxt/cdjy/cdjy_cxKxcdlb.html?doType=query', status: '200', detail: `${out.length}间` });
      return emptyResult;
    } catch (e) {
      const fb: EmptyRoomResult | null = JwApi.cachedEmptyRooms(sig, condText);
      if (fb !== null) {
        LogStore.log('空教室', '查询', '失败回退缓存', LogStore.errorOf(e as Object));
        JwApi.noteCacheFallback('rooms');
        return fb;
      }
      emptyResult.message = '查询异常，请检查网络后重试';
      return emptyResult;
    }
  }

  /** 空闲教室查询条件签名（离线时可判断缓存是否就是当前这组条件） */
  private static emptyRoomsSig(p: EmptyRoomQueryParams): string {
    return `${p.termId}|${p.campus}|${p.building}|${p.roomType}|${p.roomSubType}`
      + `|${p.weeks.join(',')}|${p.weekdays.join(',')}|${p.sections.join(',')}`
      + `|${p.seatMin}|${p.seatMax}|${(p.roomName ?? '').trim()}`;
  }

  /** 条件摘要（离线提示里告诉用户这份缓存是"什么条件下"查的） */
  private static emptyRoomsCondText(p: EmptyRoomQueryParams): string {
    const parts: string[] = [];
    parts.push(T('第{0}周', p.weeks.join('/')));
    parts.push(T('周{0}', p.weekdays.join('/')));
    parts.push(T('第{0}节', p.sections.join('/')));
    if ((p.roomName ?? '').length > 0) {
      parts.push(p.roomName);
    }
    return parts.join(' ');
  }

  /**
   * 离线回退：返回上次成功查询的空闲教室。
   *
   * 签名一致 ⇒ 就是这组条件的结果，可直接当查询结果展示；
   * 签名不同 ⇒ 只当"上次查过什么"回看，提示语必须写明条件与时间，不能冒充本次结果。
   */
  private static cachedEmptyRooms(sig: string, condText: string): EmptyRoomResult | null {
    const raw: string = DataStore.loadJSON(DataStore.KEY_EMPTY_ROOMS);
    if (raw.length === 0) {
      return null;
    }
    let box: EmptyRoomCacheBox;
    try {
      box = JSON.parse(raw) as EmptyRoomCacheBox;
    } catch (e) {
      return null;
    }
    if (box.rooms === undefined || box.rooms === null || box.rooms.length === 0) {
      return null;
    }
    const head: string = box.sig === sig
      ? T('离线：显示 {0} 缓存的查询结果', box.at)
      : T('离线：显示 {0} 缓存的查询结果（条件：{1}）', box.at, box.cond);
    return { rooms: box.rooms, message: head };
  }

  /** 构造空闲教室时间描述（多选周次/星期/节次） */
  private static buildEmptyRoomTimeText(p: EmptyRoomQueryParams): string {
    const weeksStr: string = p.weeks.length > 0 ? p.weeks.map((w: number) => `${w}`).join('、') : '-';
    const weekDaysStr: string = p.weekdays.length > 0
      ? p.weekdays.map((w: number) => Const.WEEK_LABELS[w - 1]).join('、')
      : '-';
    const sectionsStr: string = p.sections.length > 0
      ? (p.sections.length === 1
          ? `${p.sections[0]}`
          : `${Math.min(...p.sections)}-${Math.max(...p.sections)}`)
      : '-';
    return `第 ${weeksStr} 周 ${weekDaysStr} 第 ${sectionsStr} 节`;
  }
}
