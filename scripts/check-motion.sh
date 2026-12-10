#!/bin/sh
# 门禁（#296）：常驻动画必须写明何时停止。
# 命中循环/逐帧动画写法的代码行，本行或紧邻上一行必须带 `motion-ok: <何时停止>`，否则失败。
# 纯注释行不算命中；测试目录不扫。三个仓库（kit / mobile / mac）同一份逻辑。
set -eu
cd "$(dirname "$0")/.."

PATTERN='repeatForever|PalmhelmMotion\.shimmer|TimelineView\(\.animation|phaseAnimator|keyframeAnimator|CADisplayLink|\.periodic\(from:.*by: *0?\.[0-9]'
export PATTERN

out=$(git ls-files '*.swift' | grep -vE '(^|/)(Tests?|[A-Za-z]*Tests)/' | while IFS= read -r f; do
  awk -v f="$f" '
    BEGIN { pat = ENVIRON["PATTERN"] }
    $0 ~ pat && $0 !~ /^[ \t]*\/\// && $0 !~ /motion-ok:/ && prev !~ /motion-ok:/ { printf "%s:%d: 缺少 motion-ok: 注释（写明何时停止）\n", f, NR }
    { prev = $0 }
  ' "$f"
done)

if [ -n "$out" ]; then printf '%s\n' "$out"; exit 1; fi
echo "motion gate: ok"
