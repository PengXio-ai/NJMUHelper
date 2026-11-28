# 南依助手 · 开源鸿蒙（OpenHarmony）版

独立工程，版本 `2.10.34-oh`，与华为版 `harmonyos/`（2.10.58）功能略有差异；无 HMS 依赖，
用纯 OpenHarmony SDK 26 构建。手机 / 平板 / 2in1 / 智慧屏适配，`deviceTypes` 不含 `phone`。

## 构建

```bash
cd openharmony
# DevEco Studio 打开本目录 → ohpm 同步 → Project Structure 生成签名
hvigorw assembleHap --mode module -p product=default
```

关键点：`runtimeOS: "OpenHarmony"`、`minAPIVersion: 26`（**纯整数**，9 位编码会被 OH 安装器拒绝，
错误码 8519719）。仓库不含签名材料，需自行配置。

## 与华为版的差异

15 个文件因 HMS 依赖做了降级：毛玻璃 / 系统分享 / 预览 / 防窥 / 双模式底栏等，
其余文件与华为版一致。详见 `entry/src/main/ets/common/` 与 `view/` 的兼容层实现。

## 下载

华为 HarmonyOS NEXT 版已在 AppGallery 上架，见仓库根目录 README。
