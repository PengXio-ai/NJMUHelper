/**
 * 通知公告数据模型（教务 jwpt + 学校官网 + 学工处 + 科研院 四源合并后的统一形态）
 *
 * 为什么用 class 而不是 interface：ArkTS 不允许给实例动态挂属性，
 * 「来源角标」「是否置顶」这些字段必须在类体里声明好并给初值，否则运行到这里直接报错。
 * class 同时给 ForEach 提供了稳定的默认值，避免 undefined 参与渲染。
 */
import { SiteBlock } from '../api/SiteHTML';

/** 一条合并后的通知 */
export class NoticeCardItem {
  /** 去重键：教务 'jw:<xwbh>' / 博达 '<source>:a<articleId>' / 其他 '<source>:<hash>' */
  id: string = '';
  /** 'jw' | 'njmu' | 'pgy' | 'kjc' */
  sourceKey: string = 'njmu';
  /** 展示用来源名：教务处 / 学校官网 / 学工处 / 科研院 */
  sourceName: string = '';
  /** 角标短名：教务 / 学校 / 学工 / 科研 */
  badge: string = '';
  title: string = '';
  /** yyyy-MM-dd（缺失时用博达 URL 里的 /YYYY/MMDD/ 兜底，仍缺则为空串） */
  date: string = '';
  /** 原文地址：教务为详情接口地址，其余为网页地址 */
  url: string = '';
  /** 仅教务有：32 位 xwbh 主键 */
  xwbh: string = '';
  /** 列表摘要（教务取 fbnr 文本，博达取列表页摘要，没有就是空串） */
  summary: string = '';
  /** 置顶（仅教务有 sfzd） */
  isTop: boolean = false;
  /** 未读（仅教务有 sfyd="0"） */
  isUnread: boolean = false;
  /** 附加信息：发布人 / 有附件 等，展示在摘要位 */
  extra: string = '';
  /** 同日期时的排序优先级（教务 0 < 学校 1 < 学工 2 < 科研 3） */
  priority: number = 9;
  /** 是否有附件（仅教务，用于角标） */
  hasFile: boolean = false;
}

/** 教务通知附件 */
export class NoticeFile {
  /** 已 decodeURIComponent 的文件名 */
  name: string = '';
  /** 绝对地址（下载必须带会话 Cookie） */
  url: string = '';
}

/** 教务通知详情 */
export class NoticeDetail {
  xwbh: string = '';
  title: string = '';
  /** 发布人：**整段可能缺失**，为空时页面不渲染这一项 */
  publisher: string = '';
  /** yyyy-MM-dd HH:mm:ss */
  publishTime: string = '';
  /** 浏览人数 */
  views: string = '';
  /** 纯文本正文 */
  text: string = '';
  /** 结构化块（段落 / 图片），原生 Text + Image 渲染 */
  blocks: SiteBlock[] = [];
  files: NoticeFile[] = [];
  /** 解析完成时间（毫秒） */
  at: number = 0;
}

/** 教务通知一页 */
export interface NoticePageData {
  page: number;
  totalPage: number;
  total: number;
  items: NoticeCardItem[];
}
