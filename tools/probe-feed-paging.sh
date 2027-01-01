#!/usr/bin/env bash
# 探针: 动态翻页的「返回条数 ≠ 请求的 limit」—— 关注页艺人模式丢历史的根因证据.
#
# 为什么需要它: `/api/event/get/{uid}` 实测单页常**比 limit 少**回(limit=30 时
# 17/29 都用过), 而 UI 过去按「返回条数 >= 30 才算满页, 才允许翻下一页」判断
# ⇒ hasMore 恒 false, 永远看不到历史. 这个脚本把三个可观测量(limit / 实际 count /
# 服务端 more)与「用 oldest_time 真能否回溯到更早」一起打出来, 以后谁再想用条数猜翻页,
# 先跑一遍看数字. 同时也把 more 的可信度当断言: more=true 就必须能真回溯到更早.
#
# 用法:
#   NCM_NET=1 bash tools/probe-feed-paging.sh          # 真打线上接口(会走登录态)
#   UIDS="3375937 6228671" LIMIT=50 NCM_NET=1 bash tools/probe-feed-paging.sh
#
# 口径: 只断言 `count <= limit`(上游可能任何条数), **不断言** count == limit.
# 依赖: 已登录的 NCM_DATA_DIR(默认 = 桌面 App 同一目录, 匿名也能看公开动态).
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
export NCM_DATA_DIR=${NCM_DATA_DIR:-$HOME/.local/share/io.github.xiaquwan1001.MiniNCM}
BIN=${NCM_BIN:-$ROOT/core/target/debug/ncm}
LIMIT=${LIMIT:-30}
# 3375937 / 1922121 / 6228671: 都是动态总量远超一页的账号(limit=30 时 more=true),
# 只有这样的号才能验出「翻页真的到更早」; 总量 <20 的号一页就装完, 这里验不出东西.
UIDS=${UIDS:-3375937 1922121 6228671}

if [ "${NCM_NET:-0}" != "1" ]; then
  echo "SKIP: 需要 NCM_NET=1(会真的请求网易云接口)"
  exit 0
fi

FAILED=0
fail() {
  printf '  FAIL  %s\n' "$1"
  FAILED=1
}

if [ ! -x "$BIN" ]; then
  echo "==> 编译 CLI(需带 user-events 新输出格式)"
  ( cd "$ROOT" && build-slot run ncm:probe -- timeout -k 30 1800 cargo build -p ncm-cli ) || {
    echo "FAIL: cargo build -p ncm-cli 失败"
    exit 1
  }
fi

echo "bin=$BIN"
echo "data_dir=$NCM_DATA_DIR"
echo "limit=$LIMIT"

field() { # field <输出> <键>  => 值(取第一个)
  printf '%s\n' "$1" | grep -o "$2=[-0-9a-z]*" | head -1 | cut -d= -f2
}

for uid in $UIDS; do
  out=$(timeout -k 10 120 "$BIN" user-events "$uid" "$LIMIT" -1 2>&1)
  rc=$?
  if [ $rc -ne 0 ]; then
    fail "uid=$uid 请求失败(退出 $rc): $(printf '%s' "$out" | head -2 | tr '\n' ' ')"
    continue
  fi
  count=$(field "$out" count)
  more=$(field "$out" more)
  last_out=$(field "$out" lasttime_out)
  oldest=$(field "$out" oldest_time)
  printf 'uid=%-12s limit=%-3s count=%-3s more=%-5s lasttime_out=%-15s oldest_time=%s\n' \
    "$uid" "$LIMIT" "${count:-?}" "${more:-?}" "${last_out:-?}" "${oldest:-?}"

  [ -n "$count" ] || { fail "uid=$uid 输出没有 count=（CLI 没换成 page 版？）"; continue; }
  if [ "$count" -gt "$LIMIT" ]; then
    fail "uid=$uid count=$count > limit=$LIMIT"
  fi
  if [ "$count" -eq 0 ]; then
    echo "  (空页: 对方没公开/没有动态 ⇒ more 应为 false) more=${more:-?}"
    [ "${more:-false}" = "false" ] || fail "uid=$uid 空页却 more=$more"
    continue
  fi
  # 单页条数与 limit 不相等: 正是"不能拿满页当判据"的现场(上游常只回 limit-1 条)
  if [ "$count" -lt "$LIMIT" ]; then
    echo "  count=$count < limit=$LIMIT ⇒ 条数不能当满页判据(这正是丢历史的根因)"
  fi

  if [ "${more:-false}" != "true" ]; then
    echo "  more=false ⇒ 上游认为到底了(实测该账号的全部动态已在本页)"
    continue
  fi

  # 用最早一条的 time 当 lasttime 再拉一页: 真的能拿到更早的动态吗?
  out2=$(timeout -k 10 120 "$BIN" user-events "$uid" "$LIMIT" "$oldest" 2>&1)
  rc2=$?
  if [ $rc2 -ne 0 ]; then
    fail "uid=$uid 第二页请求失败(退出 $rc2)"
    continue
  fi
  count2=$(field "$out2" count)
  oldest2=$(field "$out2" oldest_time)
  printf '  page2: lasttime_in=%s count=%-3s oldest_time=%s\n' "$oldest" "${count2:-?}" "${oldest2:-?}"
  if [ "${count2:-0}" -eq 0 ]; then
    fail "uid=$uid more=true 但用 oldest_time=$oldest 回溯是空页"
  elif [ "${oldest2:-0}" -lt "${oldest:-0}" ]; then
    echo "  ✓ 回溯到更早的数据(${oldest2} < ${oldest})"
  else
    fail "uid=$uid 回溯没拿到更早数据(oldest2=${oldest2:-?} >= oldest=${oldest:-?})"
  fi
done

if [ "$FAILED" -ne 0 ]; then
  echo "PROBE FAIL"
  exit 1
fi
echo "PROBE PASS"
exit 0
