#!/bin/bash
# Собирает версию для Windows (на Mac, Linux или Windows с .NET SDK 8) и складывает её в windows/dist.
set -euo pipefail
cd "$(dirname "$0")"
DOTNET="${DOTNET:-$(command -v dotnet || echo ~/.dotnet/dotnet)}"
"$DOTNET" run --project tests -c Release          # тесты логики редактора
"$DOTNET" build Screenshot.csproj -c Release -nologo -v q
rm -rf dist && mkdir dist
cp bin/Release/net48/Screenshot.exe dist/
cp install.cmd uninstall.cmd README.txt dist/
# Windows ждёт в .cmd окончания строк CRLF
for f in dist/*.cmd dist/README.txt; do perl -pi -e 's/\r?\n/\r\n/' "$f"; done
(cd dist && rm -f ../Screenshot-Windows.zip && zip -q ../Screenshot-Windows.zip *)
# Portable: тот же exe + portable.ini (без реестра и автозапуска)
rm -rf dist-portable && mkdir -p dist-portable/Screenshot
cp bin/Release/net48/Screenshot.exe portable.ini dist-portable/Screenshot/
cp README-portable.txt dist-portable/Screenshot/README.txt
for f in dist-portable/Screenshot/*.ini dist-portable/Screenshot/*.txt; do perl -pi -e 's/\r?\n/\r\n/' "$f"; done
(cd dist-portable && rm -f ../Screenshot-Windows-Portable.zip && zip -qr ../Screenshot-Windows-Portable.zip Screenshot)
echo "Готово: $(pwd)/Screenshot-Windows.zip и $(pwd)/Screenshot-Windows-Portable.zip"
