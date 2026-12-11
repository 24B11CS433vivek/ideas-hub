#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"
rm -f wrangler.jsonc
git add -A
git commit -m "${1:-update}" || echo "nothing to commit"
git push
npx wrangler pages deploy . --project-name ideas-hub --branch main
