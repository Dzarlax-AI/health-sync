#!/usr/bin/env python3
"""Export named synthetic XCTest screenshots without resizing or retouching."""

import argparse
import html
import json
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import zipfile


def png_details(path):
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"Not a PNG: {path.name}")
    width, height, _, color_type = struct.unpack(">IIBB", data[16:26])
    offset = 8
    transparent = color_type in (4, 6)
    while offset < len(data):
        length = struct.unpack(">I", data[offset:offset + 4])[0]
        transparent |= data[offset + 4:offset + 8] == b"tRNS"
        offset += length + 12
    if (width, height) not in {(1206, 2622), (1179, 2556)} or transparent:
        raise ValueError(f"Invalid screenshot dimensions or alpha: {path.name}")
    return width, height


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("result", type=Path, help="Completed .xcresult bundle")
    parser.add_argument("--output", type=Path, default=Path("docs/app-store"))
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    records = []
    with tempfile.TemporaryDirectory(prefix="health-store-export-") as directory:
        temporary = Path(directory)
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path",
                        str(args.result), "--output-path", directory], check=True)
        for test in json.loads((temporary / "manifest.json").read_text()):
            for attachment in test["attachments"]:
                suggested = attachment["suggestedHumanReadableName"]
                name = suggested.split("_0_", 1)[0]
                if not name.startswith(("store-en-", "qa-")):
                    continue
                if attachment["isAssociatedWithFailure"]:
                    raise ValueError(f"Refusing failed-test attachment: {name}")
                source = temporary / attachment["exportedFileName"]
                width, height = png_details(source)
                if name.startswith("store-en-"):
                    theme = "dark" if name.startswith("store-en-dark-") else "light"
                    relative = Path("screenshots/en") / theme / f"{name}.png"
                else:
                    relative = Path("qa") / f"{name}.png"
                destination = args.output / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, destination)
                records.append({"name": name, "file": relative.as_posix(), "width": width,
                                "height": height, "alpha": False, "data": "synthetic",
                                "device": attachment["deviceName"], "test": test["testIdentifier"]})
    records.sort(key=lambda item: item["name"])
    if not records:
        raise ValueError("No named submission screenshots found")
    selection_names = ["store-en-light-01-today", "store-en-dark-02-sleep",
                       "store-en-light-03-sleep-stages", "store-en-dark-04-trends",
                       "store-en-light-06-metric-history", "store-en-dark-07-settings"]
    by_name = {item["name"]: item for item in records}
    selected = [by_name[name] for name in selection_names]
    with zipfile.ZipFile(args.output / "screenshots-en-US.zip", "w", zipfile.ZIP_DEFLATED) as archive:
        for index, item in enumerate(selected, start=1):
            archive.write(args.output / item["file"], f'{index:02}-{item["name"]}.png')
    (args.output / "screenshots.json").write_text(json.dumps({
        "result_bundle": args.result.name, "screenshots": records,
        "selected_for_upload": [item["file"] for item in selected],
        "note": "Raw XCTest captures. No resizing, retouching or personal health data."
    }, ensure_ascii=False, indent=2) + "\n")

    def gallery(items):
        return "".join(
            '<figure><a href="' + html.escape(item["file"]) + '"><img loading="lazy" src="'
            + html.escape(item["file"]) + '" alt="' + html.escape(item["name"])
            + '"></a><figcaption>' + html.escape(item["name"])
            + f'<br>{item["width"]} × {item["height"]} · PNG · no alpha</figcaption></figure>' for item in items)

    content = """<!doctype html><html lang="ru"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Health Sync — скриншоты для App Store</title><style>
body{margin:0;background:#f3f6f7;color:#18333d;font:16px/1.6 system-ui,sans-serif}
main{max-width:1400px;margin:auto;padding:24px}a{color:#12635f}
.gallery{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:20px}
figure{margin:0;background:white;border-radius:14px;padding:12px}img{width:100%;height:auto;border-radius:8px}
figcaption{overflow-wrap:anywhere;font-size:13px}code{overflow-wrap:anywhere}
section{margin:32px 0}nav{display:flex;flex-wrap:wrap;gap:20px}
</style></head><body><main><h1>Health Sync: материалы для App Store</h1>
<p>Скриншоты с искусственными данными, снятые в iPhone 17 Pro Simulator.
Английский — основной язык карточки App Store. Подборка из шести изображений загружена и сохранена
в App Store Connect для версии 1.0 (English U.S.) 10 ноября 2026 года. Версия не отправлена на ревью.</p>
<nav><a href="metadata.en-US.json">Черновик описания</a><a href="https://dzarlax-ai.github.io/health-sync/privacy.html">Публичная политика</a>
<a href="https://dzarlax-ai.github.io/health-sync/support.html">Публичная поддержка</a><a href="screenshots.json">Данные файлов</a>
<a href="screenshots-en-US.zip">Скачать подборку из 6 скриншотов</a>
<a href="../ai-plans/2026-11-10-app-store-submission.html">План и результаты проверок</a></nav>
<p>Подготовлена подборка из 6 изображений: Today → Sleep → Sleep structure → Trends → Metric history → Settings.
В ZIP-файле они пронумерованы в этом порядке. Ниже также доступны 16 вариантов в двух темах.
Политика и поддержка опубликованы на GitHub Pages. Для ревью используется существующий изолированный tenant review;
120 дней искусственных данных обновлены по 10 ноября 2026 года. Реквизиты подключения не публикуются.</p>"""
    content += '<section><h2>Готовая подборка</h2><div class="gallery">' + gallery(selected) + '</div></section>'
    for theme, title in [("light", "Светлая тема"), ("dark", "Тёмная тема")]:
        items = [item for item in records if item["name"].startswith(f"store-en-{theme}-")]
        content += f'<section><h2>{title}</h2><div class="gallery">' + gallery(items) + '</div></section>'
    qa = [item for item in records if item["name"].startswith("qa-")]
    content += '<details><summary>Проверка переводов и крупного шрифта</summary><div class="gallery">'
    content += gallery(qa) + '</div></details></main></body></html>'
    (args.output / "index.html").write_text(content)
    print(f"Validated and exported {len(records)} screenshots to {args.output}")


if __name__ == "__main__":
    main()
