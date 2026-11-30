#!/bin/bash
# 一键生成可发给别人的分发压缩包（含 IPAHelper.app + 首次打开解除拦截脚本 + 1-2-3 使用说明）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$(dirname "$ROOT")"
APP="$ROOT/IPAHelper.app"
DIST_STAGE="$ROOT/Build/.dist_stage"
DIST_FOLDER="$DIST_STAGE/IPAHelper-分发包"
DIST_ZIP="$OUT_DIR/IPAHelper-分发包.zip"
APP_ZIP="$OUT_DIR/IPAHelper.app.zip"

if [ ! -d "$APP" ]; then
    bash "$ROOT/build.sh"
fi

echo "==> 准备分发目录"
rm -rf "$DIST_STAGE"
mkdir -p "$DIST_FOLDER"
ditto "$APP" "$DIST_FOLDER/IPAHelper.app"

cat > "$DIST_FOLDER/首次打开点我（解除macOS安全拦截）.command" <<'EOF'
#!/bin/bash
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$DIR/IPAHelper.app"
echo "正在解除 macOS 隔离属性并启动 IPAHelper..."
xattr -cr "$APP"
open "$APP"
echo "已启动 IPAHelper.app，可以关闭此终端窗口。"
EOF
chmod +x "$DIST_FOLDER/首次打开点我（解除macOS安全拦截）.command"

cat > "$DIST_FOLDER/使用说明（1-2-3步）.txt" <<'EOF'
IPAHelper 一键全权限砸壳助手（macOS Apple Silicon M 芯片专用）
==========================================================

本软件已内置全部所需组件（USB 转发、手机端解密服务、App Store 下载引擎），
电脑端无需安装 Python / Homebrew / Xcode 命令行工具，双击即用。

【首次打开】
如果双击 IPAHelper.app 提示「已损坏」或「无法验证开发者」：
请直接双击同目录下的「首次打开点我（解除macOS安全拦截）.command」（或拖进「应用程序」后在终端运行 xattr -cr /Applications/IPAHelper.app）。

【使用前按软件内「设备与初始化」1 → 2 → 3 顺序操作】

步骤 1：手机装 OpenSSH 并连 USB / SSH
  - 手机需处于越狱状态（如 Dopamine / palera1n 无根越狱）
  - 在手机 Sileo 搜索并安装「OpenSSH」（唯一需要手动装的手机插件）
  - 用数据线连接手机与 Mac，解锁手机并点「信任此电脑」
  - 在软件里点「① 检测并自动连接 USB」，填好 SSH 用户名（mobile 或 root）与密码（越狱时设置的密码或默认 alpine），点「保存并测试 SSH」看到绿勾即可

步骤 2：一键安装手机端砸壳服务（unfaird）
  - 点「② 一键安装手机端服务」，软件自动推送并启动服务（每台手机只需安装一次；解密时手机建议保持 16GB 以上剩余空间）

步骤 3：登录 Apple ID（用于下载未安装的 App）
  - 点「③ 打开终端登录 Apple ID」，按提示输入邮箱、密码和 6 位验证码（推荐美区账号，软件默认美区）
  - 如果只在手机 App Store 手动装好 App 再提取砸壳，本步可跳过

完成上述步骤后，切回「工作台」即可搜索应用（默认美区）或输入 Bundle ID 一键下载并砸壳，成品保存在 ~/Downloads/IPAHelper-Decrypted/。
EOF

echo "==> 生成 $DIST_ZIP"
rm -f "$DIST_ZIP"
(cd "$DIST_STAGE" && /usr/bin/ditto -c -k --sequesterRsrc --keepParent "IPAHelper-分发包" "$DIST_ZIP")

echo "==> 同步更新 $APP_ZIP"
rm -f "$APP_ZIP"
(cd "$ROOT" && /usr/bin/ditto -c -k --sequesterRsrc --keepParent "IPAHelper.app" "$APP_ZIP")

rm -rf "$DIST_STAGE"
ls -lh "$DIST_ZIP" "$APP_ZIP"
echo "==> 分发包已就绪"
