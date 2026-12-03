# 南依助手 · 开源鸿蒙（OpenHarmony）版

独立工程，版本 `2.10.63-oh`，与华为版 `harmonyos/`（2.10.63）同源；无 HMS 依赖，
用纯 OpenHarmony SDK 26.0.x 构建。手机 / 平板 / 2in1 / 智慧屏适配，`deviceTypes` 用 `default` 而非 `phone`。

## 构建

```bash
cd openharmony
# DevEco Studio 打开本目录 → ohpm 同步 → Project Structure 生成签名
hvigorw assembleHap --mode module -p product=default
```

关键点：`runtimeOS: "OpenHarmony"`、`minAPIVersion: 26`（**纯整数**，9 位编码会被 OH 安装器拒绝，
错误码 8519719）。仓库不含签名材料，需自行配置。

## 与华为版的差异

华为专有能力按「同名同接口 + 空实现」降级，其余文件与华为版逐字节同源：

| 文件 | 华为版能力 | 开鸿版做法 |
| --- | --- | --- |
| `common/oh/RcpCompat.ets` | `@hms.collaboration.rcp` 网络会话 | 同名替身，Cookie 由 CasApi 自管 |
| `common/oh/LiveViewCompat.ets` | `@kit.LiveViewKit` 实况窗 | 写入口抛错 ⇒ 自动降级常驻通知 |
| `common/oh/AppGalleryCompat.ets` | `@kit.AppGalleryKit` 隐私托管 | 恒抛错 ⇒ 回落自建协议页 |
| `common/oh/UiMaterialCompat.ets` | HDS 材质 | 自绘顶替 |
| `common/PushToken.ets` | `@kit.PushKit` 取 token | 空实现，恒返回空串 |
| `view/common/AgentEntry.ets` | `@kit.AgentFrameworkKit` 拉起小艺 | 零尺寸占位，点击落外层兜底 |

`ets/agent/`、`ets/insightintents/` 与两份 `*_intent.json` 属华为专有，**整块不进开鸿树**。
`module.json5` / `form_config.json` 为按开鸿规范单独维护（`deviceTypes`、无 ACL 权限、无 `standby` 字段），
`tools/sync-oh.py` 的 KEEP_AS_IS 会保护它们不被华为版覆盖。

## 下载

华为 HarmonyOS NEXT 版已在 AppGallery 上架，见仓库根目录 README。
