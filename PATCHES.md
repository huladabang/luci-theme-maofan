# AX3000T 适配补丁（fix/ax3000t）

本分支基于 upstream v1.3.0，针对 OpenWrt SNAPSHOT + APK + Qualcomm IPQ50xx（NSS/ECM）环境做定向修复。

| Issue | 修复内容 |
|---|---|
| #51 | `collector.uc`：conntrack 采样间隔按表大小自适应（300/800/3000 条以上分别 6/9/15 秒），降低低端路由器的常驻 CPU 占用 |
| #52 | `snapshot.uc`：conntrack 扫描结果缓存 9 秒、`maofan-run accounting` 结果缓存 15 秒；`snapshot.uc`/`collector.uc` 增加 nlbwmon 32 位计数下溢清洗；网关延迟无响应超过 3 次显示“不可用”而不是一直“检测中” |
| #54 | `snapshot.uc`：识别 Qualcomm NSS/ECM（`nss.general.enabled=1` + `/sys/module/ecm`），显示“NSS 硬件加速” |
| #60 | `wan.uc`：auto 模式下通过 `network.device status` 的 carrier 过滤未插网线的 WAN，避免“WAN 部分在线”误报 |
| #62 | `stun.uc`：NAT 探测期间临时插入只放行 STUN 回包端口（3478-65535）的 fw4 input 规则，探测结束按 handle 精确删除，避免 CGNAT/光猫后 NAT 探测被 fw4 REJECT |
| #65 | `overlays.js`：终端详情底部“接入方式”卡片同步尊重自定义接入方式（Wi-Fi/2.4G/5G），不再固定显示“有线接入” |

## 构建

```sh
MF_VERSION=1.3.0-r2 python3 scripts/build-ipk.py
```

产物在 `dist/`。
