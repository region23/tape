# Выпуск версии

Нужны сертификат **Developer ID Application** в связке ключей и профиль нотаризации. Профиль создаётся один раз, пароль вводится в терминале и хранится в Keychain.

```sh
xcrun notarytool store-credentials tape
```

1. Поднимите `VERSION` в [about.blood](../about.blood), выполните проверки из [README](../README.md#повторяемые-проверки) и закоммитьте.
2. `scripts/release.sh` собирает, подписывает и отправляет приложение на проверку Apple. В `build/release/ВЕРСИЯ` появятся архив и готовый cask. Скрипт ничего не публикует.
3. Опубликуйте тег `vВЕРСИЯ` и релиз с архивом. Tape сравнивает номер тега со своей версией.
4. Скопируйте `tape.rb` в `Casks` репозитория `region23/homebrew-tap`. Проверьте установку командой `brew install --cask region23/tap/tape`.

Сайт публикуется вручную действием «Site» в GitHub Actions. Изображения для него обновляет `scripts/site.sh`.
