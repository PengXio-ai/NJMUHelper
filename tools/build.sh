#!/bin/bash
# 双端构建脚本（华为版 / 开源鸿蒙版，release / debug / app）
#
#   bash tools/build.sh hw rel      ← 发布用（产出 .hap，装机/站点点下载用）
#   bash tools/build.sh oh rel
#   bash tools/build.sh hw debug
#   bash tools/build.sh oh debug
#   bash tools/build.sh hw app      ← 华为应用市场（AGC）上架/邀测用，产出 .app
#                                       （内部转交 tools/build-app.sh，绕开 packing_tool 缺陷）
#
# ⚠ .hap 与 .app 是两种东西，别混：
#   .hap = 单模块安装包，hdc install 装到手机用，站点下载链接给用户装的就是它；
#   .app = 应用市场的发布包（内含 hap + 签名清单），**AGC 上传只认 .app**。
#   拿 .hap 去 AGC 上传会直接被包合法性检测拦下。
#
# 三条硬约束（缺一必失败，见 STRUCTURE.md）：
#   1. 必须 unset NODE_OPTIONS —— 沙箱的 node 垫片把 hvigor 的覆盖写当成删除送进回收站，
#      回收站堆到 3 万+ 后 SignHap 报 00308018 Too many trash name conflicts（前面步骤全绿，只最后一步挂）
#   2. 必须用 SDK 自带 node —— 系统 node 24 跑 hvigor 必崩
#      Fatal error: Check failed: 12 == (*__errno_location())
#   3. 必须设 DEVECO_SDK_HOME —— 否则 5 秒内报 00303217
#
# 改过 AppScope/app.json5 后 SignHap 仍失败 → 先删 entry/build/default/outputs 再构建。

set -o pipefail
unset NODE_OPTIONS

SDK_HOME=/data/service/hnp/hmos-clt.org/hmos-clt_1.0.0
export DEVECO_SDK_HOME=$SDK_HOME/sdk
export NODE_HOME=$SDK_HOME/node
export PATH=$NODE_HOME/bin:$PATH
HVIGOR=$SDK_HOME/hvigor/bin/hvigorw.js

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FLAVOR="${1:-hw}"
MODE="${2:-rel}"

case "$FLAVOR" in
  hw) APP_DIR="$ROOT/app/harmonyos" ;;
  oh) APP_DIR="$ROOT/app/openharmony" ;;
  *)  echo "未知目标：$FLAVOR（可选 hw / oh）"; exit 2 ;;
esac

# TASK 只有两个值：assembleHap（装机包）/ assembleApp（应用市场发布包）
# ⚠ 两者的 hvigor **mode 不同**，混用会报 00306054 "Task was not found"：
#   assembleHap → --mode module（单模块）
#   assembleApp → --mode project（工程级，它要把所有模块打进一个 .app）
TASK=assembleHap
MODE_ARG=module
EXTRA=()
case "$MODE" in
  rel|release)
    EXTRA=(-p buildMode=release)
    ;;
  debug|"")
    ;;
  app)
    # AGC 上架/邀测：必须是 release 构建 + .app 产物
    # ⚠ 不走 hvigor 的 assembleApp —— 它的 PackageApp 调 ohos_packing_tool 做 hap 校验，
    #   会稳定报 10016006 Check hap info is invalid（详见 tools/build-app.sh 顶部说明）。
    #   改为：先出 release hap，再由 build-app.sh 组装 + 签名成 .app。
    if [ "$FLAVOR" = "oh" ]; then
      echo "!! .app 只用于华为应用市场，开源鸿蒙版没有对应渠道，请改用 rel"
      exit 2
    fi
    exec bash "$ROOT/tools/build-app.sh"
    ;;
  *) echo "未知模式：$MODE（可选 rel / debug / app）"; exit 2 ;;
esac

echo ">>> 构建 $FLAVOR / $MODE  ($TASK, --mode $MODE_ARG)"
echo ">>> $APP_DIR"
cd "$APP_DIR" || exit 1

node "$HVIGOR" --mode "$MODE_ARG" -p product=default "${EXTRA[@]}" "$TASK" --no-daemon 2>&1 | tail -50
STATUS=$?

if [ $STATUS -ne 0 ]; then
  exit $STATUS
fi

# 构建成功后把产物位置打出来，省得每次去翻 build 目录
if [ "$TASK" = "assembleApp" ]; then
  echo
  echo ">>> 产物（.app 上传 AGC 用这个）："
  find "$APP_DIR/entry/build" -name "*.app" -newermt "-20 minutes" 2>/dev/null | while read -r f; do
    echo "    $f  ($(du -h "$f" | cut -f1))"
  done
else
  echo
  echo ">>> 产物（.hap 装机/站点点下载用这个）："
  find "$APP_DIR/entry/build" -name "*-signed.hap" -newermt "-20 minutes" 2>/dev/null | while read -r f; do
    echo "    $f  ($(du -h "$f" | cut -f1))"
  done
fi
