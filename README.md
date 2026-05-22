# launch_tabs — 多标签终端启动器

一个用于 Ubuntu 22.04 (gnome-terminal) 的配置驱动的多 tab 终端启动脚本，常用于一键启动 ROS2 多节点开发环境。

## 特性

- ✅ **一个窗口，多个 tab**：所有 tab 并行打开在同一个 gnome-terminal 窗口
- ✅ **配置文件驱动**：用 `tabs.conf` 声明每个 tab 的标题、工作目录、命令序列
- ✅ **多行命令**：原生支持 `\` 续行写法
- ✅ **命令延迟**：`#:Ns` 注解让某条命令执行完后停 N 秒再继续下一条
- ✅ **仅入历史**：`#:hist` 注解让命令只写入历史区而不执行，方便 `↑` 调用
- ✅ **完整历史回溯**：`↑` 一次调出完整多行命令（含 `\` 续行）
- ✅ **稳定的标签标题**：覆盖 `.bashrc` 中 PS1 的动态标题逻辑
- ✅ **自动清理**：tab 关闭时自动清理临时文件

## 文件结构

```
.
├── launch_tabs.sh   # 启动脚本（可执行）
├── tabs.conf        # tab 配置（每次运行读取此文件）
└── README.md
```

## 快速开始

```bash
chmod +x launch_tabs.sh
./launch_tabs.sh                    # 读取同目录下 tabs.conf
./launch_tabs.sh /path/to/my.conf   # 指定其他配置文件
```

## 配置文件语法

### 基本格式

```ini
[tab:标签页标题]
workdir = /路径           # 可选，启动时 cd 到此目录
命令1
命令2
...
```

### 完整示例

```ini
# ── 启动机械臂节点 ───────────────
[tab:启动机械臂节点]
cd ~/handeye_ws/
source ~/handeye_ws/install/setup.bash
bash scripts/quick_setup_can0.sh  #:2s    ← 执行后等 2 秒
bash scripts/quick_setup_can0.sh
ros2 launch agx_arm_ctrl start_single_agx_arm.launch.py \
    can_port:=can0 \
    arm_type:=nero \
    effector_type:=agx_gripper

# ── 工具/调试命令（仅入历史区，按 ↑ 调用） ─────
[tab:其他指令]
cd ~/handeye_ws/
source ~/handeye_ws/install/setup.bash
ros2 topic list  #:hist
ros2 node list  #:hist
ros2 service call /grasp std_srvs/srv/SetBool "{data: true}"  #:hist
```

### 行尾注解

写在**单行命令末尾**，或**多行命令最后一行的末尾**：

| 注解 | 含义 | 示例 |
|------|------|------|
| `#:Ns` | 该命令执行完后延迟 N 秒（支持小数） | `bash setup.sh  #:2s` |
| `#:hist` | 仅写入命令历史区，不执行 | `ros2 topic list  #:hist` |

### 注释与空行

- 以 `#` 开头的整行 → 注释，忽略
- 空行 → 忽略
- `#:` 不在行首，故不会与注释规则冲突

## 工作原理

```
./launch_tabs.sh
    │
    ├─ 解析 tabs.conf → 为每个 tab 生成 3 个临时文件
    │     • /tmp/tab_XXX.sh     启动脚本（执行命令链）
    │     • /tmp/tab_rc_XXX     rc 文件（接管成交互 bash）
    │     • /tmp/tab_hist_XXX   时间戳格式的历史文件
    │
    └─ gnome-terminal -- bash bootstrap.sh
              │
              ├─ exec bash tab_1.sh           ← 当前 tab 进入第 1 个标签
              │
              └─ (后台) sleep 0.8 后依次：
                  gnome-terminal --tab -- bash tab_2.sh   ← 内部调用追加到同一窗口
                  gnome-terminal --tab -- bash tab_3.sh
                  ...
```

### 每个 tab 内部流程

```
bash tab_X.sh （非交互式）
  │
  ├─ printf "\033]0;TITLE\007"             ← 初始标题
  ├─ source ~/.bashrc                       ← 环境初始化（conda 等）
  ├─ cd $workdir
  ├─ 按顺序执行命令（带 sleep N 延迟，跳过 #:hist）
  │
  └─ HISTFILE=$histfile exec bash --rcfile $rcfile -i
        │
        └─ 交互式 bash
              ├─ 加载时间戳格式 HISTFILE  → 多行命令以单条形式进入历史
              ├─ source ~/.bashrc
              ├─ PS1 += 标题转义           ← 覆盖 .bashrc 的动态标题
              ├─ history -s 注入备份
              ├─ trap 'rm -f ...' EXIT     ← 关闭时清理临时文件
              └─ 显示提示符（↑ 可回溯所有命令）
```

## 关键技术点

### 1. gnome-terminal 多 tab 的 `--` 解析陷阱

直接 `gnome-terminal --tab -- cmd1 --tab -- cmd2 ...` 在 Ubuntu 22.04 上不稳定——`--` 会终止 gnome-terminal 的全局参数解析。

**解决**：先用 `gnome-terminal -- bash bootstrap.sh` 打开**一个** tab，再从该 tab **内部** 异步调用 `gnome-terminal --tab`。从已有窗口内部发起的 `--tab` 会自动追加到同一窗口。

### 2. 多行命令的历史回溯

bash 历史文件普通格式以行为单位，多行命令会被拆成多条历史。

**解决**：写入 **时间戳前缀格式**：

```
#1700000000
ros2 run realsense2_camera ... --ros-args \
    -p rgb_camera.color_profile:=640x480x60 \
    -p align_depth.enable:=true
#1700000001
cd ~/handeye_ws/
```

通过环境变量 `HISTFILE`、`HISTTIMEFORMAT="%F %T "` 让 bash 启动时按时间戳分块加载，多行命令作为**单一历史条目**进入。

### 3. tab 标题被 PS1 覆盖

Ubuntu 默认 `.bashrc` 包含：

```bash
PS1='\[\e]0;\u@\h: \w\a\]...'    # 每次提示符都会重设标题
```

**解决**：在 rcfile 中把自定义标题追加到 PS1 末尾：

```bash
PS1+='\[\e]0;启动机械臂节点\a\]'
```

终端按顺序处理多个 OSC 0 转义，**最后一个胜出**。

### 4. 阻塞命令与交互式接管

ROS2 launch 等长驻命令运行时终端被占用；中断后需要回到交互式 shell 并保留历史。

**解决**：用 `exec bash --rcfile FILE -i` 替代 `exec bash`，让新进程成为交互式 bash 并通过 rcfile 加载所有历史。

## 环境要求

- Ubuntu 22.04 (gnome-terminal 3.44+)
- Bash 5.x

## 排错

| 现象 | 可能原因 | 排查 |
|------|----------|------|
| 没有窗口出现 | gnome-terminal 未安装 / `$DISPLAY` 未设置 | `which gnome-terminal && echo $DISPLAY` |
| 窗口一闪而过 | 命令执行错误且 `set +e` 未生效 | 在某个命令后加 `#:hist` 测试隔离 |
| 标题没显示 | 用户 `.bashrc` 用 PROMPT_COMMAND 抢标题 | 检查 `echo $PROMPT_COMMAND` |
| `↑` 看不到历史 | `.bashrc` 设置 `HISTSIZE=0` 等 | rcfile 中已强制重置，更新到最新版脚本 |
| `#:Ns` / `#:hist` 不生效 | 写在了多行命令的非最后一行 | 注解只识别在不带 `\` 的行尾 |

## 许可

随意使用、修改、分发。
