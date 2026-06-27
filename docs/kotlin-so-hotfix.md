# Kotlin/Native SO 热更新指南

本文说明如何在本 bare demo 上实现：

> **改一行 Kotlin → 只编 Kotlin 产生的 `.so` → 不重编整个 HAP → 通过 quickfix 把 SO 推到真机**

这是端到端可脚本化的流程，不依赖 DevEco Studio 里点 **Apply Changes**（底层机制相同：都是 HQF 增量包 + `bm quickfix`）。

---

## 快速开始

```bash
# 前提：真机已连接（hdc list targets 有输出），gradle.properties 已配置 DevEco 路径

./scripts/hotfix-kotlin-so.sh install
./scripts/hotfix-kotlin-so.sh apply "Hello from Kotlin hotfix"
./scripts/hotfix-kotlin-so.sh status
```

也可手动改 `kotlinApp/src/ohosArm64Main/kotlin/helloworld.kt` 后执行 `./scripts/hotfix-kotlin-so.sh apply`。

---

## 架构与产物

```
kotlinApp/src/ohosArm64Main/kotlin/helloworld.kt
        │  Kotlin/Native 编译
        ▼
kotlinApp/build/.../lib{c2k}.so
        │  Gradle publishDebugBinariesToHarmonyApp
        ▼
harmonyApp/entry/libs/arm64-v8a/libc2k.so    ← hotfix 主要替换目标
        │
harmonyApp/entry/src/main/cpp/napi_init.cpp  ← NAPI 桥，链接 libc2k.so
        │  产出 libentry.so
        ▼
HarmonyOS HAP（全量 install 时装一次）
        │  hotfix 时：assembleDevHqf → entry-default-signed.hqf
        ▼
真机 bm quickfix 安装 HQF（只更新 native 库等差异，不重装 HAP）
```

| 组件 | 路径 | hotfix 时是否重编 |
|------|------|-------------------|
| Kotlin 业务 | `kotlinApp/.../helloworld.kt` | ✅ 必改/必编 |
| Kotlin SO | `harmonyApp/entry/libs/arm64-v8a/libc2k.so` | ✅ 替换 |
| NAPI 桥 | `napi_init.cpp` → `libentry.so` | ⚠️ `assembleDevHqf` 可能顺带 ninja 重编 entry（很快），**不跑 assembleHap** |
| ArkTS UI | `Index.ets` 等 | ❌ hotfix 流程不重编 HAP |
| 全量 HAP | `entry-default-signed.hap` | ❌ 仅 `install` 时装一次 |

应用启动后，`Index.ets` 通过 `libentry.so` 调用 `runHelloWorld()`，最终进入 `libc2k.so` 里的 `kn_helloworld()`。因此 **只更新 `libc2k.so` 即可改变界面上的 Kotlin 文案**（在已成功 hotfix 的前提下）。

---

## 环境要求

1. **DevEco Studio** 已安装，`gradle.properties` 中 `devEcoStudioDir` 指向安装目录（默认 `/Applications/DevEco-Studio.app`）。
2. **真机或模拟器** 已通过 `hdc` 连接：

   ```bash
   hdc list targets
   ```

3. **Kotlin/Native 工具链**：`gradle.properties` 中 `kotlin.native.home` 等已按本机配置（与全量构建相同）。
4. **API / Stage 模型**：工程为 Stage 模型；C++ / native 增量与 HQF 要求与 HarmonyOS 文档一致（本 demo 已在 API 11+ 环境验证）。

---

## 脚本命令

入口脚本：[`scripts/hotfix-kotlin-so.sh`](../scripts/hotfix-kotlin-so.sh)

| 命令 | 作用 |
|------|------|
| `install` | 清除设备 quickfix → 卸载 → **全量** `./gradlew startHarmonyAppDebug` → 校验 baseline greeting |
| `apply [文案]` | 可选改 `helloworld.kt` → 只编 `libc2k.so` → `assembleDevHqf` → `bm quickfix` → 校验 greeting |
| `verify [文案]` | 冷启动 App，从 hilog 读 `HOTFIX_TEST` 的 `greeting=` 是否匹配 |
| `status` | `bm quickfix -q` + 当前设备 greeting + 源码中的期望文案 |
| `clean-patch` | 仅 `bm quickfix -r` 移除补丁（保留已装 HAP） |

环境变量（可选）：

- `HILOG_RETRIES`：读日志重试次数（默认 8）
- `HILOG_SLEEP_SEC`：每次重试间隔秒数（默认 2）

---

## 标准工作流

### 第一次（或换机 / 清数据后）

```bash
./scripts/hotfix-kotlin-so.sh install
```

内部等价于：

1. `bm quickfix -r` 清补丁
2. `hdc uninstall com.kotlin.demo`
3. `./gradlew :kotlinApp:startHarmonyAppDebug --rerun-tasks`（含 HAP 构建与安装）
4. 冷启动 App，确认 hilog：

   ```
   HOTFIX_TEST: greeting=Hello from Kotlin/Native
   ```

**注意**：`install` 之后设备上才会生成 `harmonyApp/entry/build/config/buildConfig.json` 等，`assembleDevHqf` 依赖全量运行产生的构建状态。若从未 `install`，直接 `apply` 可能失败。

### 日常：改一行 Kotlin 并 hotfix

**方式 A — 脚本改字符串（适合 demo）**

```bash
./scripts/hotfix-kotlin-so.sh apply "Hello from Kotlin hotfix v2"
```

**方式 B — 手动改源码**

1. 编辑 [`kotlinApp/src/ohosArm64Main/kotlin/helloworld.kt`](../kotlinApp/src/ohosArm64Main/kotlin/helloworld.kt) 中 `helloworld()` 的返回字符串。
2. 执行：

   ```bash
   ./scripts/hotfix-kotlin-so.sh apply
   ```

`apply` 内部步骤：

```bash
# 1. 只编 Kotlin SO，复制到 harmonyApp（不 assembleHap）
./gradlew :kotlinApp:publishDebugBinariesToHarmonyApp --no-daemon

# 2. 打 HQF 增量包（不是 HAP）
cd harmonyApp && hvigorw ... assembleDevHqf

# 3. 推送到真机
hdc file send entry-default-signed.hqf ...
hdc shell bm quickfix -a -f <dir> -d -o

# 4. 冷启动 + 读 hilog 验证
```

### 验证与排查

```bash
# 补丁版本 + 当前 greeting
./scripts/hotfix-kotlin-so.sh status

# 仅验证 greeting（不改代码）
./scripts/hotfix-kotlin-so.sh verify

# 去掉设备上的 quickfix（仍保留 HAP）
./scripts/hotfix-kotlin-so.sh clean-patch
```

手动看日志：

```bash
hdc shell aa force-stop com.kotlin.demo
hdc shell aa start -a EntryAbility -b com.kotlin.demo
# 等几秒后
hdc shell "hilog -x | grep HOTFIX_TEST"
```

期望看到类似：

```
greeting=Hello from Kotlin hotfix
```

界面 `Index` 页上的 `Text` 也会显示同一字符串（来自 `testNapi.runHelloWorld()`）。

---

## 与「全量构建」的区别

| | 全量 `startHarmonyAppDebug` | hotfix `apply` |
|--|---------------------------|----------------|
| 编译 Kotlin SO | ✅ | ✅ |
| `assembleHap` / 新 HAP | ✅ | ❌ |
| `hdc install` 整包 | ✅ | ❌ |
| `assembleDevHqf` | ❌ | ✅ |
| `bm quickfix` | ❌ | ✅ |
| 典型耗时 | 数十秒～分钟级 | 数秒～十几秒（视 Kotlin 链接而定） |

hotfix **不能**替代首次安装：设备上必须先有与当前签名、版本一致的 **base HAP**。

---

## 原理简述（HQF / quickfix）

1. 全量安装时，系统记录已安装模块（HAP）的版本与 native 库布局。
2. `assembleDevHqf` 对比上次构建，把变更的 native 库（如 `libc2k.so`）打进 **HQF**（HarmonyOS Quick Fix 包）。
3. `bm quickfix -a -f ... -d -o` 在 debug 模式下以 **overwrite** 方式应用补丁，无需卸载 HAP。
4. 进程重新加载 native 库后（通常需 **冷启动** Ability），新 SO 中的符号生效。

DevEco Studio 工具栏 **Apply Changes** 在改 C++/native 资源时，底层同样会走 `assembleDevHqf` + 推送；本脚本把这条链路抽到命令行，并针对 **Kotlin 产出 SO** 做了 Gradle + hvigor 分工。

---

## 限制与已知问题

1. **仅适合 native 库级变更**
   改 ArkTS 页面逻辑、资源 `resources/base`、模块配置等，仍需全量 HAP 或对应类型的增量；本流程专注 **Kotlin → libc2k.so**。

2. **`bm quickfix` 可能打印 errno**
   部分设备/版本会输出 `apply quickfix failed with errno: 9568392`，但补丁实际已生效。脚本会在失败后仍用 `bm quickfix -q` 与 `HOTFIX_TEST` hilog 做 **双重验证**。

3. **必须冷启动再看 greeting**
   `aboutToAppear` 里调用 native；热启动可能仍看到旧进程内的库。脚本 `verify` / `apply` 会先 `force-stop` 再 `aa start`。

4. **patch 版本**
   多次 hotfix 后，`bm quickfix -q` 中 `patch version code` 会递增。若遇版本冲突，可先 `clean-patch` 再 `apply`，或重新 `install`。

5. **与 base HAP 一致**
   HQF 须与已安装 HAP 同签名、同 `bundleName`、同模块名。换 signingConfig 或大幅改模块结构后应重新 `install`。

6. **libentry.so**
   `assembleDevHqf` 可能重新 ninja 编译 `libentry.so`（因为 CMake 依赖 `libs/arm64-v8a/libc2k.so`），但仍 **不会** 重新 `PackageHap` / 安装整包。若你只改了 Kotlin 且链接接口未变，一般只需关心 `libc2k.so` 是否进 HQF。

---

## 常见问题

**Q: `apply` 报找不到 `buildConfig.json`？**
A: 先执行一次 `./scripts/hotfix-kotlin-so.sh install`（或在 DevEco 里全量 Run 一次）。

**Q: greeting 没变？**
A: 执行 `./scripts/hotfix-kotlin-so.sh status`；确认 quickfix 存在且 `helloworld.kt` 与 hilog 一致；必要时 `clean-patch` 后重新 `apply`，或 `install` 重建 baseline。

**Q: 如何确认没有重编 HAP？**
A: `apply` 日志里应出现 `assembleDevHqf`，且 **不应** 出现 `assembleHap` / `PackageHap` / `hdc install ...hap`（这些只在 `install` 里出现）。

**Q: 生产环境能用吗？**
A: 本文档针对 **debug 真机迭代**。发布包、签名校验与商店策略请遵循 HarmonyOS 官方 quickfix 与应用更新规范。

---

## 相关文件

| 文件 | 说明 |
|------|------|
| `scripts/hotfix-kotlin-so.sh` | 主入口 |
| `scripts/lib/harmony-dev-env.sh` | hdc / hvigor 环境 |
| `kotlinApp/build.gradle.kts` | `publishDebugBinariesToHarmonyApp`、`startHarmonyAppDebug` |
| `gradle.properties` | `devEcoStudioDir`、`harmonyAppDir`、`abilityName` 等 |
| `harmonyApp/entry/.../Index.ets` | UI；打 `HOTFIX_TEST` 日志便于脚本校验 |
| `harmonyApp/entry/build/default/outputs/default/entry-default-signed.hqf` | hotfix 产物 |

---

## 参考

- [HarmonyOS 增量调试（官方）](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/ide-incremental-debugging) — HQF / `assembleDevHqf` / `bm quickfix` 背景
- 本仓库 [`README.md`](../README.md) — 快速命令与 crash 日志
