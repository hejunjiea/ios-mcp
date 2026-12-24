#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
cd "$ROOT_DIR"

# 版本号以 control 为唯一来源，构建前同步到 MCPServer.m 与偏好设置 Info.plist。
if command -v python3 >/dev/null 2>&1; then
  python3 "$ROOT_DIR/scripts/sync_version.py"
else
  print -u2 "找不到 python3，跳过版本号同步（使用仓库中现有版本号）。"
fi

# 优先使用现代 GNU Make：Theos 只有在 MAKE_VERSION > 4.0 时才会启用并行构建，
# 系统自带的 GNU Make 3.81（Xcode）会退化为单核串行。可用 MAKE_BIN 覆盖。
if [[ -n "${MAKE_BIN:-}" ]]; then
  :
elif command -v gmake >/dev/null 2>&1; then
  MAKE_BIN="$(command -v gmake)"
else
  MAKE_BIN="$(command -v make)"
fi
if [[ -z "$MAKE_BIN" || ! -x "$MAKE_BIN" ]]; then
  print -u2 "找不到 make 或 gmake。"
  exit 1
fi
print "==> 使用 make: ${MAKE_BIN} ($("$MAKE_BIN" --version 2>/dev/null | head -1))"

# 自动定位 theos：
# - 若外部环境变量 THEOS 有效（其 makefiles 目录存在），尊重它；
# - 若未设置或指向不存在的目录（例如误设成 ~/theos），按常见安装位置探测，
#   优先 /opt/theos，其次 ~/theos、/var/theos。
# 这样不依赖某个终端是否 source 过 .zshrc，避免 common.mk 找不到。
if [[ -z "${THEOS:-}" || ! -d "${THEOS}/makefiles" ]]; then
  for candidate in /opt/theos "$HOME/theos" /var/theos; do
    if [[ -d "$candidate/makefiles" ]]; then
      export THEOS="$candidate"
      break
    fi
  done
fi
if [[ -z "${THEOS:-}" || ! -d "${THEOS}/makefiles" ]]; then
  print -u2 "找不到 theos（makefiles 目录不存在）。请设置 THEOS 为你的 theos 安装路径，例如 /opt/theos。"
  exit 1
fi
print "==> 使用 theos: ${THEOS}"

OUTPUT_DIR="${ROOT_DIR}/packages"
mkdir -p "$OUTPUT_DIR"

latest_package_after() {
  local stamp_file="$1" package
  for package in "$OUTPUT_DIR"/*.deb(.Nom); do
    if [[ "$package" -nt "$stamp_file" ]]; then
      print -r -- "$package"
      return
    fi
  done
}

choose_scheme() {
  while true; do
    print ""
    print "请选择构建方案:"
    print "  1) rootful（有根）"
    print "  2) rootless（无根）"
    print "  3) roothide（隐根）"
    read 'choice?输入编号: '

    case "$choice" in
      1|rootful|ROOTFUL)
        BUILD_SCHEME=""
        BUILD_SCHEME_LABEL="rootful"
        return
        ;;
      2|rootless|ROOTLESS)
        BUILD_SCHEME="rootless"
        BUILD_SCHEME_LABEL="rootless"
        return
        ;;
      3|roothide|ROOTHIDE)
        BUILD_SCHEME="roothide"
        BUILD_SCHEME_LABEL="roothide"
        return
        ;;
      *)
        print "无效输入，请重新选择。"
        ;;
    esac
  done
}

choose_package_type() {
  while true; do
    print ""
    print "请选择包类型:"
    print "  1) 正式包"
    print "  2) 测试包"
    read 'choice?输入编号: '

    case "$choice" in
      1|release|final)
        BUILD_ARGS=(FINALPACKAGE=1 DEBUG=0 STRIP=1)
        BUILD_TYPE_LABEL="release"
        return
        ;;
      2|debug|test)
        BUILD_ARGS=(DEBUG=1 STRIP=0)
        BUILD_TYPE_LABEL="debug"
        return
        ;;
      *)
        print "无效输入，请重新选择。"
        ;;
    esac
  done
}

choose_action() {
  INSTALL_AFTER_BUILD=0
  INCREMENTAL_BUILD=0
  while true; do
    print ""
    print "请选择构建完成后的操作:"
    print "  1) 仅生成 deb（默认）"
    print "  2) 生成 deb 并安装到设备（SSH）"
    print "  3) 仅增量生成 deb（跳过 clean，适合日常调试）"
    if ! read 'choice?输入编号 [1]: '; then
      print ""
      return
    fi
    case "${choice:-1}" in
      1) return ;;
      2) INSTALL_AFTER_BUILD=1; return ;;
      3) INCREMENTAL_BUILD=1; return ;;
      *) print "无效输入，请重新选择。" ;;
    esac
  done
}

configure_device() {
  command -v ssh >/dev/null
  command -v scp >/dev/null
  while true; do
    read 'DEVICE_HOST?设备 IP 或 SSH 主机名: '
    if [[ "$DEVICE_HOST" =~ '^[a-zA-Z0-9][a-zA-Z0-9._-]*$' ]]; then
      break
    fi
    print "请输入有效的 IPv4 地址或主机名，不要包含用户名、端口或空格。"
  done
  while true; do
    read 'DEVICE_PORT?SSH 端口 [22；USB 转发可填 2222]: '
    DEVICE_PORT="${DEVICE_PORT:-22}"
    if [[ "$DEVICE_PORT" == <-> && ${#DEVICE_PORT} -le 5 ]] &&
       (( 10#$DEVICE_PORT >= 1 && 10#$DEVICE_PORT <= 65535 )); then
      break
    fi
    print "端口必须为 1 到 65535。"
  done
  print "将使用 mobile@${DEVICE_HOST}:${DEVICE_PORT}，通过 sudo 安装本次构建的 deb。"
  print "SSH 和 sudo 密码由终端交互输入，不保存到脚本。"
}

install_selected_package() {
  local remote_dir
  local destination="mobile@${DEVICE_HOST}"
  local ssh_options=(-p "$DEVICE_PORT" -o ConnectTimeout=10)
  remote_dir="$(ssh "${ssh_options[@]}" "$destination" 'mktemp -d /tmp/ios-mcp.XXXXXXXX' </dev/tty)" || return 1
  if [[ ! "$remote_dir" =~ '^/tmp/ios-mcp\.[a-zA-Z0-9]+$' ]]; then
    print -u2 "设备未返回有效的临时目录，停止安装。"
    return 1
  fi
  scp -P "$DEVICE_PORT" -o ConnectTimeout=10 "$BUILT_DEB" "${destination}:${remote_dir}/package.deb" </dev/tty || return 1
  print "==> 安装中；如提示 sudo 密码，请输入设备的 sudo 密码。"
  print "安装脚本可能触发 respring；本脚本不会额外重启设备或 SpringBoard。"
  if ! ssh -tt "${ssh_options[@]}" "$destination" \
      "sudo dpkg -i '${remote_dir}/package.deb' && rm -f '${remote_dir}/package.deb' && rmdir '${remote_dir}'" </dev/tty; then
    print -u2 "安装未确认成功，请检查设备状态。远端临时包可能保留在 ${remote_dir}/package.deb。"
    return 1
  fi
  print "设备安装命令已成功完成。"
}

build_subprojects() {
  print ""
  print "==> 编译子项目..."
  local scheme_env=()
  if [[ -n "$BUILD_SCHEME" ]]; then
    scheme_env=(THEOS_PACKAGE_SCHEME="$BUILD_SCHEME")
  fi
  local clean_steps=()
  if (( ! INCREMENTAL_BUILD )); then
    clean_steps=(clean)
  fi
  (cd AppSync && "$MAKE_BIN" "${scheme_env[@]}" "${clean_steps[@]}" && "$MAKE_BIN" "${scheme_env[@]}")
  (cd AppSync/appinst && "$MAKE_BIN" "${scheme_env[@]}" "${clean_steps[@]}" && "$MAKE_BIN" "${scheme_env[@]}")
  (cd mcp-roothelper && "$MAKE_BIN" "${scheme_env[@]}" "${clean_steps[@]}" && "$MAKE_BIN" "${scheme_env[@]}")
  (cd mcp-ldid && "$MAKE_BIN" "${scheme_env[@]}" "${clean_steps[@]}" && "$MAKE_BIN" "${scheme_env[@]}")
  (cd mcp-root && "$MAKE_BIN" "${scheme_env[@]}" "${clean_steps[@]}" && "$MAKE_BIN" "${scheme_env[@]}")
  (cd mcp-logreader && "$MAKE_BIN" "${scheme_env[@]}" "${clean_steps[@]}" && "$MAKE_BIN" "${scheme_env[@]}")
  if [[ ! -f third_party/paddleocr/runtime/ios/lib/libonnxruntime.a ]]; then
    print -u2 "PaddleOCR runtime missing: see docs/PADDLEOCR.md and run scripts/build_paddle_runtime.sh ios"
    exit 1
  fi
  (cd mcp-ocr-worker && "$MAKE_BIN" "${scheme_env[@]}" "${clean_steps[@]}" && "$MAKE_BIN" "${scheme_env[@]}")
}

build_selected_package() {
  local stamp_file deb
  stamp_file="$(mktemp)"
  touch "$stamp_file"

  print ""
  if (( INCREMENTAL_BUILD )); then
    print "==> 开始构建: ${BUILD_SCHEME_LABEL} / ${BUILD_TYPE_LABEL}（增量）"
  else
    print "==> 开始构建: ${BUILD_SCHEME_LABEL} / ${BUILD_TYPE_LABEL}"
    "$MAKE_BIN" clean >/dev/null
  fi
  build_subprojects
  if [[ "$BUILD_TYPE_LABEL" == "debug" ]]; then
    mkdir -p .theos/obj/debug/arm64 .theos/obj/debug/arm64e
  fi
  if [[ -n "$BUILD_SCHEME" ]]; then
    "$MAKE_BIN" "${BUILD_ARGS[@]}" THEOS_PACKAGE_SCHEME="$BUILD_SCHEME" package
  else
    env -u THEOS_PACKAGE_SCHEME "$MAKE_BIN" "${BUILD_ARGS[@]}" package
  fi

  deb="$(latest_package_after "$stamp_file")"
  rm -f "$stamp_file"

  if [[ -z "$deb" ]]; then
    print -u2 "未在 ${ROOT_DIR}/packages 中找到本次构建产物。"
    exit 1
  fi

  BUILT_DEB="$deb"
  print ""
  print "构建完成:"
  print -r -- "  ${BUILT_DEB}"
}

choose_scheme
choose_package_type
choose_action
if (( INSTALL_AFTER_BUILD )); then
  if [[ ! -t 0 || ! -t 1 ]]; then
    print -u2 "安装模式需要交互终端，请直接运行 ./build.sh；仅打包仍支持管道输入。"
    exit 1
  fi
  configure_device
fi
build_selected_package
if (( INSTALL_AFTER_BUILD )); then
  install_selected_package
fi
