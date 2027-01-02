#!/usr/bin/env bash
set -euo pipefail

echo "=== Cedryu OS v0.1.0 x cedryu-type v0.8.1 目標映像驗收腳本 ==="
PASS=0
FAIL=0

ok()   { echo "[PASS] $*"; PASS=$((PASS + 1)); }
fail() { echo "[FAIL] $*" >&2; FAIL=$((FAIL + 1)); }

# 1. sysext 掛載、版本 0.8.1 與 /usr/bin/cedryu-ctl 未被覆蓋
if command -v systemd-sysext >/dev/null 2>&1 && systemd-sysext status 2>/dev/null | grep -q 'cedryu-type'; then
  ok "systemd-sysext 已掛載 cedryu-type"
else
  fail "systemd-sysext 未顯示 cedryu-type（請確認 cedryu-type.raw 位於 /var/lib/extensions/ 並已執行 systemd-sysext refresh）"
fi

if grep -q '^Version=0\.8\.1$' /usr/share/fcitx5/addon/cedryu_type.conf 2>/dev/null; then
  ok "cedryu_type.conf 版本號為 0.8.1"
else
  fail "找不到 /usr/share/fcitx5/addon/cedryu_type.conf 或版本號非 0.8.1"
fi

if [ -x /usr/bin/cedryu-ctl ] && [ ! -L /usr/bin/cedryu-ctl ] && /usr/bin/cedryu-ctl --help 2>&1 | grep -q 'Control Plane'; then
  ok "/usr/bin/cedryu-ctl 為 Cedryu OS 控制平面，未被覆蓋"
else
  fail "/usr/bin/cedryu-ctl 缺失或被軟連結/外部程式覆蓋"
fi

# 2. cedryu-type-ctl 不可變環境鎖定與 doctor
HELP_OUT="$(cedryu-type-ctl --help 2>&1 || true)"
if ! printf '%s\n' "$HELP_OUT" | grep -qE '^\s*(update|uninstall)\b'; then
  ok "cedryu-type-ctl --help 已隱藏 update / uninstall"
else
  fail "cedryu-type-ctl --help 仍顯示 update 或 uninstall"
fi

if cedryu-type-ctl update >/dev/null 2>&1; then
  fail "cedryu-type-ctl update 在不可變環境下應回傳非零"
else
  ok "cedryu-type-ctl update 正確以非零退出"
fi

if cedryu-type-ctl uninstall >/dev/null 2>&1; then
  fail "cedryu-type-ctl uninstall 在不可變環境下應回傳非零"
else
  ok "cedryu-type-ctl uninstall 正確以非零退出"
fi

if cedryu-type-ctl doctor >/dev/null 2>&1; then
  ok "cedryu-type-ctl doctor 檢查通過"
else
  fail "cedryu-type-ctl doctor 回傳非零"
fi

# 3. /usr 唯讀與 /home noexec,nosuid,nodev 檢查 + 執行期工具存在
USR_OPTS="$(findmnt -n -o OPTIONS --target /usr 2>/dev/null || true)"
if printf ',%s,' "$USR_OPTS" | grep -q ',ro,'; then
  ok "/usr 為唯讀掛載 ($USR_OPTS)"
else
  fail "/usr 非唯讀掛載 ($USR_OPTS)"
fi

HOME_OPTS="$(findmnt -n -o OPTIONS --target "$HOME" 2>/dev/null || true)"
if printf ',%s,' "$HOME_OPTS" | grep -q ',noexec,' \
   && printf ',%s,' "$HOME_OPTS" | grep -q ',nosuid,' \
   && printf ',%s,' "$HOME_OPTS" | grep -q ',nodev,'; then
  ok "/home 掛載選項正確 ($HOME_OPTS)"
else
  fail "/home 缺少 noexec,nosuid,nodev ($HOME_OPTS)"
fi

for bin in fcitx5 fcitx5-remote cedryu-settings wl-paste; do
  if command -v "$bin" >/dev/null 2>&1; then
    ok "系統 PATH 已備妥 $bin ($(command -v "$bin"))"
  else
    fail "缺少執行期依賴: $bin"
  fi
done

# 4. cedryu-ctl 修改 LanguageMode=Bilingual -> 熱重載 -> cedryu undo 回滾
CONF="${XDG_CONFIG_HOME:-$HOME/.config}/fcitx5/conf/cedryu_type.conf"
cedryu-ctl ime set language_mode Bilingual --force
if grep -q '^LanguageMode=Bilingual$' "$CONF"; then
  ok "cedryu-ctl ime set language_mode Bilingual 已原子寫入 $CONF"
else
  fail "寫入後 $CONF 未包含 LanguageMode=Bilingual"
fi

cedryu undo
if ! grep -q '^LanguageMode=Bilingual$' "$CONF" 2>/dev/null; then
  ok "cedryu undo 已回滾 cedryu_type.conf 並觸發熱重載"
else
  fail "cedryu undo 後 $CONF 仍為 LanguageMode=Bilingual"
fi

echo "=== 驗收總結: PASS=${PASS}, FAIL=${FAIL} ==="
[ "$FAIL" -eq 0 ]
