#!/usr/bin/env bash
# Sends one message through the Telegram Bot API.
# Usage: notify-telegram.sh <message> (in Telegram's HTML: write &, <, and > in plain text as &amp;, &lt;, and &gt;)
# Required environment variables: TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID.
set -euo pipefail

MESSAGE="${1:-}"

if [[ -z "${MESSAGE}" ]]; then
  echo "Error: Telegram message text is empty." >&2
  exit 1
fi

if [[ -z "${TELEGRAM_BOT_TOKEN:-}" ]]; then
  echo "Error: TELEGRAM_BOT_TOKEN is not set (fill it in .env)." >&2
  exit 1
fi

if [[ -z "${TELEGRAM_CHAT_ID:-}" ]]; then
  echo "Error: TELEGRAM_CHAT_ID is not set (fill it in .env)." >&2
  exit 1
fi

PAYLOAD=$(jq -n \
  --arg chat_id "${TELEGRAM_CHAT_ID}" \
  --arg text "${MESSAGE}" \
  '{chat_id: $chat_id, text: $text, parse_mode: "HTML", disable_web_page_preview: true}')

RESPONSE=$(curl -fsS --max-time 15 \
  -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
  -H "Content-Type: application/json" \
  -d "${PAYLOAD}")

OK=$(echo "${RESPONSE}" | jq -r '.ok // false')
if [[ "${OK}" != "true" ]]; then
  echo "Error: Telegram API returned failure: ${RESPONSE}" >&2
  exit 1
fi
