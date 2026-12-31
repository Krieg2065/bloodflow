# Third-party notices

This app is licensed under the GNU General Public License, version 3 or later (see `LICENSE`).

## TinyDictate

A port of [TinyDictate](https://github.com/caliperdynamics/TinyDictate) 0.3.0, GPL-3.0-or-later. The
sounds, the recording indicator and much of the macOS behaviour come from it. This is not an official release of
that project.

## tinyasr

[tinyasr](https://github.com/dkaraush/tinyasr) is linked statically (commit
`8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0`) and its model files are included (`en-ru-uk.tzf`, `tinypar.tpar`, `tinylid.bin`).

- GPL-3.0-or-later, with an additional permission for app stores (`tinyasr-LICENSE-EXCEPTION.md`).
- The models were trained primarily on YODAS v3 (ESPnet, CC BY 3.0):
  https://huggingface.co/datasets/espnet/yodas3
- Other languages are downloaded from https://huggingface.co/TelegramMessenger/TinyASR when the user asks for them.
- `tinylid.bin`, which detects the spoken language, builds on the encoder of Whisper tiny, MIT, copyright (c) 2022
  OpenAI (`whisper-LICENSE.txt`).
- The library contains parts of the Rust standard library (MIT or Apache-2.0, The Rust Project Developers).

## Silero VAD

`silero_vad.onnx` is [Silero VAD](https://github.com/snakers4/silero-vad), MIT, copyright (c) 2020-present Silero
Team (`silero-vad-LICENSE.txt`).

## Blood

The program contains parts of the [Blood](https://github.com/anomalyco/blood) runtime and standard library, MIT,
copyright (c) 2026 Anomaly (`blood-LICENSE.txt`).
Its Unicode tables: Unicode License V3, copyright (c) 1991-2026 Unicode, Inc. (`unicode-LICENSE.txt`).

## Fonts

- [Figtree](https://github.com/erikdkennedy/figtree) and [EB Garamond](https://github.com/octaviopardo/EBGaramond12), SIL Open
  Font License 1.1 (`Figtree-OFL.txt` and `EBGaramond-OFL.txt`, next to the fonts).
- [Lucide](https://lucide.dev) icons, ISC, some of them MIT from Feather (`Lucide-LICENSE.txt`, next to the font).

## Clean-up helper

`bloodflow-clean` contains [llama.cpp](https://github.com/ggml-org/llama.cpp) (commit
`627e27c65c9c6aa9f737683cecba7d93dff4b99b`), MIT, copyright (c) 2023-2026 The ggml authors (`llama.cpp-LICENSE.txt`),
and with it [JSON for Modern C++](https://github.com/nlohmann/json), MIT, copyright (c) 2013-2025 Niels Lohmann
(`nlohmann-json-LICENSE.txt`), and the public domain SHA-256 code of its `vendor/hash` folder.

The model it downloads is not part of this package: Spokenly Cleanup 1 by Spokenly
(https://huggingface.co/spokenly/cleanup-1-gguf), Apache License 2.0, a fine-tune of Qwen3-0.6B-Base, copyright 2024
Alibaba Cloud. BloodFlow converts it on your computer to a smaller number format (Q4_K_M). Models you add yourself have
their own licences.
