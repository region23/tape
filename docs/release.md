# Выпуск версии

Для сборки Tape 0.2.1 нужен [Blood 0.0.30](https://github.com/anomalyco/blood/releases/tag/v0.0.30). Подготовьте [четыре адаптера](speech.md#установка-на-macos-arm64) и тестовые веса TinyASR-RU-IT v2 и остальных моделей. На всех платформах в `.speech` распространяются только программы, библиотеки и лицензии из [списка файлов](../scripts/speech-runtime.txt).

Сначала подготовьте черновик GitHub Release с архивами Mac и Windows и двумя пакетами Ubuntu. Публикация стабильного релиза запускает обновление репозитория APT.

Перед публикацией проверьте доступность [релиза моделей](https://github.com/region23/tape-models/releases/tag/models-2) и [первый запуск](model-manager.md) с пустым хранилищем в отдельной тестовой учётной записи. Дождитесь загрузки шести базовых файлов (76,01 МиБ), повторите распознавание без сети и проверьте установку и удаление дополнительных моделей. Локальные проверки с `TAPE_MODELS_DIR` пропускают загрузку.

## macOS

Нужны сертификат **Developer ID Application** в связке ключей и профиль нотаризации. Профиль создаётся один раз, пароль вводится в терминале и хранится в Keychain.

```sh
xcrun notarytool store-credentials tape
```

1. Поднимите `VERSION` в [about.blood](../about.blood), выполните [проверки](build.md#проверки) и закоммитьте.
2. Команда `scripts/release.sh` собирает, подписывает и отправляет приложение на проверку Apple. В `build/release/ВЕРСИЯ` появятся архив и готовый cask. Скрипт ничего не публикует.
3. Опубликуйте тег `vВЕРСИЯ` и релиз с архивом. Tape сравнивает номер тега со своей версией.
4. Скопируйте `tape.rb` в `Casks` репозитория `region23/homebrew-tap`. Проверьте установку командой `brew install --cask region23/tap/tape`.

## Windows

1. Соберите `build/windows` по [инструкции](windows.md#сборка). Проверьте сборку в Windows 11.
2. `scripts/windows-package.sh` создаст в `build/release/ВЕРСИЯ` архив и `tape.json`. Добавьте архив к тому же релизу.
3. Скопируйте `tape.json` в `bucket` репозитория `region23/scoop-bucket`.

## Ubuntu 24.04

1. На каждой архитектуре по [инструкции Linux](linux.md) выполните `scripts/linux.sh`, `scripts/linux-test.sh` и `scripts/linux-package.sh`. Убедитесь, что у пакетов одна версия и ревизия. Приложите к релизу `tape-recorder_ВЕРСИЯ-РЕВИЗИЯ_amd64.deb` и `tape-recorder_ВЕРСИЯ-РЕВИЗИЯ_arm64.deb`. На одну версию нужен ровно один комплект. Для новых байтов увеличивайте версию пакета.
2. При публикации стабильного тега `vВЕРСИЯ` действие [Ubuntu APT](../.github/workflows/apt.yml) скачает оба вложения. [Скрипт](../scripts/apt-repository.sh) проверит архитектуры, версии, неизменность ранее опубликованных файлов и запрет отката. Он создаст индексы для `noble/main`, подпишет их и проверит подписи. Если вложений не хватает, прежний репозиторий продолжит работать.
3. Действие отправит обновление в [region23/apt](https://github.com/region23/apt). Дождитесь публикации GitHub Pages из корня ветки `main`. Проверьте `sudo apt update` и `apt-cache policy tape-recorder` на Ubuntu. При добавлении пакетов после публикации или повторном запуске используйте `gh workflow run apt.yml --repo region23/tape --ref main -f tag=vВЕРСИЯ`.

В GitHub Actions проекта Tape настроены секреты `TAPE_APT_SIGNING_KEY` для подписи и `TAPE_APT_DEPLOY_KEY` для записи только в репозиторий пакетов. Открытый ключ встроен в [tape.sources](../site/tape.sources). Для ротации сначала распространите новый ключ среди установленных клиентов. Удаление прежнего ключа до перехода пользователей прервёт их обновления.

## Flatpak

Tape публикует свой подписанный репозиторий по адресу `https://tape.makeitbeta.ru/flatpak/`. Установочный файл [tape.flatpakref](../site/tape.flatpakref) содержит открытый ключ и адрес Flathub для загрузки среды GNOME. Команды для пользователей приведены в [инструкции Linux](linux.md#установка-через-flatpak).

1. Обновите номер версии и описание выпуска в [AppStream](../flatpak/io.github.region23.Tape.metainfo.xml). В Ubuntu 24.04 на x86-64 и ARM64 соберите и проверьте Tape по [инструкции](linux.md#сборка-из-исходников). Для каждой архитектуры выполните команды ниже от обычного пользователя.

   ```sh
   sudo apt install flatpak appstream-compose desktop-file-utils librsvg2-common dpkg-dev evolution-data-server-common
   flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
   flatpak install --user org.gnome.Platform//51
   scripts/flatpak.sh
   ```

2. На отдельной машине Linux с Flatpak, OSTree и GnuPG соберите в одном рабочем каталоге исходники этой версии, `build/flatpak-x86_64` и `build/flatpak-aarch64`. Для обновления восстановите предыдущий подписанный архив в `build/flatpak-repo`, предварительно сверив его с [контрольной суммой](../flatpak/repository.sha256). Для первого выпуска оставьте этот каталог пустым.
3. Проверьте происхождение и содержимое обеих сборок. Запустите [scripts/flatpak-repository.sh](../scripts/flatpak-repository.sh) с `GNUPGHOME`, указывающим на локальное хранилище ключа Flatpak. Скрипт проверяет совпадение открытого ключа с установочным файлом, подписывает обе сборки и индексы, создаёт архив и контрольную сумму в `build/`. Приватный ключ и сертификат отзыва храните отдельно от проекта.
4. Добавьте к релизу `vВЕРСИЯ` два файла — `Tape-ВЕРСИЯ-flatpak-repo.tar.gz` и его `.sha256`. Скопируйте содержимое файла с суммой в `flatpak/repository.sha256`. Опубликуйте изменения в основной ветке и запустите «Site» с проверкой Flatpak. Действие загрузит закреплённый архив, сверит сумму, установит приложение на чистой системе x86-64 и проверит запуск в Xvfb до развёртывания сайта.
5. Проверьте установку по ссылке с сайта на обеих архитектурах, затем `flatpak update --user io.github.region23.Tape` на системе с предыдущей версией. Подпись приложения и индексов должна проверяться без отключения GPG.

## Сайт

Сайт публикуется вручную действием «Site» в GitHub Actions. Изображения для сайта и README с придуманными встречами делает сценарий `--smoke-llm`, файлы `site-*.png`. Команда `scripts/site.sh ПАПКА` раскладывает их по местам.
