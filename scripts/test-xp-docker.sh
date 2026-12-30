#!/usr/bin/env bash
# Build XP smoke binaries and run them inside dockur/windows VERSION=xp.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
XP_DIR="$ROOT/docker/xp"
SHARED="$XP_DIR/shared"
RESULT="$SHARED/result.txt"
SMOKE_OUT="$SHARED/smoke.out"
SMOKE_EXIT="$SHARED/smoke.exit"
SMOKE_LOG="$SHARED/smoke.log"
SMOKE_REPORT="$SHARED/smoke-report.txt"

show_smoke_artifacts() {
  if [[ -f "$SMOKE_LOG" ]]; then
    echo "---- smoke.log (open this in the IDE for full guest output) ----"
    cat "$SMOKE_LOG"
    echo "----------------------------------------------------------------"
  fi
  if [[ -f "$SMOKE_OUT" ]]; then
    echo "---- smoke.out ----"
    cat "$SMOKE_OUT"
    echo "-------------------"
  else
    echo "smoke.out not found at $SMOKE_OUT" >&2
  fi
  if [[ -f "$SMOKE_EXIT" ]]; then
    echo "smoke.exit: $(tr -d '[:space:]' < "$SMOKE_EXIT")"
  fi
  if [[ -f "$SMOKE_REPORT" ]]; then
    echo "host report: $SMOKE_REPORT"
  fi
}

write_smoke_report() {
  local status="$1"
  local exit_code="unknown"
  if [[ -f "$SMOKE_EXIT" ]]; then
    exit_code="$(tr -d '[:space:]' < "$SMOKE_EXIT" || true)"
  fi
  {
    echo "go-legacy-winxp XP Docker smoke report"
    echo "timestamp=$(date -Iseconds)"
    echo "result=$status"
    echo "exit=$exit_code"
    echo ""
    echo "--- smoke.out (guest stdout+stderr) ---"
    if [[ -f "$SMOKE_OUT" ]]; then
      cat "$SMOKE_OUT"
    else
      echo "(missing)"
    fi
    echo ""
    echo "--- smoke.log (guest bundle) ---"
    if [[ -f "$SMOKE_LOG" ]]; then
      cat "$SMOKE_LOG"
    else
      echo "(missing)"
    fi
  } > "$SMOKE_REPORT"
}

validate_smoke_output() {
  local status="$1"
  local exit_code

  if [[ ! -f "$SMOKE_OUT" ]]; then
    echo "PASS reported but smoke.out is missing" >&2
    return 1
  fi

  if ! grep -Fq "go-legacy-winxp smoke ok" "$SMOKE_OUT"; then
    echo "smoke.out missing success marker (guest may have crashed)" >&2
    return 1
  fi

  if ! grep -Eq 'smoke: [0-9]+ checks passed' "$SMOKE_OUT"; then
    echo "smoke.out missing checks-passed summary" >&2
    return 1
  fi

  check_count="$(grep -Eo 'smoke: [0-9]+ checks passed' "$SMOKE_OUT" | tail -1 | grep -Eo '[0-9]+')"
  if [[ -z "$check_count" || "$check_count" -lt 60 ]]; then
    echo "smoke.out reports only ${check_count:-0} checks (expected at least 60)" >&2
    return 1
  fi

  if ! grep -Fq "smoke: all checks passed" "$SMOKE_OUT"; then
    echo "smoke.out missing final success marker (guest may have crashed early)" >&2
    return 1
  fi

  if ! grep -Fq "goarch=386" "$SMOKE_OUT"; then
    echo "smoke.out missing goarch=386" >&2
    return 1
  fi

  if ! grep -Eq 'check time_zone:' "$SMOKE_OUT" || ! grep -Fq "init_rfc3339=" "$SMOKE_OUT"; then
    echo "smoke.out missing time_zone check (issue 10 regression)" >&2
    return 1
  fi

  if ! grep -Fq "check time_json: ok" "$SMOKE_OUT"; then
    echo "smoke.out missing time_json check (issue 10 regression)" >&2
    return 1
  fi

  if [[ -f "$SHARED/reticulum-go-winxp.exe" ]]; then
    if [[ ! -f "$SHARED/reticulum.out" ]] && ! grep -Fq "reticulum-go --version ok" "$SMOKE_OUT"; then
      echo "reticulum-go was staged but guest did not report version output" >&2
      return 1
    fi
    if ! grep -Fq "reticulum-go" "$SMOKE_OUT"; then
      echo "smoke.out missing reticulum-go version marker" >&2
      return 1
    fi
  fi

  if [[ -f "$SMOKE_EXIT" ]]; then
    exit_code="$(tr -d '[:space:]' < "$SMOKE_EXIT" || true)"
    if [[ "$status" == "PASS" && "$exit_code" != "0" ]]; then
      echo "PASS reported but smoke.exit is $exit_code" >&2
      return 1
    fi
  elif [[ "$status" == "PASS" ]]; then
    echo "PASS reported but smoke.exit is missing" >&2
    return 1
  fi

  return 0
}

resolve_storage_dir() {
  local storage="$XP_DIR/storage"
  if [[ -n "${XP_STORAGE:-}" ]]; then
    echo "$XP_STORAGE"
    return
  fi
  if [[ -L "$storage" ]]; then
    storage="$(readlink -f "$storage")"
  fi
  echo "$storage"
}

setup_storage_dir() {
  local storage_fs alt candidates avail
  storage_fs="$(df -T "$XP_DIR" | awk 'NR==2 {print $2}')"
  candidates=()
  if [[ "$storage_fs" == "btrfs" ]]; then
    candidates+=(/var/tmp/go-legacy-winxp-xp-storage /tmp/go-legacy-winxp-xp-storage)
  else
    candidates+=("$XP_DIR/storage")
  fi
  for alt in "${candidates[@]}"; do
    avail="$(df -BG "$(dirname "$alt")" | awk 'NR==2 {gsub(/G/,"",$4); print $4}')"
    if [[ "${avail:-0}" -ge 12 ]]; then
      mkdir -p "$alt"
      export XP_STORAGE="$alt"
      echo "using $alt for XP disk (${avail}G free on $(dirname "$alt"))"
      return
    fi
  done
  alt="${candidates[0]}"
  mkdir -p "$alt"
  export XP_STORAGE="$alt"
  echo "warning: low disk space for XP storage, using $alt" >&2
}

has_xp_disk_image() {
  local storage="$1"
  compgen -G "$storage/data.*" >/dev/null \
    || [[ -f "$storage/windows.img" ]] \
    || [[ -f "$storage/windows.base" ]]
}

validate_xp_storage() {
  local storage
  storage="$(resolve_storage_dir)"
  mkdir -p "$storage"

  if has_xp_disk_image "$storage" && [[ ! -f "$storage/windows.boot" ]]; then
    echo "wiping stale XP storage at $storage (disk image without windows.boot)"
    find "$storage" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  fi
}

detect_xp_kvm() {
  local clock=""
  if [[ -n "${XP_KVM:-}" ]]; then
    echo "using XP_KVM=${XP_KVM}"
    export XP_KVM
    return
  fi

  XP_KVM=Y
  if [[ -r /sys/devices/system/clocksource/clocksource0/current_clocksource ]]; then
    clock="$(tr -d '[:space:]' < /sys/devices/system/clocksource/clocksource0/current_clocksource)"
  fi
  if [[ "$clock" == "kvm-clock" ]] || grep -qw hypervisor /proc/cpuinfo; then
    XP_KVM=N
    echo "nested hypervisor detected (clock=${clock:-unknown}), using TCG"
  fi
  if dmesg 2>/dev/null | grep -q 'kvm_spurious_fault'; then
    XP_KVM=N
    echo "host KVM is unsafe (kvm_spurious_fault in dmesg), using TCG"
  fi
  if [[ "$XP_KVM" != [Nn]* && ! -e /dev/kvm ]]; then
    XP_KVM=N
    echo "/dev/kvm missing, using TCG"
  fi
  export XP_KVM
}

# Pick a container runtime. CONTAINER_RUNTIME=docker|podman overrides the
# auto-detection, which prefers docker when it is usable.
RUNTIME="${CONTAINER_RUNTIME:-}"
if [[ -z "$RUNTIME" ]]; then
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    RUNTIME=docker
  elif command -v podman >/dev/null 2>&1 && podman info >/dev/null 2>&1; then
    RUNTIME=podman
  else
    echo "neither docker nor podman is available or permitted for this user" >&2
    exit 1
  fi
fi
if ! "$RUNTIME" info >/dev/null 2>&1; then
  echo "$RUNTIME is not available or not permitted for this user" >&2
  exit 1
fi
COMPOSE=("$RUNTIME" compose -f "$XP_DIR/docker-compose.yml")
echo "container runtime: $RUNTIME"

detect_xp_kvm

KVM_COMPOSE=""
if [[ "${XP_KVM}" != [Nn]* ]]; then
  KVM_COMPOSE="$(mktemp /tmp/go-legacy-winxp-kvm-compose.XXXXXX)"
  cat > "$KVM_COMPOSE" <<'EOF'
services:
  windows-xp:
    devices:
      - /dev/kvm
EOF
  COMPOSE+=(-f "$KVM_COMPOSE")
fi

if [[ -f "$(resolve_storage_dir)/windows.boot" ]]; then
  if [[ "${XP_KVM}" == [Nn]* ]]; then
    TIMEOUT_SECS="${XP_TEST_TIMEOUT:-3600}"
  else
    TIMEOUT_SECS="${XP_TEST_TIMEOUT:-1800}"
  fi
else
  if [[ "${XP_KVM}" == [Nn]* ]]; then
    TIMEOUT_SECS="${XP_TEST_TIMEOUT:-14400}"
  else
    TIMEOUT_SECS="${XP_TEST_TIMEOUT:-7200}"
  fi
fi

"$ROOT/scripts/check-xp-pe.sh" "$XP_DIR/oem"

"$ROOT/scripts/build-reticulum-xp.sh" "$XP_DIR/oem"

rm -f "$RESULT" "$SMOKE_OUT" "$SMOKE_EXIT" "$SMOKE_LOG" "$SMOKE_REPORT" "$SHARED/smoke-amd64.out"
rm -f "$XP_DIR/oem/xp-smoke-amd64.exe" "$SHARED/xp-smoke-amd64.exe"
mkdir -p "$SHARED"
: > "$SHARED/.keep"

"$ROOT/scripts/fetch-xp-iso.sh"

setup_storage_dir

validate_xp_storage

compose_down() {
  if [[ "$RUNTIME" == "podman" ]]; then
    "${COMPOSE[@]}" down >/dev/null 2>&1 || podman rm -f go-legacy-winxp-test >/dev/null 2>&1 || true
  else
    "${COMPOSE[@]}" down --remove-orphans >/dev/null 2>&1 || true
  fi
}

compose_logs() {
  local n="$1"
  if [[ "$RUNTIME" == "podman" ]]; then
    podman logs --tail "$n" go-legacy-winxp-test 2>&1 | tail -n "$n" || true
  else
    "${COMPOSE[@]}" logs --no-color | tail -n "$n" || true
  fi
}

cleanup() {
  local code="$1"
  if [[ "${XP_KEEP:-}" == "1" || "$code" -eq 0 ]]; then
    if [[ -n "$KVM_COMPOSE" ]]; then
      rm -f "$KVM_COMPOSE"
    fi
    echo "leaving guest running, UI at http://127.0.0.1:8006/"
    return
  fi
  compose_down
  if [[ -n "$KVM_COMPOSE" ]]; then
    rm -f "$KVM_COMPOSE"
  fi
}
trap 'cleanup $?' EXIT

echo "starting Windows XP container (web UI on http://127.0.0.1:8006/)"
echo "guest stdout/stderr will be saved to docker/xp/shared/smoke.out and smoke.log"
echo "first boot downloads and installs XP then runs docker/xp/oem/install.bat"
echo "accelerator XP_KVM=${XP_KVM}"
"${COMPOSE[@]}" up -d --build

deadline=$((SECONDS + TIMEOUT_SECS))
echo "waiting up to ${TIMEOUT_SECS}s for PASS/FAIL in $RESULT"
while (( SECONDS < deadline )); do
  if [[ -f "$RESULT" ]]; then
    status="$(tr -d '[:space:]' < "$RESULT" || true)"
    case "$status" in
      PASS|FAIL)
        echo "guest reported: $status"
        write_smoke_report "$status"
        show_smoke_artifacts
        if [[ "$status" == "PASS" ]]; then
          if validate_smoke_output "$status"; then
            echo "Windows XP Docker smoke test passed"
            echo "open $SMOKE_REPORT for the full captured output"
            exit 0
          fi
          echo "Windows XP Docker smoke test failed: output validation" >&2
          compose_logs 80 >&2
          exit 1
        fi
        echo "Windows XP Docker smoke test failed" >&2
        compose_logs 80 >&2
        exit 1
        ;;
      *)
        # Intermediate markers such as "starting" are ignored.
        ;;
    esac
  fi
  sleep 10
done

echo "timed out waiting for XP smoke result" >&2
write_smoke_report "TIMEOUT"
show_smoke_artifacts
compose_logs 120 >&2
exit 1
