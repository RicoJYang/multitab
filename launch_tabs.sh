#!/bin/bash
# launch_tabs.sh
# 用法: ./launch_tabs.sh [配置文件路径]

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${1:-"$SCRIPT_DIR/tabs.conf"}"
TERMINAL="${TERMINAL:-gnome-terminal}"

if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "错误：配置文件不存在：$CONFIG_FILE" >&2
    echo "用法：$0 [配置文件]" >&2
    exit 1
fi

if ! command -v "$TERMINAL" &>/dev/null; then
    echo "错误：找不到终端程序 '$TERMINAL'" >&2
    exit 1
fi

declare -a TITLES=()
declare -a SCRIPTS=()

current_title=""
declare -a current_cmds=()
declare -a current_delays=()    # 平行数组：每行的延迟秒数
declare -a current_histonly=()  # 平行数组：标记仅写入历史，不执行
current_workdir=""

save_tab() {
    [[ -z "$current_title" ]] && return

    # 合并 \ 续行为逻辑命令
    local -a logical_cmds=()
    local -a logical_delays=()
    local -a logical_histonly=()
    local buf="" hist_flag="" i

    for i in "${!current_cmds[@]}"; do
        if [[ -n "$buf" ]]; then
            buf+=$'\n'"${current_cmds[$i]}"
        else
            buf="${current_cmds[$i]}"
        fi
        # 续行中任一行带 #:hist 都视为整体仅入历史
        [[ "${current_histonly[$i]}" == "1" ]] && hist_flag="1"

        if [[ ! "${current_cmds[$i]}" =~ \\[[:space:]]*$ ]]; then
            logical_cmds+=("$buf")
            logical_delays+=("${current_delays[$i]}")
            logical_histonly+=("$hist_flag")
            buf=""
            hist_flag=""
        fi
    done
    [[ -n "$buf" ]] && {
        logical_cmds+=("$buf")
        logical_delays+=("")
        logical_histonly+=("$hist_flag")
    }

    local histfile rcfile tabscript ts
    histfile=$(mktemp /tmp/tab_hist_XXXXXX)
    rcfile=$(mktemp /tmp/tab_rc_XXXXXX)
    tabscript=$(mktemp /tmp/tab_XXXXXX.sh)

    # ── 预生成 HISTFILE（时间戳格式，bash 原生支持多行命令） ──
    # 格式：每条历史前面一行 #<timestamp>，后面是命令体（可以多行）
    # 配合 HISTTIMEFORMAT 非空，bash 会把每段视为单一历史条目
    ts=$(date +%s)
    if [[ -n "$current_workdir" ]]; then
        {
            echo "#$ts"
            echo "cd $current_workdir"
        } >> "$histfile"
        ts=$((ts + 1))
    fi
    for lcmd in "${logical_cmds[@]}"; do
        echo "#$ts" >> "$histfile"
        printf '%s\n' "$lcmd" >> "$histfile"
        ts=$((ts + 1))
    done

    # ── RC 文件：bash 启动时执行，作为 .bashrc 替代 ──
    {
        echo "set +e"
        # 退出时自动清理临时文件（trap 不会污染交互式历史）
        printf "trap 'rm -f %q %q' EXIT\n" "$rcfile" "$histfile"
        echo "[[ -f ~/.bashrc ]] && source ~/.bashrc 2>/dev/null || true"
        # 显式重置历史相关变量，防止 .bashrc 误覆盖
        echo "HISTSIZE=10000"
        echo "HISTFILESIZE=10000"
        echo "HISTCONTROL="
        echo 'HISTTIMEFORMAT="%F %T "'
        # 把 tab 标题追加到 PS1 末尾，覆盖 .bashrc 设置的动态标题
        # PS1 渲染时多个 \[\e]0;X\a\] 按顺序处理，最后一个胜出
        printf "PS1+='\\\\[\\\\e]0;%s\\\\a\\\\]'\n" "$current_title"
        # 双保险：再用 history -s 注入一遍（直接操作内存历史链）
        [[ -n "$current_workdir" ]] && printf 'history -s %q\n' "cd $current_workdir"
        for lcmd in "${logical_cmds[@]}"; do
            printf 'history -s %q\n' "$lcmd"
        done
    } > "$rcfile"

    # ── Tab 启动脚本 ──
    {
        echo "#!/bin/bash"
        echo "set +e"
        printf 'printf "\\033]0;%s\\007"\n' "$current_title"
        echo "[[ -f ~/.bashrc ]] && source ~/.bashrc 2>/dev/null || true"
        [[ -n "$current_workdir" ]] && echo "cd $current_workdir"
        for i in "${!logical_cmds[@]}"; do
            # #:hist 标记的命令跳过执行（但已写入历史）
            if [[ "${logical_histonly[$i]}" == "1" ]]; then
                continue
            fi
            printf '%s\n' "${logical_cmds[$i]}"
            if [[ -n "${logical_delays[$i]}" ]]; then
                echo "echo '  [→ 延迟 ${logical_delays[$i]}s ...]'"
                echo "sleep ${logical_delays[$i]}"
            fi
        done
        # 通过环境变量传 HISTFILE/HISTTIMEFORMAT/HISTSIZE，bash 启动时即按此加载
        printf 'HISTFILE=%q HISTTIMEFORMAT=%q HISTSIZE=10000 exec bash --rcfile %q -i\n' \
            "$histfile" "%F %T " "$rcfile"
    } > "$tabscript"
    chmod +x "$tabscript"

    TITLES+=("$current_title")
    SCRIPTS+=("$tabscript")

    current_title=""
    current_workdir=""
    current_cmds=()
    current_delays=()
    current_histonly=()
}

while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ -z "${line// }" ]] && continue

    if [[ "$line" =~ ^\[tab:(.+)\]$ ]]; then
        _match="${BASH_REMATCH[1]}"
        save_tab
        current_title="$_match"
        current_workdir=""
        current_cmds=()
        current_delays=()
        current_histonly=()
    elif [[ "$line" =~ ^workdir[[:space:]]*=[[:space:]]*(.+)$ ]]; then
        current_workdir="${BASH_REMATCH[1]}"
    else
        if [[ -n "$current_title" ]]; then
            _delay=""
            _histonly=""
            # 优先识别 #:hist（仅入历史，不执行）
            if [[ "$line" =~ ^(.*[^[:space:]])[[:space:]]+#:hist[[:space:]]*$ ]]; then
                line="${BASH_REMATCH[1]}"
                _histonly="1"
            # 否则识别 #:Ns（执行完后延迟）
            elif [[ "$line" =~ ^(.*[^[:space:]])[[:space:]]+#:[[:space:]]*([0-9]+\.?[0-9]*)[[:space:]]*s?[[:space:]]*$ ]]; then
                line="${BASH_REMATCH[1]}"
                _delay="${BASH_REMATCH[2]}"
            fi
            current_cmds+=("$line")
            current_delays+=("$_delay")
            current_histonly+=("$_histonly")
        fi
    fi
done < "$CONFIG_FILE"

save_tab

if [[ ${#TITLES[@]} -eq 0 ]]; then
    echo "错误：配置文件中没有定义任何 tab" >&2
    exit 1
fi

echo "正在打开 ${#TITLES[@]} 个标签页..."

# Bootstrap：第一个 tab 启动后，从 gnome-terminal 内部再追加其余 tab
# 从已有窗口内部发起的 gnome-terminal --tab 会自动追加到同一窗口
bootscript=$(mktemp /tmp/tab_boot_XXXXXX.sh)
{
    echo "#!/bin/bash"
    echo "set +e"
    echo "("
    echo "  sleep 0.8"
    for s in "${SCRIPTS[@]:1}"; do
        printf '  gnome-terminal --tab -- bash %q\n' "$s"
        echo "  sleep 0.15"
    done
    echo ") &"
    printf 'exec bash %q\n' "${SCRIPTS[0]}"
} > "$bootscript"
chmod +x "$bootscript"

gnome-terminal -- bash "$bootscript"
status=$?

if [[ $status -ne 0 ]]; then
    echo "错误：gnome-terminal 启动失败（退出码：$status）" >&2
    rm -f "$bootscript" "${SCRIPTS[@]}"
    exit 1
fi
