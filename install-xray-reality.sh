#!/usr/bin/env bash
set -euo pipefail

SNI="${SNI:-addons.mozilla.org}"
PORT="${PORT:-443}"
FLOW="${FLOW:-xtls-rprx-vision}"
FP="${FP:-chrome}"
CONFIG="/usr/local/etc/xray/config.json"
BACKUP_DIR="/root/xray-backup"

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "缺少依赖: $1" >&2
    exit 1
  }
}

need_cmd curl
need_cmd jq
need_cmd unzip

# 1. 安装/更新原生 Xray-core
bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install

# 2. 生成同源 Reality 密钥对（兼容新版 Password (PublicKey): 输出格式）
KEY_OUT="$(/usr/local/bin/xray x25519)"
PRIVATE_KEY="$(printf '%s\n' "$KEY_OUT" | sed -nE 's/^(PrivateKey|Private key):[[:space:]]*//p' | head -n1 | tr -d '[:space:]')"
PUBLIC_KEY="$(printf '%s\n' "$KEY_OUT" | sed -nE 's/^(Password \(PublicKey\)|PublicKey|Public key):[[:space:]]*//p' | head -n1 | tr -d '[:space:]')"

if [[ -z "$PRIVATE_KEY" || -z "$PUBLIC_KEY" ]]; then
  echo "密钥解析失败，原始输出如下：" >&2
  printf '%s\n' "$KEY_OUT" >&2
  exit 1
fi

UUID="$(/usr/local/bin/xray uuid)"
SHORT_ID="$(head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n')"
SERVER_IP="$(curl -4 -fsSL --max-time 5 https://api.ipify.org || hostname -I | awk '{print $1}')"

# 3. 备份旧配置并写入纯净 config.json
mkdir -p "$(dirname "$CONFIG")" "$BACKUP_DIR"
if [[ -f "$CONFIG" ]]; then
  cp -a "$CONFIG" "$BACKUP_DIR/config.json.$(date +%Y%m%d%H%M%S).bak"
fi

cat > "$CONFIG" <<EOF
{
  "log": {
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": ${PORT},
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${UUID}",
            "flow": "${FLOW}"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${SNI}:443",
          "xver": 0,
          "serverNames": [
            "${SNI}"
          ],
          "privateKey": "${PRIVATE_KEY}",
          "shortIds": [
            "${SHORT_ID}"
          ]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct"
    }
  ]
}
EOF

# 4. 校验并启动
/usr/local/bin/xray run -test -config "$CONFIG"
systemctl enable --now xray
systemctl restart xray

# 5. 输出完整节点信息（防止 pbk 再次遗失）
LINK="vless://${UUID}@${SERVER_IP}:${PORT}?encryption=none&flow=${FLOW}&security=reality&sni=${SNI}&fp=${FP}&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&type=tcp&headerType=none#Oracle-Reality"

echo "=========================================="
echo "安装完成"
echo "Server IP : ${SERVER_IP}"
echo "UUID      : ${UUID}"
echo "ShortId   : ${SHORT_ID}"
echo "SNI       : ${SNI}"
echo "PublicKey : ${PUBLIC_KEY}"
echo "------------------------------------------"
echo "${LINK}"
echo "=========================================="
