# Сборка и проверки

## Сборка на Mac

Нужны macOS 26 или новее на Apple Silicon, Clang 16+, Blood **0.0.26**, FFmpeg с libmp3lame, Cargo и системный голос Milena. Cargo собирает стороннюю библиотеку TinyASR, голос нужен для тестовых дорожек. Проверки других языков используют голоса Samantha и Daniel.

```sh
blood --version
scripts/speech-setup.sh   # один раз, скачивает модели в .speech
scripts/macos.sh
open build/Tape.app
```

`scripts/speech-setup.sh` сверяет контрольные суммы, подробности есть в [описании моделей](speech.md). `scripts/macos.sh` заново собирает `build/Tape.app` и подписывает его локально. Запускайте именно пакет: без него macOS не выдаст разрешения. После пересборки система может спросить их ещё раз. Подпись Developer ID и проверка Apple относятся к [выпуску версии](release.md).

Сборка для Windows описана [отдельно](windows.md#сборка).

## Проверки

Сначала закройте Tape. Одновременно работает только один экземпляр, поэтому при открытом приложении `--smoke` завершится с кодом 3.

```sh
blood check && blood lint && blood test
scripts/auto-test.sh              # определение звонка на синтетических данных
scripts/instance-test.sh          # повторный запуск во время записи
scripts/speech-test.sh            # распознавание и разделение голосов
python3 scripts/llm_fixture.py    # запросы к языковой модели
build/Tape.app/Contents/MacOS/Tape --smoke "$PWD/build/check-offline"
```

`--smoke` проходит весь путь от меню до расшифровки на образцах речи. Микрофон, календарь и настройки пользователя он не трогает. В указанной папке останутся снимки окон, встреча и, при успехе, `verified.txt`.

Путь с итогами проверяется с локальной моделью без ключа. Укажите её имя, порт и, если нужно, размер контекста:

```sh
build/Tape.app/Contents/MacOS/Tape --smoke-llm "$PWD/build/check-llm" MODEL PORT 65536
```

Результаты последних прогонов записаны в [журнале проверок](verification.md).

## Правила

Версия компилятора и правила разработки указаны в [AGENTS.md](../AGENTS.md), дизайн лежит в [design](../design/), требования в [requirements.md](requirements.md). Иконка собирается из `design/Tape-app-icon.svg` командой `scripts/icon.sh`.
