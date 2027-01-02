# Сторонние компоненты

В дистрибутив Tape входят адаптеры, библиотеки и лицензии. Веса загружаются отдельно из [Tape Models](https://github.com/region23/tape-models). Для локальной разработки `scripts/speech-setup.sh` подготавливает также веса для проверок.

| Компонент | Для чего | Лицензия |
| --- | --- | --- |
| [TinyASR и TinyLID](https://github.com/dkaraush/tinyasr/tree/c2e03f26442ab2e4b9e14c3919a85eede2f86d84#license), включая модель TinyLID | Движок распознавания речи и определение языка | Apache-2.0, файл `TinyASR-LICENSE` |
| [tinyasr-server](https://github.com/alesha-pro/tinyasr-server/blob/2e45ef69587fa4644ea64aba48ce5c7b118be7d7/patches/tinyasr-engine-v2.patch) | На Mac и Linux ARM64 в `src/kernels.rs` TinyASR внесено исправление индекса ARM i8mm | Apache-2.0, Copyright 2026 alesha-pro, файл `Apache-2.0-LICENSE` |
| [TinyASR-RU-IT v2 от alesha-pro](https://huggingface.co/alesha-pro/TinyASR-RU-IT/tree/f485418f3326d2b9c07fa233f4f529b9678b3b40), дообученная версия [TelegramMessenger/TinyASR](https://huggingface.co/TelegramMessenger/TinyASR) | Веса INT4 для русского, английского и украинского языков из `en-ru-uk.tzf.gz` | [Apache-2.0](https://huggingface.co/alesha-pro/TinyASR-RU-IT/blob/f485418f3326d2b9c07fa233f4f529b9678b3b40/LICENSE), файл `TinyASR-RU-IT-LICENSE` |
| [Silero VAD](https://github.com/snakers4/silero-vad) | Поиск речи в записи | MIT |
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) | Поиск речевых фрагментов и разделение голосов | Apache-2.0 |
| [ONNX Runtime](https://github.com/microsoft/onnxruntime) | Запуск моделей | MIT |
| [FastAEC](https://github.com/realtime-ai/FastAEC), веса из [speech_jaec_aec_16k](https://modelscope.cn/models/iic/speech_jaec_aec_16k) Alibaba Tongyi Lab | Удаление эха из микрофона | Apache-2.0, модель не изменялась |
| [Pyannote Segmentation 3.0](https://github.com/pyannote/pyannote-audio) | Границы реплик | MIT, © 2022 CNRS |
| [WeSpeaker ResNet34](https://github.com/wenet-e2e/wespeaker/blob/master/docs/pretrained.md), обучена на [VoxCeleb](https://mm.kaist.ac.kr/datasets/voxceleb/) | Сравнение голосов | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), модель не изменялась |
| [NVIDIA Nemotron 3 Diarization](https://huggingface.co/nvidia/Nemotron-3-Diarization), [GGUF Q8_0 от sakasegawa](https://huggingface.co/sakasegawa/Nemotron-3-Diarization-GGUF) | Дополнительная модель разделения голосов | OpenMDW-1.1, файл GGUF без изменений, файлы `Nemotron-LICENSE` и `Nemotron-NOTICE` |
| [speech.cpp 0.20.3](https://github.com/nyosegawa/speech.cpp/tree/v0.20.3), [ggml](https://github.com/nyosegawa/ggml/tree/2e0321200c448d94b3528ff69e432125967a8430) | Вызов Sortformer на CPU и Metal | MIT, статическая сборка с файлами speech-LICENSE и ggml-LICENSE |
| [ReDimNet2 B2 VoxCeleb2 LM](https://github.com/PalabraAI/redimnet2/releases/tag/v1.0.0), [исходники](https://github.com/PalabraAI/redimnet2/tree/c5bbe0b76e37df698c403f8844e41304ceab6307) | Дополнительная модель голосовых профилей, экспорт в ONNX с обработкой входного сигнала | Проект MIT, © 2026 Palabra.ai. Уведомления для компонентов обработки сигнала в ReDimNet2-LICENSE и Apache-2.0-LICENSE |
| [Blood](https://github.com/anomalyco/blood) | Язык и стандартная библиотека | MIT |

[FFmpeg](https://ffmpeg.org) устанавливается отдельно и запускается как внешняя программа. У сборок из Homebrew и Scoop лицензия GPL-3.0-or-later.

В Linux Tape динамически подключает GTK 3, GLib/GIO, Cairo, libpulse, libsecret, GStreamer, библиотеки Evolution Data Server, libical-glib и JSON-GLib. Для синтетических примеров сборка вызывает eSpeak NG. В Ubuntu библиотеки устанавливаются как зависимости пакета.

В Flatpak основную часть библиотек, FFmpeg и curl предоставляет среда GNOME. Пакет Tape включает клиентские библиотеки и схему Evolution Data Server, libical, libxml2 и ICU из Ubuntu 24.04 без изменений. Уведомления и лицензии находятся в `/app/share/licenses`, список исходных пакетов и их версий — в `/app/share/licenses/sources.txt`. Исходные тексты доступны в [архиве Ubuntu](https://launchpad.net/ubuntu/noble/+sources) по имени и версии исходного пакета.

Структура стандартного промпта для итогов переведена из [Amanu](https://github.com/gsamat/amanu). Лицензия MIT, © 2026 Andrew Jones, © 2026 Samat Galimov.

## MIT License

- ONNX Runtime — Copyright (c) Microsoft Corporation
- Silero VAD — Copyright (c) 2020-present Silero Team
- Blood — Copyright (c) 2026 Anomaly
- Amanu — Copyright (c) 2026 Andrew Jones, 2026 Samat Galimov

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
