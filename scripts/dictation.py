#!/usr/bin/env python3
"""Compare Tape transcripts including Russian formatting on paired synthetic samples (macOS)."""
import argparse
import csv
import hashlib
import importlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

mixed = importlib.import_module("mixed-speech")
WEIGHTS = {
    "v1": "93a098c8826cf91c36ecdcfb8b07a8687be23bdf7b69c4073edfa012b9924e36",
    "v2": "4edfacbfdcdc84450510b517172ef2244b6e1562eb85afbcb9e7c2ba3f05c8a8",
}


def verify(baseline, candidate):
    for version, folder in (("v1", baseline), ("v2", candidate)):
        if hashlib.sha256((folder / "en-ru-uk.tzf").read_bytes()).hexdigest() != WEIGHTS[version]:
            raise ValueError(f"{folder}: expected TinyASR-RU-IT {version}")
    for name in ("tape-asr", "tinylid.bin", "silero_vad.onnx"):
        if (baseline / name).read_bytes() != (candidate / name).read_bytes():
            raise ValueError(f"{name} must be identical for both runs")


# One target per sample. Read the actual words, never the expected notation.
SAMPLES = """\
number|32|В очереди тридцать две задачи
number|47|Мы нашли сорок семь ошибок
number|128|За смену поступило сто двадцать восемь заявок
number|256|На сервере двести пятьдесят шесть файлов
number|1024|В таблице тысяча двадцать четыре строки
number|3500|Бюджет составляет три тысячи пятьсот рублей
number|2026|В отчёте указан две тысячи двадцать шестой год
number|22-е|Переносим встречу на двадцать второе число
number|13-го|Релиз ожидается тринадцатого мая
number|3.12|Сегодня вышла версия три точка двенадцать
number|007|Код доступа ноль ноль семь
number|9054|Номер заявки девять ноль пять четыре
unit|32 МБ|Размер файла тридцать два мегабайта
unit|64 ГБ|На диске свободно шестьдесят четыре гигабайта
unit|128 КБ|Размер пакета сто двадцать восемь килобайт
unit|16 ГБ|У меня шестнадцать гигабайт памяти
unit|512 МБ|Для запуска нужно пятьсот двенадцать мегабайт
unit|2 ТБ|Объём диска два терабайта
unit|250 мс|Сервер ответил за двести пятьдесят миллисекунд
unit|60 Гц|Частота обновления шестьдесят герц
unit|48 кГц|Частота записи сорок восемь килогерц
unit|15 мин|Совещание займёт пятнадцать минут
unit|10 км|До офиса десять километров
unit|5 кг|Посылка весит пять килограммов
percent|47%|Нагрузка составила сорок семь процентов
percent|25%|Расходы снизились на двадцать пять процентов
percent|10%|Мы даём скидку десять процентов
percent|1%|Остался один процент
percent|3%|Комиссия составляет три процента
percent|12%|Выручка выросла на двенадцать процентов
percent|50%|Загрузка достигла пятидесяти процентов
percent|99%|Проект готов на девяносто девять процентов
percent|100%|План выполнен на сто процентов
percent|0%|Ставка равна нулю процентов
percent|7,5%|Рост составил семь с половиной процентов
percent|0,5%|Погрешность ноль целых пять десятых процента
ru|НДС|В счёте указан [эн дэ эс]
ru|ИНН|Введите [и эн эн] компании
ru|ООО|Договор заключили с [о о о] Ромашка
ru|РФ|Нужен паспорт [эр эф]
ru|МГУ|Встречаемся у [эм гэ у]
ru|СМИ|Сообщение для [эс эм и] уже готово
ru|ФИО|Укажите [эф и о] получателя
ru|ЖКХ|Расходы на [жэ ка ха] выросли
ru|ЦБ|Проверим решение [цэ бэ]
ru|ТЗ|Пришли мне [тэ зэ] на разработку
ru|БД|Сначала обновите схему [бэ дэ]
ru|ОС|После перезагрузки обновите [о эс]
en|API|Проверь [эй пи ай] перед запуском
en|SQL|Выполни [эс кью эл] запрос
en|HTTP|Протокол [эйч ти ти пи] устарел
en|HTTPS|Переводим сайт на [эйч ти ти пи эс]
en|CPU|Посмотри загрузку [си пи ю]
en|GPU|Для этой задачи нужен [джи пи ю]
en|VPN|Включи [ви пи эн] перед подключением
en|USB|Подключи кабель [ю эс би]
en|PDF|Сохрани договор в [пи ди эф]
en|DNS|Обновите запись [ди эн эс]
en|SDK|Скачай новую версию [эс ди кей]
en|CRM|Создай карточку в [си ар эм]
control|один на один|Давайте поговорим один на один
control|в первую очередь|В первую очередь проверим почту
control|одна из|Это одна из причин задержки
control|в два раза|Скорость выросла в два раза
control|пара минут|Нужна ещё пара минут
control|второе мнение|Мне нужно второе мнение
"""


def samples(spaced):
    for line in SAMPLES.splitlines():
        group, target, spoken = line.split("|")
        text = spoken.replace("[", "").replace("]", "")
        if spaced:
            if "[" not in spoken:
                continue
            before, rest = spoken.split("[")
            letters, after = rest.split("]")
            parts = [before.strip(), *letters.split(), after.strip()]
        else:
            parts = [text]
        clips = [("Milena", part) for part in parts if part]
        yield group, target, text, clips


def generate(work, spaced):
    rows = list(samples(spaced))
    cases = [(i, group, text, [target], clips, 160 if spaced else 0)
             for i, (group, target, text, clips) in enumerate(rows)]
    mixed.generate(work, cases)
    return [[group, target, text] for group, target, text, _ in rows]


def compare(work, baseline, candidate, rows):
    for file in ("speech.blood", "itn.blood", "speech_tests.blood"):
        shutil.copyfile(mixed.ROOT / file, work / file)
    (work / "package.blood").write_text('Package { name: "tape", toolchain: "0.0.30" }\n')
    for i, row in enumerate(rows):
        row.append(hashlib.sha256((work / f"{i}.wav").read_bytes()).hexdigest())
    for version, runtime in enumerate((baseline, candidate)):
        # Pin this run to the files checked above, even with an active app store.
        folder = str(runtime.resolve(strict=True))
        subprocess.run(["blood", "test", "--engine", "native", "--timeout", "240",
                        "-k", "mixed sentence comparison"], cwd=work, check=True,
                       stdout=sys.stderr, env=dict(os.environ, TAPE_MIXED_FIXTURES=str(work),
                                                  TAPE_SPEECH_DIR=folder, TAPE_MODELS_DIR=folder,
                                                  TAPE_MODEL_STORE=""))
        for i, row in enumerate(rows):
            plan = (work / f"{i}.plan").read_text().strip().replace("\n", " / ")
            if version == 0:
                row.append(plan)
            elif row[4] != plan:
                raise ValueError(f"language plan changed on sample {i}")
            for mode in ("ru", "auto"):
                path = work / f"{i}.{mode}"
                row.append(" ".join(line.split("**: ", 1)[1]
                                    for line in path.read_text().splitlines() if line))
                path.unlink()
    fields = ["group", "target", "spoken", "wav_sha256", "plan", "v1_ru", "v1_auto", "v2_ru", "v2_auto"]
    records = [dict(zip(fields, row, strict=True)) for row in rows]
    out = csv.DictWriter(sys.stdout, fields, lineterminator="\n")
    out.writeheader()
    out.writerows(records)
    for field in ("v1_ru", "v2_ru", "v1_auto", "v2_auto"):
        print(field, scores(records, field), file=sys.stderr)


def scores(rows, field):
    """Count the requested notation, not arbitrary numbers elsewhere in a sentence."""
    counts = {}
    for row in rows:
        group, target, text = row["group"], row["target"], row[field]
        if group == "control":
            continue
        patterns = {group: re.escape(target)}
        if group == "number":
            patterns["digits"] = re.escape(target.split("-")[0])
        elif group in ("ru", "en"):
            patterns["letters"] = r"[\s,.…]*".join(target)
        for name, pattern in patterns.items():
            flags = re.IGNORECASE if name == "letters" else 0
            hit = re.search(r"(?<!\w)" + pattern + r"(?!\w)", text, flags)
            yes, total = counts.get(name, (0, 0))
            counts[name] = (yes + int(hit is not None), total + 1)
    return counts


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path, help="trusted v1 .speech directory")
    parser.add_argument("candidate", type=Path, help="trusted v2 .speech directory")
    parser.add_argument("--spaced", action="store_true", help="spell the 24 abbreviations with 160 ms gaps")
    parser.add_argument("--keep-fixtures", type=Path, help="new directory for adapter benchmarks")
    args = parser.parse_args()
    verify(args.baseline, args.candidate)
    with tempfile.TemporaryDirectory(prefix="tape-dictation-") as tmp:
        folder = args.keep_fixtures or Path(tmp)
        if args.keep_fixtures:
            folder.mkdir()
        rows = generate(folder, args.spaced)
        compare(folder.resolve(), args.baseline, args.candidate, rows)
