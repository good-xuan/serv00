#!/bin/sh
set -eu

BASE_DIR="$(pwd)"
TMP_DIR="${BASE_DIR}/tmp"
STATE_FILE="${BASE_DIR}/.sys_data"
XRAY_BIN="${TMP_DIR}/xray"
CONFIG_FILE="${TMP_DIR}/config.json"

# 可通过环境变量覆盖
PORT="${SERVER_PORT:-${PORT:-3000}}"
HY2_PORT="${HY2_PORT:-$PORT}"
CDN_HOST="${CDN_HOST:-www.visa.com.sg}"
HY2_HOST="${HY2_HOST:-$CDN_HOST}"
CUSTOM_DOMAIN="${CUSTOM_DOMAIN:-www.visa.com.sg}"
ECH_SNI="${ECH_SNI:-$CUSTOM_DOMAIN}"
LINK_NAME="${LINK_NAME:-Node}"
LINK_PORT="${LINK_PORT:-443}"
HY2_LINK_PORT="${HY2_LINK_PORT:-$HY2_PORT}"
# 默认仅测试配置不启动（设为 TEST_ONLY=0 时执行启动）
TEST_ONLY="${TEST_ONLY:-1}"
# 若需强制重新下载 xray，设为 1
FORCE_UPDATE="${FORCE_UPDATE:-0}"
# 已启用 VLESS Encryption (ML-KEM-768)，xtls-rprx-vision 无底层传输限制，可穿透 Encryption 节省加密开销（非 TCP 时不触发 Splice）
FLOW="${FLOW:-xtls-rprx-vision}"

mkdir -p "$TMP_DIR"

# 0. 依赖检查
for cmd in jq wget unzip; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "错误: 缺少依赖命令 $cmd" >&2
        exit 1
    fi
done

# 1. 初始化状态文件并收紧权限（内含私钥与解密密钥）
if [ ! -f "$STATE_FILE" ] || ! jq -e 'type == "object"' "$STATE_FILE" >/dev/null 2>&1; then
    printf '{}\n' > "$STATE_FILE"
fi
chmod 600 "$STATE_FILE"

# 2. 按需下载 Xray（复用已存在二进制，避免每次重下）
# 说明: GitHub releases/latest 不等同于官方文档对应的最新 pre-release
if [ "$FORCE_UPDATE" = "1" ] || [ ! -x "$XRAY_BIN" ]; then
    echo "正在下载 Xray-core (GitHub Latest)..."
    wget -qO "${TMP_DIR}/x.zip" "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-64.zip"
    unzip -oq "${TMP_DIR}/x.zip" -d "$TMP_DIR"
    chmod 755 "$XRAY_BIN"
    rm -f "${TMP_DIR}/x.zip"
fi

# 3. 读取或生成 UUID、XHTTP Path 与 Hysteria2 密码
UUID="${UUID:-$(jq -r '.uuid // empty' "$STATE_FILE")}"
if [ -z "$UUID" ]; then
    UUID="$("$XRAY_BIN" uuid)"
fi

XHTTP_PATH="${XHTTP_PATH:-$(jq -r '.xhttp // empty' "$STATE_FILE")}"
if [ -z "$XHTTP_PATH" ]; then
    XHTTP_PATH="/$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
fi

HY2_AUTH="${HY2_AUTH:-$(jq -r '.hy2_auth // empty' "$STATE_FILE")}"
if [ -z "$HY2_AUTH" ]; then
    HY2_AUTH="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
fi

# 4. 读取或生成 ML-KEM-768 密钥
DECRYPTION="${VLESS_DECRYPTION:-$(jq -r '.decryption // empty' "$STATE_FILE")}"
ENCRYPTION="${VLESS_ENCRYPTION:-$(jq -r '.encryption // empty' "$STATE_FILE")}"

if [ -z "$DECRYPTION" ] || [ -z "$ENCRYPTION" ]; then
    ENC_OUT="$("$XRAY_BIN" vlessenc)"
    DECRYPTION="$(printf '%s\n' "$ENC_OUT" | awk '/Authentication:[[:space:]]*ML-KEM-768/{flag=1;next}/^Authentication:/{flag=0}flag && /"decryption"/{gsub(/.*:[[:space:]]*"|"[[:space:]]*,?/,"");print;exit}')"
    ENCRYPTION="$(printf '%s\n' "$ENC_OUT" | awk '/Authentication:[[:space:]]*ML-KEM-768/{flag=1;next}/^Authentication:/{flag=0}flag && /"encryption"/{gsub(/.*:[[:space:]]*"|"[[:space:]]*,?/,"");print;exit}')"
    if [ -z "$DECRYPTION" ] || [ -z "$ENCRYPTION" ]; then
        echo "错误: 未能从 xray vlessenc 解析出 ML-KEM-768 密钥" >&2
        exit 1
    fi
fi

# 5. 读取或生成自签 TLS 证书 JSON 对象（随机域名与 CN 一致，1年有效期，VLESS 与 Hysteria2 共用）
TLS_CERT_JSON="$(jq -c '.tls_cert // empty' "$STATE_FILE")"
if [ -z "$TLS_CERT_JSON" ] || ! printf '%s' "$TLS_CERT_JSON" | jq -e 'type == "object"' >/dev/null 2>&1; then
    RAND_DOMAIN="$(tr -dc 'a-z0-9' </dev/urandom | head -c 10).com"
    TLS_CERT_JSON="$("$XRAY_BIN" tls cert \
        --domain="$RAND_DOMAIN" \
        --name="$RAND_DOMAIN" \
        --org="$(tr -dc 'A-Za-z' </dev/urandom | head -c 8)" \
        --expire=8760h)"
    if ! printf '%s' "$TLS_CERT_JSON" | jq -e 'type == "object"' >/dev/null 2>&1; then
        echo "错误: xray tls cert 输出不是合法 JSON 对象" >&2
        exit 1
    fi
fi

# 6. 读取或生成 ECH 密钥与客户端配置
ECH_SERVER_KEYS="${ECH_SERVER_KEYS:-$(jq -r '.ech_server_keys // empty' "$STATE_FILE")}"
ECH_CONFIG_LIST="${ECH_CONFIG_LIST:-$(jq -r '.ech_config_list // empty' "$STATE_FILE")}"

if [ -z "$ECH_SERVER_KEYS" ] || [ -z "$ECH_CONFIG_LIST" ]; then
    ECH_OUT="$("$XRAY_BIN" tls ech --serverName "$ECH_SNI")"
    ECH_CONFIG_LIST="$(printf '%s\n' "$ECH_OUT" | awk '
        tolower($0) ~ /ech[[:space:]_-]*config/ {
            if ($0 ~ /:[[:space:]]*[^[:space:]]+/) { sub(/.*:[[:space:]]*/, ""); gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print; exit }
            while (getline > 0) { gsub(/^[[:space:]]+|[[:space:]]+$/, ""); if ($0 != "") { print; exit } }
        }')"
    ECH_SERVER_KEYS="$(printf '%s\n' "$ECH_OUT" | awk '
        tolower($0) ~ /ech[[:space:]_-]*server[[:space:]_-]*key/ {
            if ($0 ~ /:[[:space:]]*[^[:space:]]+/) { sub(/.*:[[:space:]]*/, ""); gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print; exit }
            while (getline > 0) { gsub(/^[[:space:]]+|[[:space:]]+$/, ""); if ($0 != "") { print; exit } }
        }')"
    if [ -z "$ECH_CONFIG_LIST" ] || [ -z "$ECH_SERVER_KEYS" ]; then
        echo "错误: 未能从 xray tls ech 解析出 ECH 配置或私钥，原始输出如下:" >&2
        printf '%s\n' "$ECH_OUT" >&2
        exit 1
    fi
fi

# 原子写入持久化状态
TMP_STATE="$(mktemp "${BASE_DIR}/.sys_data.XXXXXX")"
trap 'rm -f "$TMP_STATE"' EXIT
jq --arg u "$UUID" \
   --arg p "$XHTTP_PATH" \
   --arg hy2 "$HY2_AUTH" \
   --arg dec "$DECRYPTION" \
   --arg enc "$ENCRYPTION" \
   --arg ech_key "$ECH_SERVER_KEYS" \
   --arg ech_cfg "$ECH_CONFIG_LIST" \
   --argjson cert "$TLS_CERT_JSON" \
   '.uuid = $u | .xhttp = $p | .hy2_auth = $hy2 | .decryption = $dec | .encryption = $enc | .ech_server_keys = $ech_key | .ech_config_list = $ech_cfg | .tls_cert = $cert' \
   "$STATE_FILE" > "$TMP_STATE"
chmod 600 "$TMP_STATE"
mv -f "$TMP_STATE" "$STATE_FILE"
trap - EXIT

# 7. 生成双入站配置：VLESS+XHTTP+TLS+ML-KEM-768+ECH (TCP) & Hysteria2+TLS+ECH (UDP)
# 兼容说明: 最新文档已使用 streamSettings.method / settings.users；
# 因本脚本下载 GitHub releases/latest，暂保留 network / clients（若新版报错可改为 method / users）。
jq -n \
    --argjson port "$PORT" \
    --argjson hy2_port "$HY2_PORT" \
    --argjson cert "$TLS_CERT_JSON" \
    --arg uuid "$UUID" \
    --arg hy2_auth "$HY2_AUTH" \
    --arg flow "$FLOW" \
    --arg xhttp_path "$XHTTP_PATH" \
    --arg decryption "$DECRYPTION" \
    --arg ech_server_keys "$ECH_SERVER_KEYS" \
    '{
        log: { loglevel: "warning" },
        inbounds: [
            {
                tag: "vless-xhttp-tls",
                port: $port,
                protocol: "vless",
                settings: {
                    clients: [
                        (if $flow != "" then { id: $uuid, flow: $flow } else { id: $uuid } end)
                    ],
                    decryption: $decryption
                },
                streamSettings: {
                    sockopt: {
                        trustedXForwardedFor: [
                            "CF-Connecting-IP",
                            "X-Real-IP"
                        ],
                        tcpcongestion: "bbr"
                    },
                    network: "xhttp",
                    security: "tls",
                    tlsSettings: {
                        minVersion: "1.3",
                        alpn: ["h2"],
                        echServerKeys: $ech_server_keys,
                        certificates: [$cert]
                    },
                    xhttpSettings: {
                        path: $xhttp_path
                    }
                }
            },
            {
                tag: "hy2-tls",
                port: $hy2_port,
                protocol: "hysteria",
                settings: {
                    version: 2,
                    users: [
                        {
                            auth: $hy2_auth,
                            level: 0
                        }
                    ]
                },
                streamSettings: {
                    network: "hysteria",
                    hysteriaSettings: {
                        version: 2
                    },
                    security: "tls",
                    tlsSettings: {
                        minVersion: "1.3",
                        alpn: ["h3"],
                        echServerKeys: $ech_server_keys,
                        certificates: [$cert]
                    }
                }
            }
        ],
        dns: {
            servers: ["https+local://1.1.1.1/dns-query"]
        },
        outbounds: [
            {
                protocol: "freedom",
                tag: "direct",
                streamSettings: {
                    sockopt: {
                        tcpcongestion: "bbr",
                        domainStrategy: "UseIPv4v6"
                    }
                }
            }
        ]
    }' > "$CONFIG_FILE"

# 8. 使用 xray 计算自签证书 SHA-256 指纹（用于取代 insecure=1 / allowInsecure）
TMP_CERT="$(mktemp "${TMP_DIR}/cert.XXXXXX.crt")"
printf '%s\n' "$TLS_CERT_JSON" | jq -r '.certificate | join("\n")' > "$TMP_CERT"
HASH_OUT="$("$XRAY_BIN" tls hash --cert "$TMP_CERT" 2>/dev/null || "$XRAY_BIN" tls certChainHash --cert "$TMP_CERT")"
rm -f "$TMP_CERT"
CERT_SHA256="$(printf '%s\n' "$HASH_OUT" | awk '/Leaf[[:space:]]+SHA256:/{print $NF; exit} /^[0-9a-fA-F]{64}$/{print $1; exit}')"
if [ -z "$CERT_SHA256" ]; then
    echo "错误: 无法从 xray tls hash 输出解析证书 SHA-256 指纹" >&2
    exit 1
fi

# 9. 打印客户端分享链接
ENCODED_DOMAIN="$(printf '%s' "$CUSTOM_DOMAIN" | jq -sRr @uri)"
ENCODED_PATH="$(printf '%s' "$XHTTP_PATH" | jq -sRr @uri)"
ENCODED_ENCRYPTION="$(printf '%s' "$ENCRYPTION" | jq -sRr @uri)"
ENCODED_REMARK="$(printf '%s' "$LINK_NAME" | jq -sRr @uri)"
ENCODED_HY2_AUTH="$(printf '%s' "$HY2_AUTH" | jq -sRr @uri)"
ENCODED_HY2_REMARK="$(printf '%s' "${LINK_NAME}-HY2" | jq -sRr @uri)"
ENCODED_PIN="$(printf '%s' "$CERT_SHA256" | jq -sRr @uri)"
ENCODED_ECH="$(printf '%s' "$ECH_CONFIG_LIST" | jq -sRr @uri)"

VLESS_LINK="vless://${UUID}@${CDN_HOST}:${LINK_PORT}?security=tls&encryption=${ENCODED_ENCRYPTION}"
if [ -n "$FLOW" ]; then
    ENCODED_FLOW="$(printf '%s' "$FLOW" | jq -sRr @uri)"
    VLESS_LINK="${VLESS_LINK}&flow=${ENCODED_FLOW}"
fi
VLESS_LINK="${VLESS_LINK}&sni=${ENCODED_DOMAIN}&fp=chrome&alpn=h2&pcs=${ENCODED_PIN}&ech=${ENCODED_ECH}&type=xhttp&path=${ENCODED_PATH}#${ENCODED_REMARK}"

HY2_LINK="hysteria2://${ENCODED_HY2_AUTH}@${HY2_HOST}:${HY2_LINK_PORT}/?sni=${ENCODED_DOMAIN}&pinSHA256=${ENCODED_PIN}&ech=${ENCODED_ECH}#${ENCODED_HY2_REMARK}"

echo ""
echo "============== Custom Domain =============="
echo "$VLESS_LINK"
echo "$HY2_LINK"
echo "============================================"
echo "SHA256: ${CERT_SHA256}"
echo "ECH Config List: ${ECH_CONFIG_LIST}"
echo "提示: 已取消 insecure=1，改为证书 SHA-256 指纹校验 (VLESS: pcs, HY2: pinSHA256)。"
echo "      HY2 请直连服务器 IP/域名（UDP 不经 CDN）。"
echo ""

# 10. 先测试配置，再按需启动
"$XRAY_BIN" run -test -c "$CONFIG_FILE"
if [ "$TEST_ONLY" = "1" ]; then
    exit 0
fi
exec "$XRAY_BIN" run -c "$CONFIG_FILE"
