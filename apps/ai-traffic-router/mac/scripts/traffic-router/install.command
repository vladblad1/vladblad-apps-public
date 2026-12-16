#!/bin/bash
# Двойной щелчок в Finder: ставит или обновляет AI Traffic Router (спросит пароль от Мака)
# и открывает его окно. Решение Влада 07.10.2026.
D="$(cd "$(dirname "$0")" && pwd)"
echo "Сейчас Мак спросит пароль. Буквы при вводе не видны — так и должно быть. Потом Enter."
if ! sudo bash "$D/install.sh"; then
  echo
  echo "УСТАНОВКА НЕ УДАЛАСЬ — смотри строки выше. Окно не закрывай, покажи его Claude."
  exit 1
fi
open -a "$HOME/Applications/AI Traffic Router.app" 2>/dev/null
echo "Продолжаю установку. Дождись чек-листа в Терминале."
