# Сторонние компоненты

В репозитории их нет. `scripts/speech-setup.sh` скачивает закреплённые версии и сверяет SHA-256, после чего они попадают в собранное приложение.

| Компонент | Для чего | Лицензия |
| --- | --- | --- |
| [TinyASR](https://github.com/dkaraush/tinyasr) и языковая модель | Распознавание речи | Apache-2.0 |
| [Silero VAD](https://github.com/snakers4/silero-vad) | Поиск речи в записи | MIT |
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) | Разделение голосов | Apache-2.0 |
| [ONNX Runtime](https://github.com/microsoft/onnxruntime) | Запуск моделей | MIT |
| [Pyannote Segmentation 3.0](https://github.com/pyannote/pyannote-audio) | Границы реплик | MIT, © 2022 CNRS |
| [WeSpeaker ResNet34](https://github.com/wenet-e2e/wespeaker/blob/master/docs/pretrained.md), обучена на [VoxCeleb](https://mm.kaist.ac.kr/datasets/voxceleb/) | Сравнение голосов | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), модель не изменялась |
| [Blood](https://github.com/anomalyco/blood) | Язык и стандартная библиотека | MIT |

[FFmpeg](https://ffmpeg.org) устанавливается отдельно и запускается как внешняя программа. У сборок из Homebrew и Scoop лицензия GPL-3.0-or-later.
