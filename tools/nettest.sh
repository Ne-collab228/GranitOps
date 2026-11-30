#!/bin/sh
# Сетевой автотест кооператива: хост и клиент двумя процессами через 127.0.0.1 (scripts/net_test.gd).
# Использование: sh tools/nettest.sh [--x] [--map=N] [--timeout=СЕК] [--port=N] [--nocheck] [--scenario=mission]
#   --port — порт ENet (по умолчанию 24680), чтобы параллельные прогоны не мешали друг другу
#   по умолчанию оба процесса headless; --x — два окна 802x360 с программным GL (tools/run_x.sh, медленно).
# Логи: $NETTEST_DIR (по умолчанию /tmp/nettest): host.log, client.log. Код возврата 0 — оба PASS, иначе 1.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="${GODOT:-godot}"
DIR="${NETTEST_DIR:-/tmp/nettest}"
MODE=headless
MAP=0
LIMIT=300
CHECK=1
SCEN=""
PORT=24680
for a in "$@"; do
  case "$a" in
    --x) MODE=x ;;
    --map=*) MAP="${a#--map=}" ;;
    --timeout=*) LIMIT="${a#--timeout=}" ;;
    --port=*) PORT="${a#--port=}" ;;
    --nocheck) CHECK=0 ;;
    --scenario=*) SCEN="--scenario=${a#--scenario=}" ;;
    *) echo "неизвестный аргумент: $a"; exit 2 ;;
  esac
done
cd "$ROOT" || exit 2
if [ "$CHECK" = 1 ]; then
  sh tools/check.sh || { echo "NETTEST: check.sh нашёл ошибки — тест не запускаем"; exit 1; }
fi
mkdir -p "$DIR"
rm -f "$DIR/host.log" "$DIR/client.log"
# лимит самого теста (--nettimeout) чуть меньше внешнего, чтобы процессы успели напечатать причину
INNER=$((LIMIT - 10))
PIDS=""
cleanup() {
  for p in $PIDS; do kill "$p" 2>/dev/null; done
  pkill -P $$ 2>/dev/null
}
trap cleanup EXIT INT TERM

run() {  # run <роль> <лог> [доп. аргументы игры]
  role="$1"; log="$2"; shift 2
  if [ "$MODE" = x ]; then
    timeout "$LIMIT" sh tools/run_x.sh --path . --resolution 802x360 -- --nettest="$role" --nettimeout="$INNER" --map="$MAP" --netport="$PORT" $SCEN "$@" >"$log" 2>&1 &
  else
    timeout "$LIMIT" "$G" --headless --path . -- --nettest="$role" --nettimeout="$INNER" --map="$MAP" --netport="$PORT" $SCEN "$@" >"$log" 2>&1 &
  fi
  PIDS="$PIDS $!"
}

run host "$DIR/host.log"
HP=${PIDS# }
sleep 8   # хост должен успеть открыть порт
run client "$DIR/client.log"
CP=${PIDS##* }
wait "$HP"; HR=$?
wait "$CP"; CR=$?

echo "=== host (код $HR) ===";   grep -E "NETTEST|SCRIPT ERROR|NET:" "$DIR/host.log"
echo "=== client (код $CR) ==="; grep -E "NETTEST|SCRIPT ERROR|NET:" "$DIR/client.log"
if grep -q "NETTEST\[host\]: PASS" "$DIR/host.log" && grep -q "NETTEST\[client\]: PASS" "$DIR/client.log" && [ "$HR" = 0 ] && [ "$CR" = 0 ]; then
  echo "NETTEST ИТОГ: PASS (host=$HR client=$CR) логи: $DIR"
  exit 0
fi
echo "NETTEST ИТОГ: FAIL (host=$HR client=$CR) логи: $DIR"
exit 1
