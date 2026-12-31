# Сторонние компоненты

В репозитории их нет. `scripts/speech-setup.sh` скачивает закреплённые версии и сверяет SHA-256, после чего они попадают в собранное приложение.

| Компонент | Для чего | Лицензия |
| --- | --- | --- |
| [TinyASR и TinyLID](https://github.com/dkaraush/tinyasr/tree/c2e03f26442ab2e4b9e14c3919a85eede2f86d84#license), включая модель TinyLID | Движок распознавания речи и определение языка | Apache-2.0, файл `TinyASR-LICENSE` |
| [TinyASR-RU-IT от alesha-pro](https://huggingface.co/alesha-pro/TinyASR-RU-IT/tree/c3d8df9b27118436ae9df41742723c4b245c2f48), дообученная версия [TelegramMessenger/TinyASR](https://huggingface.co/TelegramMessenger/TinyASR) | Веса INT4 для русского, английского и украинского языков из `en-ru-uk.tzf.gz` | [Apache-2.0](https://huggingface.co/alesha-pro/TinyASR-RU-IT/blob/c3d8df9b27118436ae9df41742723c4b245c2f48/LICENSE), файл `TinyASR-RU-IT-LICENSE` |
| [Silero VAD](https://github.com/snakers4/silero-vad) | Поиск речи в записи | MIT |
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) | Поиск речевых фрагментов и разделение голосов | Apache-2.0 |
| [ONNX Runtime](https://github.com/microsoft/onnxruntime) | Запуск моделей | MIT |
| [FastAEC](https://github.com/realtime-ai/FastAEC), веса из [speech_jaec_aec_16k](https://modelscope.cn/models/iic/speech_jaec_aec_16k) Alibaba Tongyi Lab | Удаление эха из микрофона | Apache-2.0, модель не изменялась |
| [Pyannote Segmentation 3.0](https://github.com/pyannote/pyannote-audio) | Границы реплик | MIT, © 2022 CNRS |
| [WeSpeaker ResNet34](https://github.com/wenet-e2e/wespeaker/blob/master/docs/pretrained.md), обучена на [VoxCeleb](https://mm.kaist.ac.kr/datasets/voxceleb/) | Сравнение голосов | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), модель не изменялась |
| [NVIDIA Nemotron 3 Diarization](https://huggingface.co/nvidia/Nemotron-3-Diarization), [GGUF Q8_0 от sakasegawa](https://huggingface.co/sakasegawa/Nemotron-3-Diarization-GGUF) | Дополнительная модель разделения голосов | OpenMDW-1.1, файл GGUF без изменений. В расширенной сборке есть Nemotron-LICENSE и Nemotron-NOTICE |
| [speech.cpp 0.20.3](https://github.com/nyosegawa/speech.cpp/tree/v0.20.3), [ggml](https://github.com/nyosegawa/ggml/tree/2e0321200c448d94b3528ff69e432125967a8430) | Вызов Sortformer на CPU и Metal | MIT, статическая сборка с файлами speech-LICENSE и ggml-LICENSE |
| [ReDimNet2 B2 VoxCeleb2 LM](https://github.com/PalabraAI/redimnet2/releases/tag/v1.0.0), [исходники](https://github.com/PalabraAI/redimnet2/tree/c5bbe0b76e37df698c403f8844e41304ceab6307) | Дополнительная модель голосовых профилей, экспорт в ONNX с обработкой входного сигнала | Проект MIT, © 2026 Palabra.ai. Уведомления для компонентов обработки сигнала в ReDimNet2-LICENSE и Apache-2.0-LICENSE |
| [Blood](https://github.com/anomalyco/blood) | Язык и стандартная библиотека | MIT |

[FFmpeg](https://ffmpeg.org) устанавливается отдельно и запускается как внешняя программа. У сборок из Homebrew и Scoop лицензия GPL-3.0-or-later.

Структура стандартного промпта для итогов переведена из [Amanu](https://github.com/gsamat/amanu). Лицензия MIT, © 2026 Andrew Jones, © 2026 Samat Galimov.
