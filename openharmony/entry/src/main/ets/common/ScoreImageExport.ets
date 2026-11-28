/**
 * ImageExport — 通用图片导出框架（成绩单 / 学业情况等共享）
 *
 * 通过对页面中已挂载、带 id 的卡片组件做快照（ComponentSnapshot.get），
 * 得到 PixelMap 后写入应用沙箱缓存目录，再通过系统"保存到相册"弹窗写入媒体库。
 *
 * 关键修正（避免"无弹出/看不到/不知道存哪"）：
 *  1. showAssetsCreationDialog 的 srcFileUris 必须是媒体库 URI，
 *     须用 fileUri.getUriFromPath(path) 转换（直接拼 file:// 字符串会导致不弹窗）；
 *  2. 弹窗授权只返回"目标媒体库 URI"，文件内容仍需自己用 fs.copyFile 写入，
 *     否则相册里是空文件/无内容；
 *  3. 保存成功后明确提示"已保存到系统相册"；用户取消/失败时给出本地路径兜底提示。
 */
import { image } from '@kit.ImageKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { componentSnapshot } from '@kit.ArkUI';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LogStore } from './LogStore';
import { PrivacyShield } from './PrivacyShield';
import { T } from './I18n';

/** 分页导出结果：path 为拼接后的本地 PNG；pages = 实际拼了几页（1 = 单页，无需说明） */
export interface ImageSize {
  width: number;
  height: number;
}

/** 导出结果：success 是否成功写入相册；path 为本地 PNG 绝对路径（供兜底提示/重新保存） */
export interface ExportResult {
  success: boolean;
  path: string;
  message: string;
}

export class ImageExport {
  /**
   * 缓存目录里最多保留多少张导出图（工坊预览会频繁重画，必须兜住）。
   *
   * 6 而不是 12：单张长图可到 30MB，12 张最坏是 360MB 的缓存 —— 对一个"只用来出图"的
   * 临时目录来说太重了（低端机会被系统判定为异常占用，甚至反过来清掉正在用的文件）。
   * 正常流程里同时存在的只有「预览 1 + 分享保留 1 + 正在写 1」，6 已经留了一倍余量；
   * 而且在用的那几张走 `protect()` 不参与计数（见 inUse），不会被这条上限挤掉。
   */
  static readonly KEEP_IMAGES: number = 6;

  /**
   * 正在被界面 / 分享面板**引用中**的路径，`pruneExports` 必须跳过。
   *
   * ── 为什么按数量清理还不够 ──
   * 清理只按 mtime 挑最旧的那几张删，它不知道"这张图正显示在预览区"或
   * "这张图刚交给分享面板、目标应用还没读完"。命中时的表现非常难查：
   *   · 预览区里那张图突然变成空白（`Image` 的源文件没了）；
   *   · 保存完长图回到预览，图没了 —— 因为保存时新写的 `studio_full` 触发了清理，
   *     而"最旧"恰恰是那张一直显示着的预览；
   *   · 分享出去空白图（文件在被读之前被删）。
   * 这些都不报错、只在日志里留一句"清理旧图"，所以必须从源头上把它们登记下来。
   *
   * 登记 / 注销由持有方负责（工坊在给 `this.path`、`shareKeep` 赋值时 protect，
   * 交给 `discard()` 时顺带 unprotect，见那里的实现）。
   */
  private static readonly inUse: Set<string> = new Set<string>();

  /** 登记一个"在用"路径（空串忽略） */
  static protect(path: string): void {
    if (path.length > 0) {
      ImageExport.inUse.add(path);
    }
  }

  /** 注销保护（一般不需要单独调：`discard()` 会顺带注销） */
  static unprotect(path: string): void {
    if (path.length > 0) {
      ImageExport.inUse.delete(path);
    }
  }

  /** 对指定 id 的组件快照并保存为 PNG，返回本地文件绝对路径（失败返回空串）。
   *  注意：仅适合高度不超过屏幕的组件；长列表请用 snapshotFromBuilder。 */
  static async snapshotToFile(context: common.UIAbilityContext,
    uiContext: UIContext, componentId: string, tag: string): Promise<string> {
    try {
      // 组件快照（组件必须已挂载在组件树，带 .id()；不可用 Visibility.Hidden，否则快照为空）
      // 套 withSnapshot：窗口隐私模式生效时会屏蔽取帧，快照会变成全黑图
      const pm: image.PixelMap = await PrivacyShield.withSnapshot<image.PixelMap>(
        () => uiContext.getComponentSnapshot().get(componentId));
      if (pm === null || pm === undefined) {
        return '';
      }
      return ImageExport.writePixelMap(context, pm, tag);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      LogStore.log('导出图片', '快照失败', '失败', err.message ?? LogStore.errorOf(e as Object));
      return '';
    }
  }

  /** 用离屏 Builder 完整渲染并快照，适合超出屏幕高度的长内容（成绩/学业全量列表）。
   *  createFromBuilder 会把 Builder 渲染到独立完整画布，不受挂载尺寸/屏幕高度限制。
   *
   *  `scale` 是导出工坊的关键：实时预览改一次参数就要重画一次，1:1 渲染 1080×6000 的长图
   *  在真机上要几百毫秒且吃内存；预览用 0.7 既能看清版式又快一档，保存/分享时再回 1:1 重出。 */
  static async snapshotFromBuilder(context: common.UIAbilityContext,
    uiContext: UIContext, builder: CustomBuilder, tag: string, scale: number = 1): Promise<string> {
    try {
      const opts: componentSnapshot.SnapshotOptions = {
        scale: scale,
        // 强制等渲染指令执行完：不等会拍到"上一帧"（改完参数预览不变的真因）
        waitUntilRenderFinished: true
      };
      const pm: image.PixelMap = await PrivacyShield.withSnapshot<image.PixelMap>(
        () => uiContext.getComponentSnapshot().createFromBuilder(builder, 0, true, opts));
      if (pm === null || pm === undefined) {
        return '';
      }
      return ImageExport.writePixelMap(context, pm, tag);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      LogStore.log('导出图片', 'Builder快照失败', '失败', err.message ?? LogStore.errorOf(e as Object));
      return '';
    }
  }

  /**
   * 读一张已落盘 PNG 的像素尺寸（读不到就返回 0×0）。
   *
   * 工坊用它来**反推安全缩放**：预览图是按已知 scale 渲出来的，
   * 由它的像素尺寸可以还原「1:1 时一共多少像素」，从而判断这张图会不会超底层上限。
   */
  static async imageSize(path: string): Promise<ImageSize> {
    if (path.length === 0) {
      return { width: 0, height: 0 };
    }
    let src: image.ImageSource | null = null;
    try {
      src = image.createImageSource(path);
      const info: image.ImageInfo = await src.getImageInfo();
      return { width: info.size.width, height: info.size.height };
    } catch (e) {
      return { width: 0, height: 0 };
    } finally {
      if (src !== null) {
        try {
          await src.release();
        } catch (e) {
          // ignore
        }
      }
    }
  }

  /**
   * 丢弃一张临时预览图（工坊每次重画都会产生一张，不删会堆在 cacheDir 里）。
   * 只删 `export_img` 目录下的文件，传空串或非法路径直接忽略。
   */
  static discard(path: string): void {
    if (path.length === 0 || path.indexOf('/export_img/') < 0) {
      return;
    }
    // 删除即解引用：不注销的话 inUse 会越积越长（路径已不存在，但集合里还留着），
    // 之后同名路径被复用（`${tag}_${Date.now()}.png` 时间戳相同）会"莫名被保护"。
    ImageExport.inUse.delete(path);
    try {
      fileIo.unlinkSync(path);
    } catch (e) {
      // 文件已被清理/正被预览占用：忽略
    }
  }

  /** PixelMap 写 PNG 落盘（snapshotToFile / snapshotFromBuilder 共用） */
  private static async writePixelMap(context: common.UIAbilityContext,
    pm: image.PixelMap, tag: string): Promise<string> {
    let file: fileIo.File | null = null;
    let packer: image.ImagePacker | null = null;
    try {
      const dir: string = `${context.cacheDir}/export_img`;
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
      const path: string = `${dir}/${tag}_${Date.now()}.png`;
      file = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      packer = image.createImagePacker();
      const opts: image.PackingOption = { format: 'image/png', quality: 100 };
      await packer.packToFile(pm, file.fd, opts);
      fileIo.closeSync(file);
      file = null;
      await packer.release();
      packer = null;
      // 导出工坊每改一次参数就重画一张预览，不清理 cacheDir 会一直涨（每次 5~30MB）
      ImageExport.pruneExports(dir, ImageExport.KEEP_IMAGES);
      LogStore.log('导出图片', '快照完成', '成功', `路径=${path}`);
      return path;
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      LogStore.log('导出图片', '写图失败', '失败', err.message ?? LogStore.errorOf(e as Object));
      return '';
    } finally {
      if (file !== null) {
        try {
          fileIo.closeSync(file);
        } catch (e) {
          // ignore
        }
      }
      if (packer !== null) {
        try {
          await packer.release();
        } catch (e) {
          // ignore
        }
      }
      // 关键：长图快照（1080×6000+）单张可达 30MB，不释放会连续导出几次即 OOM
      try {
        await pm.release();
      } catch (e) {
        // ignore
      }
    }
  }

  /**
   * 清理导出目录，只保留最近 max 个文件（按修改时间）。
   *
   * ⚠ 先把「在用」的路径摘出去再算保留数：它们在界面上/分享中，删了就是空白图。
   *   摘出去的也不计入 max —— 否则同时在用 3 张时反而会把别的图多删 3 张。
   */
  private static pruneExports(dir: string, max: number): void {
    try {
      const names: string[] = fileIo.listFileSync(dir);
      if (names.length <= max) {
        return;
      }
      const items: string[] = [];
      for (let i: number = 0; i < names.length; i++) {
        const full: string = `${dir}/${names[i]}`;
        if (!ImageExport.inUse.has(full)) {
          items.push(full);
        }
      }
      if (items.length <= max) {
        return;
      }
      items.sort((a: string, b: string) => {
        try {
          return fileIo.statSync(a).mtime - fileIo.statSync(b).mtime;
        } catch (e) {
          return 0;
        }
      });
      const drop: number = items.length - max;
      for (let i: number = 0; i < drop; i++) {
        try {
          fileIo.unlinkSync(items[i]);
        } catch (e) {
          // ignore
        }
      }
      LogStore.log('导出图片', '清理旧图', '完成', `删除${drop}张 保留${max}张`);
    } catch (e) {
      // 目录不存在/读取失败时忽略
    }
  }

  /** 一键（Builder 版）：离屏完整渲染 Builder → 写 PNG → 保存相册/文档 */
  static async exportBuilder(context: common.UIAbilityContext, uiContext: UIContext,
    builder: CustomBuilder, tag: string, title: string): Promise<ExportResult> {
    const path: string = await ImageExport.snapshotFromBuilder(context, uiContext, builder, tag);
    if (path.length === 0) {
      return { success: false, path: '', message: T('图片生成失败，请重试') };
    }
    return ImageExport.saveToAlbum(context, path, title);
  }

  /**
   * 把本地 PNG 保存到系统相册（弹系统确认框），失败/超时/不支持时降级为「文档保存」选择器，返回结果。
   *
   * ⚠ `message` 在这里就过 `T()`，不要留给调用点：本文件会被工坊、图片预览等多处复用，
   *   每个调用点再包一层总有漏的（漏了就是英文界面里弹一句中文）。`message` 同时是
   *   **中文原文 key**，词典缺项时回落成中文原文，行为与改造前一致，不会变成空白。
   */
  static async saveToAlbum(context: common.UIAbilityContext, localPath: string, title: string): Promise<ExportResult> {
    if (localPath.length === 0) {
      return { success: false, path: '', message: T('图片生成失败，请重试') };
    }
    // 1) 沙箱路径 → 媒体库可识别的 URI（关键，直接拼 file:// 会不弹窗）
    const srcUri: string = fileUri.getUriFromPath(localPath);
    const safeTitle: string = title.replace(/[\\/:*?"<>|]/g, '');
    const cfg: photoAccessHelper.PhotoCreationConfig = {
      title: safeTitle,
      fileNameExtension: 'png',
      photoType: photoAccessHelper.PhotoType.IMAGE
    };
    // 2) 弹窗授权（10s 超时：部分设备/PC 不支持该能力，await 会永不返回导致卡"生成中"）
    try {
      const helper: photoAccessHelper.PhotoAccessHelper =
        photoAccessHelper.getPhotoAccessHelper(context);
      const dialogPromise: Promise<Array<string>> = helper.showAssetsCreationDialog([srcUri], [cfg]);
      const timeoutPromise: Promise<Array<string>> = new Promise<Array<string>>((resolve: (v: Array<string>) => void) => {
        setTimeout(() => {
          resolve(new Array<string>());
        }, 10000);
      });
      const desUris: Array<string> = await Promise.race([dialogPromise, timeoutPromise]);
      if (desUris.length > 0) {
        // 3) 把文件内容写入媒体库（弹窗只给目标 URI，内容需自己 copy）
        const srcFile: fileIo.File = fileIo.openSync(localPath, fileIo.OpenMode.READ_ONLY);
        let desFile: fileIo.File | null = null;
        try {
          desFile = fileIo.openSync(desUris[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
          await fileIo.copyFile(srcFile.fd, desFile.fd);
        } finally {
          // ⚠ 两个 fd 必须都在 finally 里关。`copyFile` 在磁盘满、目标 URI 已失效时会抛，
          //   原来两行 closeSync 写在 copy 之后，一抛就被跳过 —— 每失败一次漏两个句柄，
          //   反复重试（用户最常见的动作就是"失败了再点一次"）最终耗尽进程 fd 上限，
          //   之后连写日志/读缓存都会失败，表现成"整个 App 突然到处出错"。
          try {
            fileIo.closeSync(srcFile);
          } catch (e) {
            // 已关闭/已失效：忽略
          }
          if (desFile !== null) {
            try {
              fileIo.closeSync(desFile);
            } catch (e) {
              // 同上
            }
          }
        }
        LogStore.log('导出图片', '保存相册', '成功', `标题=${title}`);
        return { success: true, path: localPath, message: T('已保存到系统相册') };
      }
      LogStore.log('导出图片', '保存相册', '跳过', '弹窗超时或取消，转文档保存');
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      LogStore.log('导出图片', '相册保存不可用', '降级', err.message ?? LogStore.errorOf(e as Object));
    }
    // 4) 降级：弹出「文档保存」选择器（所有设备都支持，用户自选保存位置，如下载目录）
    return ImageExport.saveViaDocumentPicker(localPath, title);
  }

  /** 降级方案：文档保存选择器（用户自选位置），保存成功返回 success */
  static async saveViaDocumentPicker(localPath: string, title: string): Promise<ExportResult> {
    try {
      const dp: picker.DocumentViewPicker = new picker.DocumentViewPicker();
      const opts: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      // 过滤文件名非法字符 \ / : * ? " < > | 及空白控制符
      opts.newFileNames = [`${title.replace(/[\\/:*?"<>|]/g, '')}.png`];
      const uris: Array<string> = await dp.save(opts);
      if (uris.length === 0) {
        return { success: false, path: localPath, message: T('已取消保存') };
      }
      // fd 收尾同 saveToAlbum：copy 抛出时也要关
      const srcFile: fileIo.File = fileIo.openSync(localPath, fileIo.OpenMode.READ_ONLY);
      let desFile: fileIo.File | null = null;
      try {
        desFile = fileIo.openSync(uris[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
        await fileIo.copyFile(srcFile.fd, desFile.fd);
      } finally {
        try {
          fileIo.closeSync(srcFile);
        } catch (e) {
          // 忽略
        }
        if (desFile !== null) {
          try {
            fileIo.closeSync(desFile);
          } catch (e) {
            // 忽略
          }
        }
      }
      LogStore.log('导出图片', '文档保存', '成功', `uri=${uris[0]}`);
      return { success: true, path: localPath, message: T('已保存到所选位置') };
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      LogStore.log('导出图片', '文档保存', '失败', err.message ?? LogStore.errorOf(e as Object));
      return { success: false, path: localPath, message: T('保存失败') };
    }
  }

  /** 一键：快照组件 → 写 PNG → 保存相册（组合 snapshotToFile + saveToAlbum） */
  static async exportComponent(context: common.UIAbilityContext, uiContext: UIContext,
    componentId: string, tag: string, title: string): Promise<ExportResult> {
    const path: string = await ImageExport.snapshotToFile(context, uiContext, componentId, tag);
    if (path.length === 0) {
      return { success: false, path: '', message: T('图片生成失败，请重试') };
    }
    return ImageExport.saveToAlbum(context, path, title);
  }
}
