# Third-party notices

BloodFlow for Windows is licensed under the GNU General Public License, version 3 or later
(see `LICENSE.txt`). It is a port of [TinyDictate](https://github.com/caliperdynamics/TinyDictate)
v0.3.0 for macOS, and uses its sounds and parts of its design under the same license.

## tinyasr

BloodFlow links [tinyasr](https://github.com/dkaraush/tinyasr) statically and includes its model
files (`models/en-ru-uk.tzf`, `models/tinypar.tpar`, `models/tinylid.bin`).

- License: GNU GPL v3.0 or later (`LICENSE.txt`), with an additional permission for app-store
  distribution (`licenses/tinyasr-LICENSE-EXCEPTION.md`).
- Source code: https://github.com/dkaraush/tinyasr
- The tinyasr models were trained primarily on YODAS v3 (ESPnet, CC BY 3.0):
  https://huggingface.co/datasets/espnet/yodas3
- Other languages are downloaded from https://huggingface.co/TelegramMessenger/TinyASR when the user asks for them.
- `tinylid.bin`, which detects the spoken language, builds on the encoder of Whisper tiny, MIT, copyright (c) 2022
  OpenAI (`licenses/whisper-LICENSE.txt`).

## Silero VAD

Voice activity detection uses [Silero VAD](https://github.com/snakers4/silero-vad)
(`models/silero_vad.onnx`).

- License: MIT (`licenses/silero-vad-LICENSE.txt`).
- Copyright (c) 2020-present Silero Team.

## Blood

The program contains the runtime and standard library of the
[Blood](https://github.com/anomalyco/blood) programming language.

- License: MIT (`licenses/blood-LICENSE.txt`). Copyright (c) 2026 Anomaly.
- Its Unicode tables: Unicode License V3 (`licenses/unicode-LICENSE.txt`).
  Copyright (c) 1991-2026 Unicode, Inc.

## Fonts

- [Figtree](https://github.com/erikdkennedy/figtree) and [EB Garamond](https://github.com/octaviopardo/EBGaramond12), SIL Open
  Font License 1.1 (`Figtree-OFL.txt` and `EBGaramond-OFL.txt`, in `fonts`).
- [Lucide](https://lucide.dev) icons, ISC, some of them MIT from Feather (`Lucide-LICENSE.txt`, in `fonts`).

## Clean-up helper

`bloodflow-clean.exe` contains [llama.cpp](https://github.com/ggml-org/llama.cpp) (commit
`627e27c65c9c6aa9f737683cecba7d93dff4b99b`), MIT, copyright (c) 2023-2026 The ggml authors (`licenses/llama.cpp-LICENSE.txt`),
and with it [JSON for Modern C++](https://github.com/nlohmann/json), MIT, copyright (c) 2013-2025 Niels Lohmann
(`licenses/nlohmann-json-LICENSE.txt`), and the public domain SHA-256 code of its `vendor/hash` folder.

The model it downloads is not part of this package: Spokenly Cleanup 1 by Spokenly
(https://huggingface.co/spokenly/cleanup-1-gguf), Apache License 2.0, a fine-tune of Qwen3-0.6B-Base, copyright 2024
Alibaba Cloud. BloodFlow converts it on your computer to a smaller number format (Q4_K_M). Models you add yourself have
their own licences.
