# SkyDriver 硬件形态键鼠注入接口

SkyDriver 运行后会在 `/tmp/skydriver.sock`（权限 0600）监听 UNIX socket，按行收发 JSON。

## 原理

- 全局 active CGEventTap 位于 `kCGSessionEventTap` head-insert。
- SkyDriver 自己通过 `CGEventPost(kCGHIDEventTap, ...)` 发出的合成事件，在 tap 回调中识别为自身 pid，**原地改写**为真实硬件形态后放行：
  - `f41` (kCGEventSourceUnixProcessID) = 0
  - `f45` (kCGEventSourceStateID) = 1
  - `f87` = 0x100000D3D（鼠标）/ 0x100000CF2（键盘）
  - 鼠标事件 `f7` (subtype) = 3
- 其他进程发出的合成事件同样在 tap 回调中原地改写（`f41 != 0` 时），不修改目标进程、不注入、不 hook。
- 应用层常见的来源判定：`f87 == 0 || f41 >= 1` 视为合成事件；改写后的字段满足 `f87 != 0 && f41 == 0`，表现为真实硬件事件。

## 命令

坐标均为 CG 全局坐标（top-left 原点，单位 point）。

| cmd | 参数 | 说明 |
|---|---|---|
| `ping` / `status` | — | 返回 pid / tapReady / rewrite / inject 计数 |
| `move` | `x`, `y` | 鼠标移动到坐标 |
| `click` | `x`, `y`（省略用当前光标）, `button`（left/right/middle）, `count` | 点击 |
| `mousedown` / `mouseup` | 同上 | 按下 / 抬起 |
| `drag` | `x1`,`y1`,`x2`,`y2`,`button`,`steps` | 拖拽 |
| `scroll` | `dx`,`dy`,`unit`（line/pixel） | 滚轮 |
| `key` | `code`（虚拟键码）, `flags`（可选） | 按下+抬起 |
| `keydown` / `keyup` | `code`,`flags` | 单次按下/抬起 |
| `type` | `text` | Unicode 文本输入（keyDown/keyUp + CGEventKeyboardSetUnicodeString） |
| `mirror` | `enabled`（true/false） | 开关底层镜像窗口 |
| `screenshot` | `path`（可选，须在 `/tmp/` 下，默认 `/tmp/skydriver_shot.png`） | 触发一次 `screencapture -x` 整屏截图 |

示例：

```bash
printf '{"cmd":"move","x":300,"y":300}\n' | nc -U /tmp/skydriver.sock
printf '{"cmd":"click","x":300,"y":300,"button":"left"}\n' | nc -U /tmp/skydriver.sock
printf '{"cmd":"type","text":"hello"}\n' | nc -U /tmp/skydriver.sock
```
