#!/bin/sh
# Run inside the target image with the CI release snapshot mounted at /expected.
set -eu

check_version() {
    expected_version="$1"
    shift
    tool_output="$("$@" 2>&1)" || { printf '%s\n' "$tool_output" >&2; return 1; }
    printf '%s\n' "$tool_output" | python3 -c '
import re, sys
expected = re.escape(sys.argv[1])
sys.exit(not re.search(r"(?<![\w.])" + expected + r"(?![\w.-])", sys.stdin.read()))
' "$expected_version" || {
        printf 'Expected %s from %s; got %s\n' "$expected_version" "$*" "$tool_output" >&2
        return 1
    }
}

for tool in nuclei httpx subfinder katana; do
    check_version "$(cat "/expected/$tool")" "$tool" -version
done
ffuf_version="$(cat /expected/ffuf)"
check_version "ffuf version: ${ffuf_version#v}" ffuf -V
check_version "v$(cat /expected/opencode)" opencode --version
dalfox_package_version="$(dpkg-query -W -f='${Version}' dalfox)"
test "${dalfox_package_version%-*}" = '3.2.4'
test -x "$(command -v dalfox)"
check_version "$(cat /expected/bbot)" bbot --version
check_version "$(cat /expected/sqlmap)" sqlmap --version
for tool in curl wget nmap jq; do "$tool" --version >/dev/null; done
python3 -c 'import bs4, lxml.etree, requests, urllib3'
cmp /expected/templates "$NUCLEI_TEMPLATES_DIR/.source-revision"
test -d "$NUCLEI_TEMPLATES_DIR/http"
test "$(playwright --version)" = 'Version 1.65.1'
test "$(playwright-mcp --version)" = 'Version 0.0.86'
test "$(playwright-cli --version)" = '0.1.25'
node -e 'const {chromium} = require("playwright"); (async () => {
    const browser = await chromium.launch();
    console.log("Bundled Chromium:", browser.version());
    await browser.close();
})().catch(error => { console.error(error); process.exitCode = 1; });'
