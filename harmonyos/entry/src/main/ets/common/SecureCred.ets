/**
 * SecureCred —— 账号密码的加密落盘（系统密钥库 Asset）
 *
 * ── 为什么要有它 ──────────────────────────────────────────────────────
 * 改前密码存在 `DataStore.KEY_AUTO_PWD`，编码方式 `XOR 0x5A + base64`
 * （见 `DataStore.encodePwd`）—— 那是**混淆**，不是加密：密钥硬编码在
 * 同一个 APK 里，任何人拿到设备镜像都能一行代码还原。而这份密码是本应用
 * 唯一能滚 CASTGC 14 天窗口的凭据（见 `common/CastgcKeeper.ets`），等于
 * 「账号密码以可逆明文落盘」。这里换到 `@ohos.security.asset`：
 * 密钥由系统 TEE / 密钥库托管，应用只拿到"别名 + 密文句柄"，卸载即销毁。
 *
 * ── 为什么要有内存镜像（这是本文件最容易踩的坑）────────────────────
 * `asset` 的 API **全是 Promise**，但密码的 8 个调用点全是**同步**读：
 *   `CasApi:704/928`、`JwApi:723`、`SessionWarmup:198/259`、
 *   `LoginView:163`、`LibraryPage:289`、`Index:216`
 * 把调用点全改成 async 会波及登录链路的时序（风控敏感）。所以这里做
 * **内存镜像**：`prime()` 在冷启动 `await` 一次把密码读进内存，
 * `pwdSync()` 之后全部走内存 Map 查找。
 *
 * ⚠ 硬约束：`prime()` **必须在首帧任何同步读之前完成**。漏 await 的后果是
 *   所有自动登录拿到空密码 → 表现为「突然全都不能自动登录，但也不报错」，
 *   极难定位。接入点固定在 `EntryAbility.onCreate` 的 `DataStore.init` 之后。
 *
 * ── 降级 ─────────────────────────────────────────────────────────────
 * `asset.add` 在部分设备/模拟器上会抛 801（不支持）。此时**不能崩**，
 * 回落原来那套 XOR 编码，并在 `KEY_PWD_STORE` 记下实际用的实现，
 * 免得下次启动又白试一遍。
 */
import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { DataStore } from './DataStore';
import { LogStore } from './LogStore';

/** 密钥库里的别名（固定串，换账号只是覆盖同一个 asset） */
const ALIAS: string = 'njmu_helper_auto_pwd';
/** 实际生效的存储实现：'asset' = 系统密钥库 / 'plain' = 降级回 DataStore */
const KEY_PWD_STORE: string = 'pwd_store_impl';
/** Asset 错误码：别名不存在（首次安装 / 已清除） */
const ERR_NOT_FOUND: number = 24000002;
/** Asset 错误码：设备不支持（降级信号） */
const ERR_NOT_SUPPORTED: number = 801;

export class SecureCred {
  /** 内存镜像：唯一被同步读取的副本 */
  private static memo: string = '';
  /** 是否已 prime 过（区分「还没读」与「读了确实是空」） */
  private static primed: boolean = false;
  /** prime 进行中的单飞句柄 */
  private static inflight: Promise<void> | null = null;
  /** 是否可用密钥库（false 时全部走降级实现） */
  private static usable: boolean = true;

  private static utf8(s: string): Uint8Array {
    const helper: util.TextEncoder = new util.TextEncoder();
    // 注意：不能用 encodeIntoUint8Array —— 它返回 EncodeIntoUint8ArrayInfo（{read,written}），
    // 不是字节数组；asset 的 Tag.SECRET 要的是 Uint8Array。
    return helper.encodeInto(s);
  }

  private static fromUtf8(buf: Uint8Array): string {
    const helper: util.TextDecoder = util.TextDecoder.create('utf-8');
    return helper.decodeToString(buf);
  }

  /**
   * 冷启动预热：把密码读进内存镜像（并顺带完成老数据迁移）。
   *
   * 幂等、单飞、绝不抛异常 —— 启动链路上任何一处崩都不该阻塞进主页。
   * 必须在 `DataStore.init` 之后、任何 `pwdSync()` 之前 await。
   */
  static prime(): Promise<void> {
    if (SecureCred.primed) {
      return Promise.resolve();
    }
    if (SecureCred.inflight !== null) {
      return SecureCred.inflight;
    }
    const task: Promise<void> = SecureCred.primeBody()
      .catch((e: Object): void => {
        LogStore.log('凭据', '密钥库', '预热异常', LogStore.errorOf(e));
      })
      .then((): void => {
        SecureCred.primed = true;
        SecureCred.inflight = null;
      });
    SecureCred.inflight = task;
    return task;
  }

  private static async primeBody(): Promise<void> {
    // ── 1) 先试密钥库 ──
    if (DataStore.get(KEY_PWD_STORE) !== 'plain') {
      try {
        const got: string = await SecureCred.readAsset();
        if (got.length > 0) {
          SecureCred.memo = got;
          DataStore.put(KEY_PWD_STORE, 'asset');
          // 迁移已完成：清掉老键，避免同一份密码在设备上留两个副本
          if (DataStore.get(DataStore.KEY_AUTO_PWD).length > 0) {
            DataStore.put(DataStore.KEY_AUTO_PWD, '');
            LogStore.log('凭据', '密钥库', '迁移完成', '已清除 DataStore 中的旧密码副本');
          }
          LogStore.log('凭据', '密钥库', '就绪', `来源=asset 长度=${got.length}`);
          return;
        }
      } catch (e) {
        const code: number = Number((e as BusinessError).code ?? 0);
        if (code === ERR_NOT_SUPPORTED) {
          SecureCred.usable = false;
          DataStore.put(KEY_PWD_STORE, 'plain');
          LogStore.log('凭据', '密钥库', '不可用，降级', `code=${code}`);
        }
        // 其它错误（含 NOT_FOUND）：继续走迁移/降级，不在这里放弃
      }
    } else {
      SecureCred.usable = false;
    }

    // ── 2) 密钥库空 / 不可用：从 DataStore 老键迁移 ──
    const legacy: string = DataStore.get(DataStore.KEY_AUTO_PWD);
    if (legacy.length === 0) {
      SecureCred.memo = '';
      return;
    }
    const plain: string = DataStore.decodePwd(legacy);
    if (plain.length === 0) {
      SecureCred.memo = '';
      return;
    }
    SecureCred.memo = plain;
    if (SecureCred.usable) {
      try {
        await SecureCred.writeAsset(plain);
        DataStore.put(KEY_PWD_STORE, 'asset');
        DataStore.put(DataStore.KEY_AUTO_PWD, '');
        LogStore.log('凭据', '密钥库', '迁移完成', '老密码已迁入系统密钥库');
        return;
      } catch (e) {
        const code: number = Number((e as BusinessError).code ?? 0);
        LogStore.log('凭据', '密钥库', '迁移失败，保持降级', `code=${code}`);
        SecureCred.usable = false;
        DataStore.put(KEY_PWD_STORE, 'plain');
      }
    }
    // 降级：老键原样保留，只是读路径改从内存取
    LogStore.log('凭据', '密钥库', '降级运行', '密码仍在 DataStore（XOR 编码）');
  }

  /**
   * 同步取密码（内存镜像）。
   *
   * ⚠ 未 prime 完时的**降级回退**是必须的，不是保险：
   *   `prime()` 是异步的，而首帧就有同步读（`pages/Index.ets` 的登录痕迹判定、
   *   `LoginView` 的预填）。若此时返回空串，界面会判成「本机没有凭据」→
   *   把已登录用户送去登录页。所以未就绪时回退读老键（老键在迁移完成前一直保留）。
   */
  static pwdSync(): string {
    if (SecureCred.memo.length > 0 || SecureCred.primed) {
      return SecureCred.memo;
    }
    // 未就绪：回退老编码键（迁移是「写成功才清老键」，所以此时它一定还在）
    return DataStore.decodePwd(DataStore.get(DataStore.KEY_AUTO_PWD));
  }

  /** 等待 prime 完成（需要"确定读到最新值"的异步链路用） */
  static ready(): Promise<void> {
    return SecureCred.prime();
  }

  /** 同步取账号（账号不是敏感数据，仍走 DataStore） */
  static accountSync(): string {
    return DataStore.get(DataStore.KEY_AUTO_ACCOUNT);
  }

  /** 是否已保存可用凭据（同步；未 prime 时也能正确判断） */
  static hasCredential(): boolean {
    return SecureCred.accountSync().length > 0 && SecureCred.pwdSync().length > 0;
  }

  /** 当前实现（日志/诊断用） */
  static impl(): string {
    return SecureCred.usable ? 'asset' : 'plain';
  }

  /**
   * 保存密码。内存先行（同步可读），落盘异步（不阻塞登录流程）。
   *
   * 登录成功的瞬间必须立刻可读：后续 `SessionWarmup` / `CasApi.ensureCastgc`
   * 很可能在同一个 tick 里就来取，所以 `memo` 必须**同步**赋值。
   */
  static save(pwd: string): void {
    SecureCred.memo = pwd;
    SecureCred.primed = true;
    if (!SecureCred.usable) {
      DataStore.put(DataStore.KEY_AUTO_PWD, DataStore.encodePwd(pwd));
      return;
    }
    SecureCred.writeAsset(pwd).then((): void => {
      DataStore.put(KEY_PWD_STORE, 'asset');
      // 写成功才清老键：反过来会出现"密钥库没写进去、老值已删"→ 密码永久丢失
      DataStore.put(DataStore.KEY_AUTO_PWD, '');
    }).catch((e: Object): void => {
      const code: number = Number((e as BusinessError).code ?? 0);
      LogStore.log('凭据', '密钥库', '写入失败，降级', `code=${code}`);
      SecureCred.usable = false;
      DataStore.put(KEY_PWD_STORE, 'plain');
      DataStore.put(DataStore.KEY_AUTO_PWD, DataStore.encodePwd(pwd));
    });
  }

  /** 清除（退出登录 / 换账号）。密钥库删除失败不阻塞流程 */
  static clear(): void {
    SecureCred.memo = '';
    SecureCred.primed = true;
    DataStore.put(DataStore.KEY_AUTO_PWD, '');
    if (!SecureCred.usable) {
      return;
    }
    SecureCred.removeAsset().catch((e: Object): void => {
      LogStore.log('凭据', '密钥库', '删除失败', LogStore.errorOf(e));
    });
  }

  // ── Asset 底层三件套（add / query / remove）──

  private static async readAsset(): Promise<string> {
    const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    query.set(asset.Tag.ALIAS, SecureCred.utf8(ALIAS));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    const res: asset.AssetMap[] = await asset.query(query);
    if (res.length === 0) {
      return '';
    }
    const secret: asset.Value | undefined = res[0].get(asset.Tag.SECRET);
    if (secret === undefined || !(secret instanceof Uint8Array)) {
      return '';
    }
    return SecureCred.fromUtf8(secret as Uint8Array);
  }

  private static async writeAsset(pwd: string): Promise<void> {
    // 先删再写：asset.update 对 SECRET 的支持在部分版本上有差异，
    // 「删 + 加」是两条最稳的路径，且省掉了"值没变就不写"的分支判断
    try {
      await SecureCred.removeAsset();
    } catch (e) {
      // 不存在属正常，忽略
    }
    const attrs: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    attrs.set(asset.Tag.ALIAS, SecureCred.utf8(ALIAS));
    attrs.set(asset.Tag.SECRET, SecureCred.utf8(pwd));
    // DEVICE_FIRST_UNLOCKED：开机首次解锁后可读。
    // 不能选 WHEN_UNLOCKED —— 后台 WorkScheduler 在锁屏下跑，取不到密码就等于续期彻底失效。
    attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    await asset.add(attrs);
  }

  private static async removeAsset(): Promise<void> {
    const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    query.set(asset.Tag.ALIAS, SecureCred.utf8(ALIAS));
    try {
      await asset.remove(query);
    } catch (e) {
      const code: number = Number((e as BusinessError).code ?? 0);
      if (code === ERR_NOT_FOUND) {
        return;
      }
      throw e as Error;
    }
  }
}