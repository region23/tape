# Выпуск версии

Нужны сертификат **Developer ID Application** в связке ключей и профиль нотаризации. Профиль создаётся один раз, пароль вводится в терминале и хранится в Keychain.

```sh
xcrun notarytool store-credentials tape
```

1. Поднимите `VERSION` в [about.blood](../about.blood), выполните [проверки](build.md#проверки) и закоммитьте.
2. Подготовьте [расширенную сборку](speech.md#расширенная-сборка) с `TAPE_VOICE_MODELS=1`. Команда `TAPE_VOICE_MODELS=1 scripts/release.sh` собирает, подписывает и отправляет приложение на проверку Apple. В `build/release/ВЕРСИЯ` появятся архив и готовый cask. Скрипт ничего не публикует.
3. Опубликуйте тег `vВЕРСИЯ` и релиз с архивом. Tape сравнивает номер тега со своей версией.
4. Скопируйте `tape.rb` в `Casks` репозитория `region23/homebrew-tap`. Проверьте установку командой `brew install --cask region23/tap/tape`.

## Windows

1. Соберите `build/windows` по [инструкции](windows.md#сборка). Для релиза задайте `TAPE_VOICE_MODELS=1` при запуске обоих скриптов `scripts/windows-ml.sh` и `scripts/windows-cross.sh`. Проверьте сборку в Windows 11.
2. `scripts/windows-package.sh` создаст в `build/release/ВЕРСИЯ` архив и `tape.json`. Добавьте архив к тому же релизу.
3. Скопируйте `tape.json` в `bucket` репозитория `region23/scoop-bucket`.

## Сайт

Сайт публикуется вручную действием «Site» в GitHub Actions. Изображения для сайта и README с придуманными встречами делает сценарий `--smoke-llm`, файлы `site-*.png`. Команда `scripts/site.sh ПАПКА` раскладывает их по местам.
