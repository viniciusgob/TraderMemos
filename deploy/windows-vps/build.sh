#!/usr/bin/env bash
# Builds a self-contained TraderMemos bundle for a Windows VPS (amd64):
#   dist/TraderMemos-windows/
#     tradermemos-api.exe   Go API (pure-Go SQLite, no CGO)
#     caddy.exe             static web + same-origin /api proxy (like nginx in Docker)
#     web/                  built SPA
#     Caddyfile, install.ps1, run-api.ps1, uninstall.ps1, .env.example
#     mql5/Services/TraderMemosSync.mq5
# and zips it to dist/TraderMemos-windows.zip.
#
# Run from anywhere on macOS/Linux with Go + pnpm (mise exec -- ./deploy/windows-vps/build.sh).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/dist/TraderMemos-windows"
CADDY_VERSION="${CADDY_VERSION:-2.10.2}"

VERSION="$(cat "$ROOT/VERSION" 2>/dev/null || echo dev)"
COMMIT="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
BUILD_TIME="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

rm -rf "$OUT" "$HERE/dist/TraderMemos-windows.zip"
mkdir -p "$OUT"

echo "==> API (windows/amd64)"
(
	cd "$ROOT/api"
	CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build \
		-ldflags "-s -w -X github.com/tradermemos/api/internal/version.Version=${VERSION} -X github.com/tradermemos/api/internal/version.Commit=${COMMIT} -X github.com/tradermemos/api/internal/version.BuildTime=${BUILD_TIME}" \
		-o "$OUT/tradermemos-api.exe" ./cmd/server
)

echo "==> Web"
(
	cd "$ROOT/web"
	VITE_APP_VERSION="$VERSION" VITE_APP_BUILD="$COMMIT" pnpm run build
)
cp -R "$ROOT/web/dist" "$OUT/web"

echo "==> Caddy ${CADDY_VERSION} (windows/amd64)"
CACHE="$HERE/.cache"
mkdir -p "$CACHE"
ZIP="$CACHE/caddy_${CADDY_VERSION}_windows_amd64.zip"
if [[ ! -f "$ZIP" ]]; then
	curl -fsSL -o "$ZIP" \
		"https://github.com/caddyserver/caddy/releases/download/v${CADDY_VERSION}/caddy_${CADDY_VERSION}_windows_amd64.zip"
fi
unzip -q -o "$ZIP" caddy.exe -d "$OUT"

echo "==> Scripts + MQL5"
cp "$HERE/Caddyfile" "$HERE/install.ps1" "$HERE/run-api.ps1" "$HERE/uninstall.ps1" \
	"$HERE/env.example" "$HERE/LEIA-ME.md" "$OUT/"
mv "$OUT/env.example" "$OUT/.env.example"
mkdir -p "$OUT/mql5/Services"
cp "$HERE/mql5/Services/TraderMemosSync.mq5" "$OUT/mql5/Services/"

# Compile the service with the macOS MetaTrader 5 (Wine) when it is installed,
# so the bundle ships a ready .ex5. Otherwise compile it in MetaEditor on the VPS.
WINEPREFIX_MT5="$HOME/Library/Application Support/net.metaquotes.wine.metatrader5"
WINE_MT5="/Applications/MetaTrader 5.app/Contents/SharedSupport/wine/bin/wine"
MT5_DIR="$WINEPREFIX_MT5/drive_c/Program Files/MetaTrader 5"
if [[ -x "$WINE_MT5" && -f "$MT5_DIR/metaeditor64.exe" ]]; then
	echo "==> Compilando TraderMemosSync.mq5 (MetaEditor via Wine)"
	SVC="$MT5_DIR/MQL5/Services/TraderMemos"
	mkdir -p "$SVC"
	cp "$HERE/mql5/Services/TraderMemosSync.mq5" "$SVC/"
	rm -f "$SVC/TraderMemosSync.ex5" "$SVC/sync.log"
	(cd "$MT5_DIR" && WINEPREFIX="$WINEPREFIX_MT5" WINEDEBUG=-all "$WINE_MT5" metaeditor64.exe \
		"/compile:MQL5\\Services\\TraderMemos\\TraderMemosSync.mq5" \
		"/log:MQL5\\Services\\TraderMemos\\sync.log" >/dev/null 2>&1) || true
	if iconv -f UTF-16LE -t UTF-8 "$SVC/sync.log" 2>/dev/null | grep -q "Result: 0 errors"; then
		cp "$SVC/TraderMemosSync.ex5" "$OUT/mql5/Services/"
	else
		echo "    aviso: compilação falhou; o pacote leva só o .mq5" >&2
	fi
fi

(cd "$HERE/dist" && zip -qr TraderMemos-windows.zip TraderMemos-windows)
echo "==> $HERE/dist/TraderMemos-windows.zip"
