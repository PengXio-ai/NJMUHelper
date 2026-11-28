/**
 * 附件下载（应用内直接下到本机）
 *
 * ── 为什么以前只能"网页版打开" ──
 * 教务附件走 `/jwglxt/xtgl/ftp/<96hex>?filename=xxx.xlsx`，**必须带会话 Cookie 与 Referer**
 * （见 `HttpClient.getBinary` 的注释）。用系统裸下载器拿到的是一张 302 后的登录页，
 * 存成 .xlsx 打不开；用浏览器打开又要用户自己找下载目录 —— 于是旧版干脆只给"复制链接"。
 *
 * 现在：`HttpClient.getBinary()` 发请求 → 写进应用沙箱 `filesDir/downloads/` → 交给预览层。
 * 全程不碰浏览器，也不要求存储权限（沙箱内文件属于应用自己）。
 *
 * ── 落盘策略 ──
 *  · 文件名做 **sanitize**（`/ \ : * ? " < > |` 与换行一律换 `_`）：教务下发的名字里有
 *    全角括号、空格、甚至未 decode 的 `%E4%B8%AD`，直接拼路径会 openSync 失败；
 *  · 落盘名 = **url 短哈希 + 原名**（见 `localName`）：同名不同内容的附件必须分开存，
 *    否则第二次点开的是上一次的文件（"下载成功但内容不对"）；同一 url 恒等 ⇒ 缓存仍生效；
 *  · 只保留最近 30 个文件：附件常几十 MB，不清理会一直涨。
 */
import { common } from '@kit.AbilityKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { HttpClient } from '../api/HttpClient';
import { LogStore } from './LogStore';

export class FileDownloader {
  /** 沙箱内保留的最近附件数（超出按修改时间删最旧） */
  static readonly KEEP_MAX: number = 30;

  /** 下载目录（不存在则建） */
  static dirOf(ctx: common.UIAbilityContext): string {
    const dir: string = `${ctx.filesDir}/downloads`;
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (e) {
      LogStore.log('附件', '建目录', '失败', LogStore.errorOf(e as Object));
    }
    return dir;
  }

  /**
   * 文件名净化。
   *
   * 除非法字符外还要处理两件事：
   *  · 长度：教务文件名常带整段通知标题，超过 80 字符在某些文件系统上会失败；
   *    截断时**保留扩展名**，否则预览层认不出类型；
   *  · 空名：用 `attachment` 兜底，避免落成 `downloads/` 这种目录名。
   */
  static sanitize(name: string): string {
    let s: string = name.replace(/[\\/:*?"<>|\r\n\t]/g, '_').trim();
    if (s.length === 0) {
      return 'attachment';
    }
    if (s.length > 80) {
      const dot: number = s.lastIndexOf('.');
      const ext: string = dot > 0 && s.length - dot <= 12 ? s.substring(dot) : '';
      s = s.substring(0, 80 - ext.length) + ext;
    }
    return s;
  }

  /**
   * 本地文件名 = 短哈希 + 原名。
   *
   * 为什么不直接用原名：附件名是教务下发的，**不同通知里出现同名文件很常见**
   * （「附件1.xlsx」「成绩单.pdf」）。只按名字命中缓存 ⇒ 第二次点附件会拿到上一次
   * 那份内容完全不同的文件，而且看起来"下载成功"（最难查的一类 bug）。
   * 前缀用 url 的 32 位哈希，同一 url 恒等 ⇒ 缓存仍然有效，不同 url 必然分开。
   */
  static localName(url: string, name: string): string {
    let h: number = 0;
    for (let i: number = 0; i < url.length; i++) {
      h = (Math.imul(h, 31) + url.charCodeAt(i)) | 0;
    }
    const tag: string = (h >>> 0).toString(16).padStart(8, '0');
    return `${tag}_${FileDownloader.sanitize(name)}`;
  }

  /** 该附件是否已经下过（返回本地路径，没有则空串） */
  static exists(ctx: common.UIAbilityContext, url: string, name: string): string {
    const path: string = `${FileDownloader.dirOf(ctx)}/${FileDownloader.localName(url, name)}`;
    try {
      return fileIo.accessSync(path) ? path : '';
    } catch (e) {
      return '';
    }
  }

  /**
   * 下载到沙箱并返回本地绝对路径。失败抛异常（调用方负责提示）。
   *
   * 注意：返回值是**文件系统路径**，给 `Image` / `filePreview` 用之前必须
   * 过 `fileUri.getUriFromPath()`（见 `uriOf`），否则组件读不到沙箱文件。
   */
  static async download(ctx: common.UIAbilityContext, url: string, name: string): Promise<string> {
    const buf: ArrayBuffer = await HttpClient.getBinary(url);
    const dir: string = FileDownloader.dirOf(ctx);
    const path: string = `${dir}/${FileDownloader.localName(url, name)}`;
    let file: fileIo.File | null = null;
    try {
      file = fileIo.openSync(path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(file.fd, buf);
      LogStore.log('附件', '下载', '成功', `${name} → ${FileDownloader.sizeText(buf.byteLength)}`);
    } finally {
      if (file !== null) {
        try {
          fileIo.closeSync(file);
        } catch (e) {
          // ignore
        }
      }
    }
    FileDownloader.prune(dir);
    return path;
  }

  /** 沙箱路径 → URI（Image / PreviewKit 都只认 URI） */
  static uriOf(path: string): string {
    try {
      return fileUri.getUriFromPath(path);
    } catch (e) {
      return `file://${path}`;
    }
  }

  /** 文件大小文案（B / KB / MB） */
  static sizeText(bytes: number): string {
    if (bytes < 1024) {
      return `${bytes} B`;
    }
    if (bytes < 1024 * 1024) {
      return `${(bytes / 1024).toFixed(0)} KB`;
    }
    return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
  }

  /** 本地文件大小（不存在返回 0） */
  static sizeOf(path: string): number {
    try {
      return fileIo.statSync(path).size;
    } catch (e) {
      return 0;
    }
  }

  /** 按扩展名判断是否图片（图片走应用内预览，其余交给系统文件预览） */
  static isImage(name: string): boolean {
    const n: string = name.toLowerCase();
    return n.endsWith('.jpg') || n.endsWith('.jpeg') || n.endsWith('.png')
      || n.endsWith('.webp') || n.endsWith('.gif') || n.endsWith('.bmp')
      || n.endsWith('.heic');
  }

  /** 扩展名对应的 mimeType（PreviewKit 的 openPreview 需要） */
  static mimeOf(name: string): string {
    const n: string = name.toLowerCase();
    if (n.endsWith('.pdf')) {
      return 'application/pdf';
    }
    if (n.endsWith('.doc')) {
      return 'application/msword';
    }
    if (n.endsWith('.docx')) {
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    }
    if (n.endsWith('.xls')) {
      return 'application/vnd.ms-excel';
    }
    if (n.endsWith('.xlsx')) {
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    }
    if (n.endsWith('.ppt')) {
      return 'application/vnd.ms-powerpoint';
    }
    if (n.endsWith('.pptx')) {
      return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
    }
    if (n.endsWith('.csv')) {
      return 'text/csv';
    }
    if (n.endsWith('.txt')) {
      return 'text/plain';
    }
    if (n.endsWith('.zip')) {
      return 'application/zip';
    }
    if (n.endsWith('.jpg') || n.endsWith('.jpeg')) {
      return 'image/jpeg';
    }
    if (n.endsWith('.png')) {
      return 'image/png';
    }
    if (n.endsWith('.webp')) {
      return 'image/webp';
    }
    return '*/*';
  }

  /** 清理旧附件：只留最近 KEEP_MAX 个 */
  private static prune(dir: string): void {
    try {
      const names: string[] = fileIo.listFileSync(dir);
      if (names.length <= FileDownloader.KEEP_MAX) {
        return;
      }
      const items: string[] = names.map((n: string) => `${dir}/${n}`);
      items.sort((a: string, b: string) => {
        try {
          return fileIo.statSync(a).mtime - fileIo.statSync(b).mtime;
        } catch (e) {
          return 0;
        }
      });
      const drop: number = items.length - FileDownloader.KEEP_MAX;
      for (let i: number = 0; i < drop; i++) {
        try {
          fileIo.unlinkSync(items[i]);
        } catch (e) {
          // ignore
        }
      }
    } catch (e) {
      // 目录不存在 / 读取失败：忽略
    }
  }
}
