# Сторонние компоненты

В репозитории их нет. `scripts/speech-setup.sh` скачивает закреплённые версии и сверяет SHA-256, после чего они попадают в собранное приложение.

| Компонент | Для чего | Лицензия |
| --- | --- | --- |
| [TinyASR и TinyLID](https://github.com/dkaraush/tinyasr/tree/c2e03f26442ab2e4b9e14c3919a85eede2f86d84#license) и их модели | Распознавание речи и определение языка | Apache-2.0 |
| [Silero VAD](https://github.com/snakers4/silero-vad) | Поиск речи в записи | MIT |
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) | Поиск речевых фрагментов и разделение голосов | Apache-2.0 |
| [ONNX Runtime](https://github.com/microsoft/onnxruntime) | Запуск моделей | MIT |
| [FastAEC](https://github.com/realtime-ai/FastAEC), веса из [speech_jaec_aec_16k](https://modelscope.cn/models/iic/speech_jaec_aec_16k) Alibaba Tongyi Lab | Удаление эха из микрофона | Apache-2.0, модель не изменялась |
| [Pyannote Segmentation 3.0](https://github.com/pyannote/pyannote-audio) | Границы реплик | MIT, © 2022 CNRS |
| [WeSpeaker ResNet34](https://github.com/wenet-e2e/wespeaker/blob/master/docs/pretrained.md), обучена на [VoxCeleb](https://mm.kaist.ac.kr/datasets/voxceleb/) | Сравнение голосов | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), модель не изменялась |
| [Blood](https://github.com/anomalyco/blood) | Язык и стандартная библиотека | MIT |

[FFmpeg](https://ffmpeg.org) устанавливается отдельно и запускается как внешняя программа. У сборок из Homebrew и Scoop лицензия GPL-3.0-or-later.

Структура стандартного промпта для итогов переведена из [Amanu](https://github.com/gsamat/amanu). Лицензия MIT, © 2026 Andrew Jones, © 2026 Samat Galimov.
