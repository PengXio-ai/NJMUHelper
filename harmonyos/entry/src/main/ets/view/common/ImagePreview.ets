/**
 * 全屏图片预览层（导出图预览 / 附件里的图片预览共用）
 *
 * ── 为什么要有这一层 ──
 * 改前导出结束后直接弹系统相册保存框：用户**看不到生成了什么**就得先决定存不存，
 * 常见结果是"存了但不想存"（相册里多一张废图）或"不敢点"（不知道会不会存错）。
 * 现在流程是「生成 → 先看 → 再决定保存 / 分享」，与相册类应用的习惯一致。
 *
 * ── 实现约束 ──
 *  · 覆盖层直接放在页面根 `Stack` 的最上层（`if (this.previewPath.length > 0)`），
 *    不用 bindSheet：sheet 有拖动关闭与高度上限，长图（1080×6000）会被压成一条；
 *  · 只接 URI 不接沙箱路径：`Image` 读 `filesDir` 里的文件必须走 `fileUri.getUriFromPath`；
 *  · 保存走 `ImageExport.saveToAlbum`（零权限：系统"保存到相册"确认框 + 文档选择器降级），
 *    分享走 ShareKit 的系统分享面板 —— 两条路都不需要申请媒体库/存储权限。
 */
import { common } from '@kit.AbilityKit';
import { systemShare } from '@kit.ShareKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { T } from '../../common/I18n';
import { Notify } from '../../common/Notify';
import { LogStore } from '../../common/LogStore';
import { FileDownloader } from '../../common/FileDownloader';
import { ImageExport, ExportResult } from '../../common/ScoreImageExport';

@Component
export struct ImagePreview {
  @StorageProp('langRev') langRev: number = 0;
  // 覆盖层挂在页面根 Stack 最上层，坐标为整屏（含状态栏/导航条区域）⇒ 自己躲安全区，
  // 否则顶栏标题会被状态栏时间电量压住、底部按钮会压在导航横条上
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;
  /**
   * 系统返回键分发（键名见 `Index.onBackPress`）。
   *
   * `onBackPress` 只有 `@Entry` 组件会被回调，本层是 `@Component`，
   * 自己写这个方法**永远不会执行**。所以统一走「Index 判标志 → 自增 tick → 本层 @Watch」：
   * 没有这一层时，全屏看图按一下返回，Navigation 直接把「公告详情」整页 pop 掉，
   * 用户一次按返回丢两层导航（图没了，页面也没了）。
   */
  @StorageProp('imagePreviewBackTick') @Watch('onBackTick') backTick: number = 0;
  /** 沙箱内图片绝对路径（@Watch 见 hold()：父级换图时要换保护对象） */
  @Prop @Watch('onPathChanged') path: string = '';
  /** 标题（保存时的文件名前缀 / 分享卡片标题） */
  @Prop title: string = '';
  /** 关闭回调（父级把 path 清空即可） */
  onClose: () => void = () => {
  };

  @State private saving: boolean = false;

  /**
   * 预览期间把这张图登记为「在用」。
   *
   * 预览层只是**引用**方，不拥有文件（删不删由父级决定）；但写盘时的目录清理
   * 只按 mtime 删最旧的一张，它不知道这张正在屏幕上。少了这一步，用户一边看预览、
   * 后台一边写出新图，这张就可能被当成"最旧的"删掉 —— 表现是预览突然白屏。
   *
   * `@Prop` 会随父级改值：必须记住**当前真正登记的那一条**，否则换图后旧路径
   * 一直挂在保护名单里（同一个路径被复用时"莫名受保护"，清理就永远删不掉它）。
   */
  private heldPath: string = '';

  aboutToAppear(): void {
    this.hold(this.path);
    // 登记「全屏预览层开着」：Index.onBackPress 据此把返回键先喂给本层，而不是直接退栈
    AppStorage.setOrCreate<boolean>('imagePreviewOpen', true);
  }

  aboutToDisappear(): void {
    // 只注销，不删除：文件归父级所有，这里删了父级再用就是空路径
    ImageExport.unprotect(this.heldPath);
    this.heldPath = '';
    AppStorage.setOrCreate<boolean>('imagePreviewOpen', false);
  }

  /** 返回键：由 Index.onBackPress 自增 tick 触发（只关预览，不退出详情页） */
  private onBackTick(): void {
    this.onClose();
  }

  private hold(p: string): void {
    if (this.heldPath === p) {
      return;
    }
    if (this.heldPath.length > 0) {
      ImageExport.unprotect(this.heldPath);
    }
    this.heldPath = p;
    ImageExport.protect(p);
  }

  /** 父级换了预览对象（@Watch 回调不带旧值，靠 heldPath 记住登记过哪一条） */
  private onPathChanged(): void {
    this.hold(this.path);
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  /** 保存到相册（失败自动降级为"文档保存"选择器，见 ImageExport.saveToAlbum） */
  private async save(): Promise<void> {
    if (this.saving) {
      return;
    }
    this.saving = true;
    try {
      const r: ExportResult = await ImageExport.saveToAlbum(this.ctx(), this.path,
        this.title.length > 0 ? this.title : '学业情况');
      if (r.success) {
        Notify.ok(this.getUIContext(), r.message);
      } else if (r.message.length > 0) {
        Notify.warn(this.getUIContext(), r.message);
      }
    } catch (e) {
      Notify.fail(this.getUIContext(), T('保存'));
    } finally {
      this.saving = false;
    }
  }

  /** 系统分享面板（分享的是文件本体，不是链接） */
  private async share(): Promise<void> {
    try {
      const data: systemShare.SharedData = new systemShare.SharedData({
        utd: utd.UniformDataType.PNG,
        uri: FileDownloader.uriOf(this.path),
        title: this.title
      });
      const controller: systemShare.ShareController = new systemShare.ShareController(data);
      await controller.show(this.ctx(), {
        previewMode: systemShare.SharePreviewMode.DEFAULT,
        selectionMode: systemShare.SelectionMode.SINGLE
      });
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      LogStore.log('预览', '分享', '失败', `${err.code} ${err.message}`);
      Notify.fail(this.getUIContext(), T('分享'));
    }
  }

  /**
   * 操作按钮。`kind` 只用来区分动作（常量），**文案在体内读 this.saving** ——
   * `@Builder` 的值参数不登记响应式依赖，把 label 当参数传进来，点了"保存"也不会变"保存中…"。
   */
  @Builder
  actionChip(kind: string, primary: boolean) {
    Text(kind === 'save' ? (this.saving ? T('保存中…') : T('保存到相册')) : T('分享'))
      .fontSize(14)
      .fontWeight(FontWeight.Medium)
      .fontColor(primary ? '#0B1B2B' : '#FFFFFF')
      .textAlign(TextAlign.Center)
      .height(40)
      .layoutWeight(1)
      .borderRadius(20)
      .backgroundColor(primary ? '#FFFFFF' : 'rgba(255,255,255,0.16)')
      .onClick(() => {
        if (kind === 'save') {
          this.save();
        } else {
          this.share();
        }
      })
  }

  build() {
    Column() {
      // 顶栏：标题 + 关闭
      Row() {
        Text(this.title.length > 0 ? this.title : T('图片预览'))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Image($r('app.media.xmark'))
          .width(18)
          .height(18)
          .fillColor('#FFFFFF')
          .padding(10)
          .onClick(() => {
            this.onClose();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({
        left: 20,
        right: 10,
        top: this.getUIContext().px2vp(this.topInsetPx) + 8,
        bottom: 8
      })

      // 图片本体：contain 保证长图/宽图都不被裁（预览的目的是"看清内容"，不是填满屏幕）
      Image(FileDownloader.uriOf(this.path))
        .width('100%')
        .layoutWeight(1)
        .objectFit(ImageFit.Contain)
        .interpolation(ImageInterpolation.High)
        .draggable(false)

      // 底部操作：保存 / 分享（等宽两枚，primary 为白底）
      Row() {
        this.actionChip('save', true)
        Column().width(10)
        this.actionChip('share', false)
      }
      .width('100%')
      .padding({
        left: 20,
        right: 20,
        top: 12,
        bottom: this.getUIContext().px2vp(this.bottomInsetPx) + 16
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F20B0F12')
    // 吃掉穿透点击，避免点到下面卡片
    .onClick(() => {
    })
  }
}
